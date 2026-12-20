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

function formatNextRunCDMX(dateStr) {
  if (!dateStr) return 'Próximamente';
  const d = new Date(dateStr.replace(' ', 'T') + 'Z');
  return new Intl.DateTimeFormat('es-MX', {
    timeZone: 'America/Mexico_City',
    hour: '2-digit',
    minute: '2-digit',
    hour12: false
  }).format(d);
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

  // 1. Difusiones de Slots (Spam)
  async checkAndRun() {
    if (this.isProcessing) return;
    this.isProcessing = true;
    try {
      const dueSlots = db.getDueSlots();
      if (!dueSlots || dueSlots.length === 0) {
        this.isProcessing = false;
        return;
      }

      for (const slot of dueSlots) {
        const session = this.botManager.sessions.get(slot.username);
        if (!session || session.status !== 'connected' || !session.sock) continue;

        let groups = [];
        try {
          groups = JSON.parse(slot.target_groups || '[]');
        } catch (e) {
          groups = [];
        }
        if (groups.length === 0) {
          db.setSlotActive(slot.username, slot.slot_number, false, null);
          continue;
        }

        console.log(`🚀 [Difusión] Iniciando Slot ${slot.slot_number} de ${slot.username} hacia ${groups.length} grupos...`);

        const startTime = Date.now();
        let sent = 0, failed = 0;

        for (let i = 0; i < groups.length; i++) {
          const grp = groups[i];
          const targetJid = typeof grp === 'string' ? grp : (grp.jid || grp.id);
          const groupTitle = typeof grp === 'object' ? (grp.name || targetJid) : targetJid;

          if (!targetJid || !targetJid.endsWith('@g.us')) {
            failed++;
            continue;
          }

          try {
            if (slot.image_path && fs.existsSync(slot.image_path)) {
              await session.sock.sendMessage(targetJid, {
                image: fs.readFileSync(slot.image_path),
                caption: slot.text || ''
              });
            } else if (slot.text) {
              await session.sock.sendMessage(targetJid, { text: slot.text });
            }

            sent++;
            db.incrementSlotSent(slot.username, slot.slot_number);
            console.log(`✅ [Difusión] Enviado al grupo ${i + 1}/${groups.length}: "${groupTitle}"`);
          } catch (sendErr) {
            failed++;
            db.incrementSlotFailed(slot.username, slot.slot_number);
            console.error(`❌ [Difusión Error] Fallo al enviar a "${groupTitle}":`, sendErr.message);
          }

          this.botManager.emitUserMetrics(slot.username);

          if (i < groups.length - 1) {
            const pauseTime = getRandomGroupDelay();
            console.log(`🛡️ [Anti-Ban] Pausa de ${(pauseTime / 1000).toFixed(1)}s antes del próximo grupo...`);
            await sleep(pauseTime);
          }
        }

        let nextRun = slot.schedule_type === 'fixed'
          ? getNextFixedHourRun(slot.fixed_hours || '09:00')
          : getNextIntervalRun(slot.interval_minutes || 240);

        db.updateSlotNextRun(slot.username, slot.slot_number, nextRun);
        this.botManager.emitUserMetrics(slot.username);

        try {
          const botUserJid = session.sock.user?.id ? session.sock.user.id.split(':')[0] + '@s.whatsapp.net' : null;
          const ownerClean = (session.phone || '').replace(/[^0-9]/g, '') + '@s.whatsapp.net';
          const targetOwner = botUserJid || ownerClean;

          const nextTimeStr = formatNextRunCDMX(nextRun);
          const durationFormatted = formatDuration(Date.now() - startTime);

          const report = `✅ *Slot ${slot.slot_number} · ronda completa*\n` +
            `████████████ 100%\n` +
            `📨 *${sent + failed}/${groups.length} grupos* · ✅ *${sent}* · ❌ *${failed}*\n` +
            `⏱️ Tardó *${durationFormatted}*\n` +
            `🔄 Sigue solo: próxima ronda a las *${nextTimeStr}*`;

          await session.sock.sendMessage(targetOwner, { text: report });
          console.log(`📋 [Reporte] Tarjeta de ronda completa enviada con éxito a ${targetOwner}`);
        } catch (repErr) {
          console.error('[Error enviando reporte al dueño]', repErr.message);
        }
      }
    } catch (e) {
      console.error('[Scheduler Error]', e);
    } finally {
      this.isProcessing = false;
    }
  }

  // 2. Comunicador (.n con seguimiento)
  async checkAndRunNotices() {
    if (this.isProcessingNotices) return;
    this.isProcessingNotices = true;
    try {
      const dueNotices = db.getDueNotices();
      if (!dueNotices || dueNotices.length === 0) {
        this.isProcessingNotices = false;
        return;
      }

      for (const notice of dueNotices) {
        const session = this.botManager.sessions.get(notice.username);
        if (!session || session.status !== 'connected' || !session.sock) continue;

        try {
          const meta = await session.sock.groupMetadata(notice.group_jid);
          const reactionsList = db.getNoticeReactions(notice.id);
          const reactedSet = new Set(reactionsList.map(r => r.participant_jid.split('@')[0].split(':')[0]));

          const botClean = session.sock.user.id.split('@')[0].split(':')[0];
          const senderClean = notice.sender_jid.split('@')[0].split(':')[0];

          const pending = meta.participants.filter(p => {
            const clean = p.id.split('@')[0].split(':')[0];
            return clean !== botClean && clean !== senderClean && !reactedSet.has(clean);
          });

          if (pending.length === 0) {
            db.updateNoticeNextRun(notice.id, null, notice.reminder_count, 'completed');
            const doneNotice = '🎉 *¡TODOS ENTERADOS!*\n\nTodos los integrantes han confirmado de enterados con su reacción al comunicado.';
            await session.sock.sendMessage(notice.group_jid, { text: doneNotice });
            continue;
          }

          const newCount = notice.reminder_count + 1;
          const cleanPendingMentions = pending.map(p => p.id.split(':')[0] + '@s.whatsapp.net');

          let listTags = pending.slice(0, 40).map(p => `• @${p.id.split('@')[0].split(':')[0]}`).join('\n');
          if (pending.length > 40) listTags += `\n... y ${pending.length - 40} personas más.`;

          const groupReminder = `⚠️ *RECORDATORIO DE COMUNICADO* ⚠️\n\n` +
            `📢 *Aviso pendiente:*\n"${notice.text}"\n\n` +
            `⏳ *Faltan las siguientes personas de reaccionar:*\n${listTags}\n\n` +
            `👉 *Favor de reaccionar con cualquier emoji al mensaje de arriba para confirmar de enterados.*\n` +
            `🔄 _Recordatorio #${newCount} de ${notice.max_reminders}._`;

          await session.sock.sendMessage(notice.group_jid, {
            text: groupReminder,
            mentions: cleanPendingMentions
          });
          console.log(`📢 [Comunicador Grupo] Recordatorio #${newCount} publicado en ${notice.group_jid}`);

          if (newCount >= notice.max_reminders) {
            db.updateNoticeNextRun(notice.id, null, newCount, 'expired');
            await session.sock.sendMessage(notice.group_jid, {
              text: `⚠️ *Plazo de seguimiento finalizado*\n\nSe cumplió el límite de recordatorios. Hubo ${pending.length} integrantes que no confirmaron.`
            });
          } else {
            const intervalHours = notice.reminder_interval_hours || 4;
            const nextDeadline = new Date(Date.now() + (intervalHours * 3600 * 1000)).toISOString().replace('T', ' ').substring(0, 19);
            db.updateNoticeNextRun(notice.id, nextDeadline, newCount, 'active');
          }
        } catch (err) {
          console.error('[Notice Error]', err.message);
        }
      }
    } catch (e) {
      console.error('[Notice Fatal]', e);
    } finally {
      this.isProcessingNotices = false;
    }
  }
}

module.exports = new BroadcastScheduler();
