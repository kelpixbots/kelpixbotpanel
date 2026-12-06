#!/usr/bin/env bash
set -e

echo "🔧 [1/4] Instalando desempaquetador de WhatsApp Web y respuestas inteligentes con ❌..."

# 1. src/botManager.js
cat << 'END_JS' > src/botManager.js
const {
  default: makeWASocket,
  useMultiFileAuthState,
  DisconnectReason,
  fetchLatestBaileysVersion
} = require('@whiskeysockets/baileys');
const pino = require('pino');
const path = require('path');
const fs = require('fs');
const qrcode = require('qrcode');
const os = require('os');
const db = require('./database');
const { handleCommand, formatUptime } = require('./commands/baseCommands');

// Normalizar números de México (+52 1 ... vs +52 ...)
function normalizePhone(p) {
  let clean = (p || '').replace(/[^0-9]/g, '');
  if (clean.startsWith('521') && clean.length === 13) {
    clean = '52' + clean.slice(3);
  }
  return clean;
}

// Desempaquetador universal (CRÍTICO: desempaqueta deviceSentMessage de WhatsApp Web en PC)
function unwrapMessage(m) {
  if (!m) return {};
  let current = m;
  while (current) {
    if (current.deviceSentMessage?.message) {
      current = current.deviceSentMessage.message;
    } else if (current.ephemeralMessage?.message) {
      current = current.ephemeralMessage.message;
    } else if (current.viewOnceMessage?.message) {
      current = current.viewOnceMessage.message;
    } else if (current.viewOnceMessageV2?.message) {
      current = current.viewOnceMessageV2.message;
    } else if (current.documentWithCaptionMessage?.message) {
      current = current.documentWithCaptionMessage.message;
    } else {
      break;
    }
  }
  return current || {};
}

function extractMessageText(msg) {
  if (!msg || !msg.message) return '';
  const m = unwrapMessage(msg.message);
  return m.conversation ||
    m.extendedTextMessage?.text ||
    m.imageMessage?.caption ||
    m.videoMessage?.caption ||
    '';
}

class BotManager {
  constructor() {
    this.sessions = new Map();
    this.io = null;
    this.reconnectTimers = new Map();
  }

  setIO(ioInstance) {
    this.io = ioInstance;
    this.startGlobalMetricsBroadcast();
  }

  getConnectedSessionsCount() {
    let count = 0;
    for (const session of this.sessions.values()) {
      if (session.status === 'connected') count++;
    }
    return count;
  }

  getSessionStatus(username) {
    const s = this.sessions.get(username);
    if (!s) return { status: 'disconnected', pairingCode: null, qr: null, uptime: '0m' };
    const uptimeStr = formatUptime(s.connectedAt ? Date.now() - s.connectedAt : 0);
    return {
      status: s.status,
      pairingCode: s.pairingCode,
      qr: s.qrDataUrl,
      uptime: uptimeStr
    };
  }

  emitToUser(username, event, data) {
    if (this.io) {
      this.io.to(`user_${username}`).emit(event, data);
    }
  }

  emitUserMetrics(username) {
    const session = this.sessions.get(username);
    const user = db.getUser(username);
    if (!user) return;

    const metrics = db.getMetrics(username) || { total_sent: 0, total_failed: 0 };
    const slots = db.getUserSlots(username);
    const activeSlots = slots.filter(s => s.active === 1).length;
    const uptimeMs = (session && session.connectedAt) ? (Date.now() - session.connectedAt) : 0;

    const memUsage = process.memoryUsage();
    const ramUsedMB = Math.round(memUsage.rss / (1024 * 1024));
    const ramTotalGB = (os.totalmem() / (1024 * 1024 * 1024)).toFixed(1);

    const data = {
      username,
      status: session ? session.status : 'disconnected',
      uptime: formatUptime(uptimeMs),
      total_sent: metrics.total_sent,
      total_failed: metrics.total_failed,
      active_slots: activeSlots,
      max_slots: user.max_slots,
      ram_used_mb: ramUsedMB,
      ram_total_gb: ramTotalGB,
      active_bots: this.getConnectedSessionsCount()
    };

    this.emitToUser(username, 'metrics_update', data);
  }

  startGlobalMetricsBroadcast() {
    setInterval(() => {
      for (const username of this.sessions.keys()) {
        this.emitUserMetrics(username);
      }
    }, 5000);
  }

  async startSession(username, requestPairing = false) {
    const user = db.getUser(username);
    if (!user || user.status === 'suspended') {
      return { success: false, message: 'Usuario no existe o está suspendido' };
    }

    if (this.sessions.has(username)) {
      const existing = this.sessions.get(username);
      if (existing.status === 'connected') {
        return { success: true, message: 'Sesión ya conectada', alreadyConnected: true };
      }
    }

    if (this.reconnectTimers.has(username)) {
      clearTimeout(this.reconnectTimers.get(username));
      this.reconnectTimers.delete(username);
    }

    const sessionDir = path.join(__dirname, '..', 'sessions', username);
    if (!fs.existsSync(sessionDir)) {
      fs.mkdirSync(sessionDir, { recursive: true });
    }

    const { state, saveCreds } = await useMultiFileAuthState(sessionDir);
    const { version } = await fetchLatestBaileysVersion();

    const sock = makeWASocket({
      version,
      logger: pino({ level: 'silent' }),
      printQRInTerminal: false,
      auth: state,
      browser: ['Ubuntu', 'Chrome', '120.0.6099.109'],
      syncFullHistory: false
    });

    const sessionData = {
      sock,
      username,
      phone: user.phone,
      status: 'connecting',
      pairingCode: null,
      qrDataUrl: null,
      connectedAt: null
    };

    this.sessions.set(username, sessionData);

    if (requestPairing && !sock.authState.creds.registered) {
      setTimeout(async () => {
        try {
          const cleanPhone = user.phone.replace(/[^0-9]/g, '');
          const code = await sock.requestPairingCode(cleanPhone);
          sessionData.pairingCode = code;
          this.emitToUser(username, 'pairing_code', { code });
        } catch (err) {
          console.error(`[Pairing Error] ${username}:`, err.message);
          this.emitToUser(username, 'session_error', { message: 'Error solicitando Pairing Code' });
        }
      }, 1500);
    }

    sock.ev.on('connection.update', async (update) => {
      const { connection, lastDisconnect, qr } = update;

      if (qr) {
        try {
          const qrDataUrl = await qrcode.toDataURL(qr);
          sessionData.qrDataUrl = qrDataUrl;
          this.emitToUser(username, 'qr_update', { qr: qrDataUrl });
        } catch (e) {
          console.error(`[QR Gen Error] ${username}:`, e.message);
        }
      }

      if (connection === 'open') {
        sessionData.status = 'connected';
        sessionData.connectedAt = Date.now();
        sessionData.pairingCode = null;
        sessionData.qrDataUrl = null;
        db.updateLastConnected(username);

        this.emitToUser(username, 'connection_status', { status: 'connected' });
        this.emitUserMetrics(username);
        console.log(`[Baileys] Sesión lista y conectada: ${username} (+${user.phone})`);
      }

      if (connection === 'close') {
        const statusCode = lastDisconnect?.error?.output?.statusCode;
        const isLoggedOut = statusCode === DisconnectReason.loggedOut;

        sessionData.status = 'disconnected';
        sessionData.connectedAt = null;
        this.emitToUser(username, 'connection_status', { status: 'disconnected' });

        if (isLoggedOut) {
          console.log(`[Baileys] Sesión cerrada permanentemente: ${username}`);
          db.updateLastError(username, 'Sesión cerrada (LoggedOut)');
          this.cleanupSessionFolder(username);
          this.sessions.delete(username);
        } else {
          db.updateLastError(username, `Desconexión temporal (${statusCode || 'red'})`);
          const currentUser = db.getUser(username);
          if (currentUser && currentUser.status === 'active') {
            console.log(`[Baileys] Reintentando reconexión en 5s para: ${username}`);
            const timer = setTimeout(() => {
              this.startSession(username, false).catch((err) => {
                console.error(`[Reconnection Error] ${username}:`, err.message);
              });
            }, 5000);
            this.reconnectTimers.set(username, timer);
          }
        }
      }
    });

    sock.ev.on('creds.update', saveCreds);

    // Escucha universal: itera sobre todos los mensajes recibidos
    sock.ev.on('messages.upsert', async ({ messages }) => {
      try {
        if (!messages || messages.length === 0) return;

        for (const msg of messages) {
          if (!msg || !msg.message) continue;

          // Descartar audios
          const unwrapped = unwrapMessage(msg.message);
          if (unwrapped.audioMessage) continue;

          const isFromMe = Boolean(msg.key.fromMe);
          const senderJid = msg.key.participant || msg.key.remoteJid || '';
          const senderPhone = senderJid.split('@')[0].split(':')[0].replace(/[^0-9]/g, '');
          const authorizedPhone = user.phone.replace(/[^0-9]/g, '');

          // Validar dueño (si es fromMe o si coincide el teléfono normalizado)
          const isOwner = isFromMe || (normalizePhone(senderPhone) === normalizePhone(authorizedPhone));

          const messageContent = extractMessageText(msg).trim();
          if (!messageContent) continue;

          // Solo procesar si empieza con punto
          if (messageContent.startsWith('.')) {
            console.log(`📩 [Comando Recibido] De: ${senderPhone || 'Tú (Web/PC)'} | Texto: "${messageContent}"`);

            if (!isOwner) {
              console.log(`⚠️ Ignorado: ${senderPhone} no es el dueño.`);
              continue;
            }

            const targetJid = msg.key.remoteJid;
            const result = await handleCommand(sock, msg, messageContent, sessionData, this);

            // Si el comando falló o no existe: Reacción ❌ + Explicación y Sugerencia
            if (!result || !result.success) {
              try {
                await sock.sendMessage(targetJid, { react: { text: '❌', key: msg.key } });
              } catch (e) {}

              const errorReason = result?.reason || `El comando "${messageContent.split(' ')[0]}" no existe en el sistema.`;
              const errorSolution = result?.suggestion || `• Escribe *.menu* para abrir el panel de control.\n• Escribe *.guia* para ver el paso a paso.\n• Si querías configurar un anuncio usa: *.setslot 1 <texto o foto>*\n• Si querías activarlo usa: *.iniciar 1*\n• Si querías probarlo usa: *.probar 1*`;

              const helpResponse = `❌ *COMANDO NO VÁLIDO*

⚠️ *Razón:* ${errorReason}

💡 *Cómo solucionarlo:*
${errorSolution}`;

              await sock.sendMessage(targetJid, { text: helpResponse }, { quoted: msg });
            } else {
              // Comando ejecutado con éxito: Reacción ✅
              try {
                await sock.sendMessage(targetJid, { react: { text: '✅', key: msg.key } });
              } catch (e) {}
            }
          }
        }
      } catch (err) {
        console.error(`[Command Error Handler] ${username}:`, err.message);
      }
    });

    return { success: true, message: 'Motor de sesión Baileys inicializado' };
  }

  async logoutSession(username) {
    const session = this.sessions.get(username);
    if (session && session.sock) {
      try {
        await session.sock.logout();
      } catch (e) {}
    }
    this.cleanupSessionFolder(username);
    this.sessions.delete(username);
    this.emitToUser(username, 'connection_status', { status: 'disconnected' });
    return { success: true, message: 'Sesión desvinculada exitosamente' };
  }

  cleanupSessionFolder(username) {
    const sessionDir = path.join(__dirname, '..', 'sessions', username);
    try {
      if (fs.existsSync(sessionDir)) {
        fs.rmSync(sessionDir, { recursive: true, force: true });
      }
    } catch (e) {
      console.error(`[Cleanup Error] ${username}:`, e.message);
    }
  }

  initAllActiveSessions() {
    console.log('[BotManager] Restaurando sesiones guardadas...');
    const users = db.getAllUsers();
    for (const user of users) {
      if (user.status === 'active') {
        const sessionDir = path.join(__dirname, '..', 'sessions', user.username);
        const credsFile = path.join(sessionDir, 'creds.json');
        if (fs.existsSync(credsFile)) {
          console.log(`[BotManager] Autoconectando sesión: ${user.username}`);
          this.startSession(user.username, false).catch(err => {
            console.error(`[Boot Error] ${user.username}:`, err.message);
          });
        }
      }
    }
  }
}

module.exports = new BotManager();
END_JS

echo "📋 [2/4] Verificando Base Commands y Broadcast Commands..."
node -c src/botManager.js
node -c src/commands/baseCommands.js
node -c src/commands/broadcastCommands.js
node -c src/scheduler.js

echo "✅ Código 100% verificado sin errores de sintaxis."