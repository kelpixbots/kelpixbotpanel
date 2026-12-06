const fs = require('fs');
const db = require('./database');
const { getNextIntervalRun, getNextFixedHourRun } = require('./commands/broadcastCommands');

const sleep = (ms) => new Promise(resolve => setTimeout(resolve, ms));

function getRandomGroupDelay() {
  const minMs = 15000;
  const maxMs = 30000;
  return Math.floor(Math.random() * (maxMs - minMs + 1)) + minMs;
}

function formatDuration(ms) {
  const totalSecs = Math.floor(ms / 1000);
  const hours = String(Math.floor(totalSecs / 3600)).padStart(2, '0');
  const minutes = String(Math.floor((totalSecs % 3600) / 60)).padStart(2, '0');
  const seconds = String(totalSecs % 60).padStart(2, '0');
  return `${hours}:${minutes}:${seconds}`;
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
  }

  init(botManagerInstance) {
    this.botManager = botManagerInstance;
    console.log('[Scheduler] Motor de difusión anti-ban iniciado (revisión cada 20s).');
    this.timer = setInterval(() => this.checkAndRun(), 20000);
  }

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
        if (!session || session.status !== 'connected' || !session.sock) {
          continue;
        }

        const groups = JSON.parse(slot.target_groups || '[]');
        if (groups.length === 0) {
          db.setSlotActive(slot.username, slot.slot_number, false, null);
          continue;
        }

        console.log(`[Scheduler] Ejecutando Slot ${slot.slot_number} de ${slot.username} hacia ${groups.length} grupos...`);

        const startTime = Date.now();
        let roundSent = 0;
        let roundFailed = 0;

        for (let i = 0; i < groups.length; i++) {
          const grp = groups[i];
          try {
            if (slot.image_path && fs.existsSync(slot.image_path)) {
              await session.sock.sendMessage(grp.jid, {
                image: fs.readFileSync(slot.image_path),
                caption: slot.text || ''
              });
            } else if (slot.text) {
              await session.sock.sendMessage(grp.jid, { text: slot.text });
            }

            roundSent++;
            db.incrementSlotSent(slot.username, slot.slot_number);
          } catch (err) {
            console.error(`[Scheduler Error] Envío fallido a ${grp.name} (${grp.jid}):`, err.message);
            roundFailed++;
            db.incrementSlotFailed(slot.username, slot.slot_number);
          }

          this.botManager.emitUserMetrics(slot.username);

          if (i < groups.length - 1) {
            const pauseTime = getRandomGroupDelay();
            console.log(`[Scheduler Anti-Ban] Pausa de ${(pauseTime / 1000).toFixed(1)}s antes del próximo grupo...`);
            await sleep(pauseTime);
          }
        }

        const durationMs = Date.now() - startTime;
        const formattedDuration = formatDuration(durationMs);

        // Calcular siguiente corrida con Jitter
        let nextRun = null;
        if (slot.schedule_type === 'fixed') {
          nextRun = getNextFixedHourRun(slot.fixed_hours || '09:00');
        } else {
          nextRun = getNextIntervalRun(slot.interval_minutes || 240);
        }

        db.updateSlotNextRun(slot.username, slot.slot_number, nextRun);
        this.botManager.emitUserMetrics(slot.username);

        // Enviar Reporte de Ronda Completa directo al chat privado del dueño
        try {
          const ownerJid = session.phone + '@s.whatsapp.net';
          const nextTimeStr = formatNextRunCDMX(nextRun);
          const totalGroups = groups.length;

          const reportMsg = `✅ *Slot ${slot.slot_number} · ronda completa*
████████████ 100%
📨 *${roundSent + roundFailed}/${totalGroups} grupos* · ✅ *${roundSent}* · ❌ *${roundFailed}*
⏱️ Tardó *${formattedDuration}*
🔄 Sigue solo: próxima ronda a las *${nextTimeStr}*`;

          await session.sock.sendMessage(ownerJid, { text: reportMsg });
        } catch (e) {
          console.error('[Error enviando reporte de ronda]', e.message);
        }
      }
    } catch (err) {
      console.error('[Scheduler Fatal]', err);
    } finally {
      this.isProcessing = false;
    }
  }
}

module.exports = new BroadcastScheduler();
