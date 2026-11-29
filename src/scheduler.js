const fs = require('fs');
const db = require('./database');
const { getNextIntervalRun, getNextFixedHourRun } = require('./commands/broadcastCommands');

const sleep = (ms) => new Promise(resolve => setTimeout(resolve, ms));

function getRandomGroupDelay() {
  const minMs = 15000;
  const maxMs = 30000;
  return Math.floor(Math.random() * (maxMs - minMs + 1)) + minMs;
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

            db.incrementSlotSent(slot.username, slot.slot_number);
          } catch (err) {
            console.error(`[Scheduler Error] Envío fallido a ${grp.name} (${grp.jid}):`, err.message);
            db.incrementSlotFailed(slot.username, slot.slot_number);
          }

          this.botManager.emitUserMetrics(slot.username);

          if (i < groups.length - 1) {
            const pauseTime = getRandomGroupDelay();
            console.log(`[Scheduler Anti-Ban] Pausa de ${(pauseTime / 1000).toFixed(1)}s antes del próximo grupo...`);
            await sleep(pauseTime);
          }
        }

        let nextRun = null;
        if (slot.schedule_type === 'fixed') {
          nextRun = getNextFixedHourRun(slot.fixed_hours || '09:00');
        } else {
          nextRun = getNextIntervalRun(slot.interval_minutes || 240);
        }

        db.updateSlotNextRun(slot.username, slot.slot_number, nextRun);
        console.log(`[Scheduler] Slot ${slot.slot_number} completado. Siguiente corrida: ${nextRun}`);
        this.botManager.emitUserMetrics(slot.username);
      }
    } catch (err) {
      console.error('[Scheduler Fatal]', err);
    } finally {
      this.isProcessing = false;
    }
  }
}

module.exports = new BroadcastScheduler();
