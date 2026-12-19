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
const { handleGroupCommand, isSenderAdmin } = require('./commands/groupCommands');
const aiService = require('./services/aiService');

const lastAIReplyMap = new Map();

function normalizePhone(p) {
  let clean = (p || '').split('@')[0].split(':')[0].replace(/[^0-9]/g, '');
  if (clean.startsWith('521') && clean.length === 13) clean = '52' + clean.slice(3);
  return clean;
}

function getSessionDir(username) {
  const p1 = path.join(__dirname, '..', 'sessions', username);
  const p2 = path.join(__dirname, '..', 'data', 'sessions', username);
  if (fs.existsSync(path.join(p2, 'creds.json'))) return p2;
  if (fs.existsSync(path.join(p1, 'creds.json'))) return p1;
  return process.env.RAILWAY_ENVIRONMENT ? p2 : p1;
}

function unwrapMessage(m) {
  if (!m) return {};
  let cur = m;
  while (cur) {
    if (cur.deviceSentMessage?.message) cur = cur.deviceSentMessage.message;
    else if (cur.ephemeralMessage?.message) cur = cur.ephemeralMessage.message;
    else if (cur.viewOnceMessage?.message) cur = cur.viewOnceMessage.message;
    else if (cur.viewOnceMessageV2?.message) cur = cur.viewOnceMessageV2.message;
    else if (cur.documentWithCaptionMessage?.message) cur = cur.documentWithCaptionMessage.message;
    else break;
  }
  return cur || {};
}

function extractMessageText(msg) {
  if (!msg || !msg.message) return '';
  const m = unwrapMessage(msg.message);
  return (m.conversation || m.extendedTextMessage?.text || m.imageMessage?.caption || m.videoMessage?.caption || '').trim();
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
    return {
      status: s.status,
      pairingCode: s.pairingCode,
      qr: s.qrDataUrl,
      uptime: formatUptime(s.connectedAt ? Date.now() - s.connectedAt : 0)
    };
  }

  emitToUser(username, event, data) {
    if (this.io) this.io.to(`user_${username}`).emit(event, data);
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

    const data = {
      username,
      status: session ? session.status : 'disconnected',
      uptime: formatUptime(uptimeMs),
      total_sent: metrics.total_sent,
      total_failed: metrics.total_failed,
      active_slots: activeSlots,
      max_slots: user.max_slots,
      mod_diffusion: user.mod_diffusion,
      mod_ai_sales: user.mod_ai_sales,
      mod_group_admin: user.mod_group_admin,
      ram_used_mb: Math.round(memUsage.rss / (1024 * 1024)),
      ram_total_gb: (os.totalmem() / (1024 * 1024 * 1024)).toFixed(1),
      active_bots: this.getConnectedSessionsCount()
    };
    this.emitToUser(username, 'metrics_update', data);
  }

  startGlobalMetricsBroadcast() {
    setInterval(() => {
      for (const username of this.sessions.keys()) this.emitUserMetrics(username);
    }, 5000);
  }

  async startSession(username, requestPairing = false) {
    const user = db.getUser(username);
    if (!user || user.status === 'suspended') return { success: false, message: 'Usuario no activo' };

    if (this.sessions.has(username)) {
      const existing = this.sessions.get(username);
      if (existing.status === 'connected') return { success: true, message: 'Sesión ya conectada' };
    }

    if (this.reconnectTimers.has(username)) {
      clearTimeout(this.reconnectTimers.get(username));
      this.reconnectTimers.delete(username);
    }

    const sessionDir = getSessionDir(username);
    if (!fs.existsSync(sessionDir)) fs.mkdirSync(sessionDir, { recursive: true });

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
          this.emitToUser(username, 'session_error', { message: 'Error en Pairing Code' });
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
        } catch (e) {}
      }

      if (connection === 'open') {
        sessionData.status = 'connected';
        sessionData.connectedAt = Date.now();
        db.updateLastConnected(username);
        this.emitToUser(username, 'connection_status', { status: 'connected' });
        this.emitUserMetrics(username);
        console.log(`[Baileys] Sesión lista y conectada: ${username} (+${user.phone})`);
      }

      if (connection === 'close') {
        const isLoggedOut = lastDisconnect?.error?.output?.statusCode === DisconnectReason.loggedOut;
        sessionData.status = 'disconnected';
        sessionData.connectedAt = null;
        this.emitToUser(username, 'connection_status', { status: 'disconnected' });

        if (isLoggedOut) {
          console.log(`[Baileys] Sesión cerrada (LoggedOut): ${username}`);
          this.cleanupSessionFolder(username);
          this.sessions.delete(username);
        } else {
          const cu = db.getUser(username);
          if (cu && cu.status === 'active') {
            const timer = setTimeout(() => {
              this.startSession(username, false).catch(() => {});
            }, 5000);
            this.reconnectTimers.set(username, timer);
          }
        }
      }
    });

    sock.ev.on('creds.update', saveCreds);

    // Rastreador de reacciones del Comunicador
    sock.ev.on('messages.reaction', async (reactions) => {
      try {
        if (!reactions) return;
        for (const r of reactions) {
          const msgId = r.key?.id;
          const emoji = r.reaction?.text;
          if (!msgId || !emoji) continue;
          const notice = db.getNoticeByMessageId(msgId);
          if (!notice || notice.status !== 'active') continue;
          const pJid = r.key?.participant || r.participant || r.key?.remoteJid;
          if (!pJid) continue;
          db.recordNoticeReaction(notice.id, pJid, emoji);

          const meta = await sock.groupMetadata(notice.group_jid);
          const reacted = new Set(db.getNoticeReactions(notice.id).map(x => x.participant_jid.split('@')[0].split(':')[0]));
          const botClean = sock.user.id.split('@')[0].split(':')[0];
          const senderClean = notice.sender_jid.split('@')[0].split(':')[0];
          const pending = meta.participants.filter(p => {
            const c = p.id.split('@')[0].split(':')[0];
            return c !== botClean && c !== senderClean && !reacted.has(c);
          });
          if (pending.length === 0) {
            db.updateNoticeNextRun(notice.id, null, notice.reminder_count, 'completed');
            await sock.sendMessage(notice.group_jid, { text: '🎉 *¡TODOS ENTERADOS!*

Todos los integrantes confirmaron con su reacción.' });
          }
        }
      } catch (e) {}
    });

    // Bienvenida en grupos
    sock.ev.on('group-participants.update', async ({ id, participants, action }) => {
      try {
        if (action !== 'add') return;
        const cfg = db.getGroupSettings(id);
        if (!cfg || cfg.welcome !== 1) return;
        const tpl = cfg.welcome_text || '¡Hola @user! Bienvenido(a) al grupo.';
        for (const uJid of participants) {
          const msg = tpl.replace(/@user/gi, `@${uJid.split('@')[0]}`);
          await sock.sendMessage(id, { text: msg, mentions: [uJid] });
        }
      } catch (e) {}
    });

    // Mensajes entrantes
    sock.ev.on('messages.upsert', async ({ messages }) => {
      try {
        if (!messages || messages.length === 0) return;
        for (const msg of messages) {
          if (!msg || !msg.message) continue;
          const unwrapped = unwrapMessage(msg.message);
          if (unwrapped.audioMessage) continue;

          const remoteJid = msg.key.remoteJid || '';
          const isGroup = remoteJid.endsWith('@g.us');
          const isFromMe = Boolean(msg.key.fromMe);

          const senderJid = msg.key.participant || remoteJid;
          const senderPhone = senderJid.split('@')[0].split(':')[0].replace(/[^0-9]/g, '');
          const authorizedPhone = user.phone.replace(/[^0-9]/g, '');
          const isOwner = isFromMe || (normalizePhone(senderPhone) === normalizePhone(authorizedPhone));

          const messageContent = extractMessageText(msg);
          if (!messageContent) continue;

          // Grupos
          if (isGroup) {
            const groupSettings = db.getGroupSettings(remoteJid) || {};
            if (groupSettings.antilink === 1 && !isFromMe) {
              const hasLink = /chat\.whatsapp\.com\/[a-zA-Z0-9]+/i.test(messageContent);
              if (hasLink) {
                const isAdmin = await isSenderAdmin(sock, remoteJid, senderJid);
                if (!isAdmin) {
                  try {
                    await sock.sendMessage(remoteJid, { delete: msg.key });
                    await sock.groupParticipantsUpdate(remoteJid, [senderJid], 'remove');
                    await sock.sendMessage(remoteJid, { text: `🛡️ @${senderPhone} expulsado por enviar enlaces.`, mentions: [senderJid] });
                  } catch (e) {}
                  continue;
                }
              }
            }

            if (messageContent.startsWith('.')) {
              console.log(`👥 [Comando Grupo] ${remoteJid} | De: ${senderPhone} | Texto: "${messageContent}"`);
              await handleGroupCommand(sock, msg, messageContent, remoteJid, senderJid, user, isOwner);
            }
            continue;
          }

          // Privado Dueño
          if (messageContent.startsWith('.')) {
            console.log(`📩 [Comando Privado] ${username} | De: ${senderPhone || 'Tú'} | Texto: "${messageContent}"`);
            if (!isOwner) continue;

            const result = await handleCommand(sock, msg, messageContent, sessionData, this);
            if (!result || !result.success) {
              try { await sock.sendMessage(remoteJid, { react: { text: '❌', key: msg.key } }); } catch (e) {}
              const reason = result?.reason || `El comando "${messageContent.split(' ')[0]}" no existe.`;
              const suggestion = result?.suggestion || '• Escribe *.menu* para abrir el panel.
• Escribe *.guia* para ver el instructivo.';
              await sock.sendMessage(remoteJid, { text: `❌ *COMANDO NO VÁLIDO*

⚠️ *Razón:* ${reason}

💡 *Cómo solucionarlo:*
${suggestion}` }, { quoted: msg });
            } else {
              try { await sock.sendMessage(remoteJid, { react: { text: '✅', key: msg.key } }); } catch (e) {}
            }
            continue;
          }

          // Privado Cliente Externo (IA Ventas)
          if (!isOwner && !isFromMe) {
            if (!db.isAIActive(username)) continue;
            const lastTime = lastAIReplyMap.get(remoteJid) || 0;
            if (Date.now() - lastTime < 3000) continue;
            lastAIReplyMap.set(remoteJid, Date.now());

            console.log(`🤖 [Cliente Privado] +${senderPhone}: "${messageContent}"`);
            try {
              await sock.sendPresenceUpdate('composing', remoteJid);
              const aiReply = await aiService.generateSalesResponse(username, messageContent);
              if (aiReply) await sock.sendMessage(remoteJid, { text: aiReply });
            } catch (err) {}
          }
        }
      } catch (err) {
        console.error('[Upsert Error]', err.message);
      }
    });

    return { success: true, message: 'Motor iniciado' };
  }

  async logoutSession(username) {
    const session = this.sessions.get(username);
    if (session && session.sock) {
      try { await session.sock.logout(); } catch (e) {}
    }
    this.cleanupSessionFolder(username);
    this.sessions.delete(username);
    this.emitToUser(username, 'connection_status', { status: 'disconnected' });
    return { success: true, message: 'Desvinculado' };
  }

  cleanupSessionFolder(username) {
    const p1 = path.join(__dirname, '..', 'sessions', username);
    const p2 = path.join(__dirname, '..', 'data', 'sessions', username);
    try { if (fs.existsSync(p1)) fs.rmSync(p1, { recursive: true, force: true }); } catch (e) {}
    try { if (fs.existsSync(p2)) fs.rmSync(p2, { recursive: true, force: true }); } catch (e) {}
  }

  initAllActiveSessions() {
    console.log('[BotManager] Restaurando sesiones guardadas...');
    const users = db.getAllUsers();
    for (const user of users) {
      if (user.status === 'active') {
        const dir = getSessionDir(user.username);
        const credsFile = path.join(dir, 'creds.json');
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
