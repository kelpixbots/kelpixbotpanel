const fs = require('fs');
const db = require('./database');
const { getNextIntervalRun, getNextFixedHourRun } = require('./commands/broadcastCommands');

const sleep = (ms) => new Promise(resolve => setTimeout(resolve, ms));

function getRandomGroupDelay() {
  return Math.floor(Math.random() * (30000 - 15000 + 1)) + 15000;
}

function formatDuration(ms) {
  const totalSecs = Math.floor(ms / 1000);
  const h = String(Math.floor(totalSecs / 3600)).padStart(2, '0');
  const m = String(Math.floor((totalSecs % 3600) / 60)).padStart(2, '0');
  const s = String(totalSecs % 60).padStart(2, '0');
  return `${h}:${m}:${s}`;
}

class BroadcastScheduler {
  constructor() {
    this.botManager = null;
    this.timer = null;
    this.isProcessing = false;
    this.isProcessingNotices = false;
  }

  init(botManagerInstance) {
    this.botManager = botManagerInstance;
    console.log('[Scheduler] Motor de difusión y comunicador iniciado (revisión cada 20s).');
    this.timer = setInterval(() => {
      this.checkAndRun();
      this.checkAndRunNotices();
    }, 20000);
  }

  // 1. Difusiones de Slots
  async checkAndRun() {
    if (this.isProcessing) return;
    this.isProcessing = true;
    try {
      const dueSlots = db.getDueSlots();
      if (!dueSlots || dueSlots.length === 0) { this.isProcessing = false; return; }

      for (const slot of dueSlots) {
        const session = this.botManager.sessions.get(slot.username);
        if (!session || session.status !== 'connected' || !session.sock) continue;
        const groups = JSON.parse(slot.target_groups || '[]');
        if (groups.length === 0) { db.setSlotActive(slot.username, slot.slot_number, false, null); continue; }

        const startTime = Date.now();
        let sent = 0, failed = 0;

        for (let i = 0; i < groups.length; i++) {
          const grp = groups[i];
          try {
            if (slot.image_path && fs.existsSync(slot.image_path)) {
              await session.sock.sendMessage(grp.jid, { image: fs.readFileSync(slot.image_path), caption: slot.text || '' });
            } else if (slot.text) {
              await session.sock.sendMessage(grp.jid, { text: slot.text });
            }
            sent++;
            db.incrementSlotSent(slot.username, slot.slot_number);
          } catch {
            failed++;
            db.incrementSlotFailed(slot.username, slot.slot_number);
          }
          this.botManager.emitUserMetrics(slot.username);
          if (i < groups.length - 1) await sleep(getRandomGroupDelay());
        }

        let nextRun = slot.schedule_type === 'fixed' ? getNextFixedHourRun(slot.fixed_hours || '09:00') : getNextIntervalRun(slot.interval_minutes || 240);
        db.updateSlotNextRun(slot.username, slot.slot_number, nextRun);
        this.botManager.emitUserMetrics(slot.username);

        try {
          const ownerJid = session.phone + '@s.whatsapp.net';
          const report = `✅ *Slot ${slot.slot_number} · ronda completa*\n████████████ 100%\n📨 *${sent + failed}/${groups.length} grupos* · ✅ *${sent}* · ❌ *${failed}*\n⏱️ Tardó *${formatDuration(Date.now() - startTime)}*\n🔄 Siguiente ronda programada.`;
          await session.sock.sendMessage(ownerJid, { text: report });
        } catch {}
      }
    } catch (e) { console.error('[Scheduler Error]', e); }
    finally { this.isProcessing = false; }
  }

  // 2. Comunicador (.n con recordatorios grupales etiquetando a los faltantes)
  async checkAndRunNotices() {
    if (this.isProcessingNotices) return;
    this.isProcessingNotices = true;
    try {
      const dueNotices = db.getDueNotices();
      if (!dueNotices || dueNotices.length === 0) { this.isProcessingNotices = false; return; }

      for (const notice of dueNotices) {
        const session = this.botManager.sessions.get(notice.username);
        if (!session || session.status !== 'connected' || !session.sock) continue;

        try {
          const meta = await session.sock.groupMetadata(notice.group_jid);
          const reactionsList = db.getNoticeReactions(notice.id);
          const reactedSet = new Set(reactionsList.map(r => r.participant_jid.split('@')[0].split(':')[0]));

          const botClean = session.sock.user.id.split('@')[0].split(':')[0];
          const senderClean = notice.sender_jid.split('@')[0].split(':')[0];

          // Filtrar faltantes (excluyendo al bot y al admin que lo envió)
          const pending = meta.participants.filter(p => {
            const clean = p.id.split('@')[0].split(':')[0];
            return clean !== botClean && clean !== senderClean && !reactedSet.has(clean);
          });

          // Si ya todos reaccionaron
          if (pending.length === 0) {
            db.updateNoticeNextRun(notice.id, null, notice.reminder_count, 'completed');
            await session.sock.sendMessage(notice.group_jid, {
              text: `🎉 *¡TODOS ENTERADOS!*\n\nTodos los integrantes han confirmado de enterados con su reacción al comunicado.`
            });
            continue;
          }

          const newCount = notice.reminder_count + 1;
          const pendingMentions = pending.map(p => p.id);

          // Armar lista con menciones públicas
          let listTags = pending.slice(0, 40).map(p => `• @${p.id.split('@')[0]}`).join('\n');
          if (pending.length > 40) listTags += `\n... y ${pending.length - 40} personas más.`;

          const groupReminder = `⚠️ *RECORDATORIO DE COMUNICADO* ⚠️\n\n📢 *Aviso pendiente:*\n"${notice.text}"\n\n⏳ *Faltan las siguientes personas de reaccionar:*\n${listTags}\n\n👉 *Favor de reaccionar con cualquier emoji al mensaje de arriba para confirmar de enterados.*\n🔄 _Recordatorio #${newCount} de ${notice.max_reminders}._`;

          // Publicar en el grupo etiquetando a todos los faltantes
          await session.sock.sendMessage(notice.group_jid, {
            text: groupReminder,
            mentions: pendingMentions
          });
          console.log(`📢 [Comunicador Grupo] Recordatorio #${newCount} publicado en ${notice.group_jid} etiquetando a ${pending.length} personas.`);

          // Si alcanzó el máximo de recordatorios, marcar como finalizado
          if (newCount >= notice.max_reminders) {
            db.updateNoticeNextRun(notice.id, null, newCount, 'expired');
            await session.sock.sendMessage(notice.group_jid, {
              text: `⚠️ *Plazo de seguimiento finalizado*\n\nSe cumplió el límite de recordatorios. Hubo ${pending.length} integrantes que no confirmaron de enterados.`
            });
          } else {
            // Programar el siguiente recordatorio
            const intervalHours = notice.reminder_interval_hours || 4;
            const nextDeadline = new Date(Date.now() + (intervalHours * 3600 * 1000)).toISOString().replace('T', ' ').substring(0, 19);
            db.updateNoticeNextRun(notice.id, nextDeadline, newCount, 'active');
          }
        } catch (err) {
          console.error('[Notice Error]', err.message);
        }
      }
    } catch (e) { console.error('[Notice Fatal]', e); }
    finally { this.isProcessingNotices = false; }
  }
}

module.exports = new BroadcastScheduler();
