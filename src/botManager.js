
async function sendTelegramAlert(text) {
  const token = process.env.TELEGRAM_BOT_TOKEN;
  const chatId = process.env.TELEGRAM_CHAT_ID;
  if (!token || !chatId) return;
  try {
    await fetch(`https://api.telegram.org/bot${token}/sendMessage`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ chat_id: chatId, text, parse_mode: 'HTML' })
    });
    console.log('📬 [Alerta Telegram] Notificación de desconexión enviada.');
  } catch (err) {
    console.error('❌ [Telegram Error]', err.message);
  }
}

async function sendWhatsAppAdminAlert(botManager, text) {
  const adminPhone = (process.env.ADMIN_NOTIFICATION_PHONE || '').replace(/[^0-9]/g, '');
  if (!adminPhone) return;
  const targetJid = adminPhone + '@s.whatsapp.net';

  for (const [uname, session] of botManager.sessions.entries()) {
    if (session.status === 'connected' && session.sock) {
      try {
        await session.sock.sendMessage(targetJid, { text });
        console.log(`📱 [Alerta WhatsApp] Enviada a tu número +${adminPhone} desde la sesión ${uname}`);
        return;
      } catch (e) {}
    }
  }
}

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
const aiService = require('./services/aiService');\nconst masterOrchestrator = require('./masterOrchestrator');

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

  setIO(io) {
    this.io = io;
    setInterval(() => {
      for (const u of this.sessions.keys()) this.emitUserMetrics(u);
    }, 5000);
  }

  getConnectedSessionsCount() {
    let c = 0;
    for (const s of this.sessions.values()) if (s.status === 'connected') c++;
    return c;
  }

  getSessionStatus(username) {
    const s = this.sessions.get(username);
    if (!s) return { status: 'disconnected', pairingCode: null, qr: null, uptime: '0m' };
    return { status: s.status, pairingCode: s.pairingCode, qr: s.qrDataUrl, uptime: formatUptime(s.connectedAt ? Date.now() - s.connectedAt : 0) };
  }

  emitToUser(username, event, data) {
    if (this.io) this.io.to(`user_${username}`).emit(event, data);
  }

  emitUserMetrics(username) {
    const s = this.sessions.get(username);
    const u = db.getUser(username);
    if (!u) return;
    const m = db.getMetrics(username) || { total_sent: 0, total_failed: 0 };
    const slots = db.getUserSlots(username);
    const act = slots.filter(x => x.active === 1).length;
    const mem = process.memoryUsage();
    this.emitToUser(username, 'metrics_update', {
      username,
      status: s ? s.status : 'disconnected',
      uptime: formatUptime(s && s.connectedAt ? Date.now() - s.connectedAt : 0),
      total_sent: m.total_sent,
      total_failed: m.total_failed,
      active_slots: act,
      max_slots: u.max_slots,
      mod_diffusion: u.mod_diffusion,
      mod_ai_sales: u.mod_ai_sales,
      mod_group_admin: u.mod_group_admin,
      ram_used_mb: Math.round(mem.rss / 1048576),
      ram_total_gb: (os.totalmem() / 1073741824).toFixed(1),
      active_bots: this.getConnectedSessionsCount()
    });
  }

  async startSession(username, requestPairing = false) {
    const u = db.getUser(username);
    if (!u || u.status === 'suspended') return { success: false, message: 'Usuario inactivo' };
    if (this.sessions.has(username) && this.sessions.get(username).status === 'connected') return { success: true };

    if (this.reconnectTimers.has(username)) {
      clearTimeout(this.reconnectTimers.get(username));
      this.reconnectTimers.delete(username);
    }

    const sDir = getSessionDir(username);
    if (!fs.existsSync(sDir)) fs.mkdirSync(sDir, { recursive: true });

    const { state, saveCreds } = await useMultiFileAuthState(sDir);
    const { version } = await fetchLatestBaileysVersion();

    const sock = makeWASocket({
      version,
      logger: pino({ level: 'silent' }),
      printQRInTerminal: false,
      auth: state,
      browser: ['Ubuntu', 'Chrome', '120.0.6099.109'],
      syncFullHistory: false,
      getMessage: async () => undefined
    });

    const sData = { sock, username, phone: u.phone, status: 'connecting', pairingCode: null, qrDataUrl: null, connectedAt: null };
    this.sessions.set(username, sData);

    if (requestPairing && !sock.authState.creds.registered) {
      setTimeout(async () => {
        try {
          const code = await sock.requestPairingCode(u.phone.replace(/[^0-9]/g, ''));
          sData.pairingCode = code;
          this.emitToUser(username, 'pairing_code', { code });
        } catch {}
      }, 1500);
    }

    sock.ev.on('connection.update', async (up) => {
      const { connection, lastDisconnect, qr } = up;
      if (qr) {
        try { sData.qrDataUrl = await qrcode.toDataURL(qr); this.emitToUser(username, 'qr_update', { qr: sData.qrDataUrl }); } catch {}
      }
      if (connection === 'open') {
        sData.status = 'connected';
        sData.connectedAt = Date.now();
        db.updateLastConnected(username);
        this.emitToUser(username, 'connection_status', { status: 'connected' });
        this.emitUserMetrics(username);
        console.log(`[Baileys] Sesión lista y conectada: ${username} (+${u.phone})`);
      }
      if (connection === 'close') {
        const statusCode = lastDisconnect?.error?.output?.statusCode;
        const isLoggedOut = statusCode === DisconnectReason.loggedOut;
        const reasonStr = isLoggedOut ? 'Sesión cerrada (LoggedOut)' : `Desconexión de red (${statusCode || 'red'})`;
        const timeStr = new Intl.DateTimeFormat('es-MX', { timeZone: 'America/Mexico_City', hour: '2-digit', minute: '2-digit', second: '2-digit', hour12: false }).format(new Date());

        const tMsg = `🚨 <b>ALERTA DE DESCONEXIÓN - BOT MAESTRO</b>\n\n👤 <b>Usuario:</b> ${username}\n📱 <b>Teléfono:</b> +${user.phone}\n⚠️ <b>Causa:</b> ${reasonStr}\n⏰ <b>Hora:</b> ${timeStr} (CDMX)`;
        const wMsg = `🚨 *ALERTA DE DESCONEXIÓN - BOT MAESTRO*\n\n👤 *Usuario:* ${username}\n📱 *Teléfono:* +${user.phone}\n⚠️ *Causa:* ${reasonStr}\n⏰ *Hora:* ${timeStr} (CDMX)\n\n👉 Entra a tu panel para re-vincular si fue cerrada.`;

        sendTelegramAlert(tMsg);
        sendWhatsAppAdminAlert(this, wMsg);

        const loggedOut = lastDisconnect?.error?.output?.statusCode === DisconnectReason.loggedOut;
        sData.status = 'disconnected';
        sData.connectedAt = null;
        this.emitToUser(username, 'connection_status', { status: 'disconnected' });
        if (loggedOut) {
          console.log(`[Baileys] Sesión cerrada: ${username}`);
          this.cleanupSessionFolder(username);
          this.sessions.delete(username);
        } else {
          const cur = db.getUser(username);
          if (cur && cur.status === 'active') {
            const tm = setTimeout(() => this.startSession(username, false).catch(() => {}), 5000);
            this.reconnectTimers.set(username, tm);
          }
        }
      }
    });

    sock.ev.on('creds.update', saveCreds);

    // Reacciones comunicador
    sock.ev.on('messages.reaction', async (reactions) => {
      try {
        if (!reactions) return;
        for (const r of reactions) {
          const msgId = r.key?.id, emoji = r.reaction?.text;
          if (!msgId || !emoji) continue;
          const notice = db.getNoticeByMessageId(msgId);
          if (!notice || notice.status !== 'active') continue;
          const pJid = r.key?.participant || r.participant || r.key?.remoteJid;
          if (!pJid) continue;
          db.recordNoticeReaction(notice.id, pJid, emoji);
          const meta = await sock.groupMetadata(notice.group_jid);
          const reacted = new Set(db.getNoticeReactions(notice.id).map(x => x.participant_jid.split('@')[0].split(':')[0]));
          const bCl = sock.user.id.split('@')[0].split(':')[0], sCl = notice.sender_jid.split('@')[0].split(':')[0];
          const pend = meta.participants.filter(p => { const c = p.id.split('@')[0].split(':')[0]; return c !== bCl && c !== sCl && !reacted.has(c); });
          if (pend.length === 0) {
            db.updateNoticeNextRun(notice.id, null, notice.reminder_count, 'completed');
            await sock.sendMessage(notice.group_jid, { text: '🎉 *¡TODOS ENTERADOS!*\n\nTodos los integrantes confirmaron con su reacción.' });
          }
        }
      } catch {}
    });

    // Bienvenida
    sock.ev.on('group-participants.update', async ({ id, participants, action }) => {
      try {
        if (action !== 'add') return;
        const cfg = db.getGroupSettings(id);
        if (!cfg || cfg.welcome !== 1) return;
        const tpl = cfg.welcome_text || '¡Hola @user! Bienvenido(a) al grupo.';
        for (const uJid of participants) {
          await sock.sendMessage(id, { text: tpl.replace(/@user/gi, `@${uJid.split('@')[0]}`), mentions: [uJid] });
        }
      } catch {}
    });

    // Mensajes entrantes
    sock.ev.on('messages.upsert', async ({ messages }) => {
      try {
        if (!messages?.length) return;
        for (const msg of messages) {
          if (!msg?.message) continue;
          const unwrapped = unwrapMessage(msg.message);
          if (unwrapped.audioMessage) continue;

          const rJid = msg.key.remoteJid || '', isGroup = rJid.endsWith('@g.us'), fromMe = Boolean(msg.key.fromMe);
          const sJid = msg.key.participant || rJid;
          const sPhone = sJid.split('@')[0].split(':')[0].replace(/[^0-9]/g, '');
          const aPhone = u.phone.replace(/[^0-9]/g, '');
          const isOwner = fromMe || (normalizePhone(sPhone) === normalizePhone(aPhone));
          const textContent = extractMessageText(msg);
          if (!textContent) continue;

          if (isGroup) {
            const gSettings = db.getGroupSettings(rJid) || {};
            if (gSettings.antilink === 1 && !fromMe && /chat\.whatsapp\.com\/[a-zA-Z0-9]+/i.test(textContent)) {
              const isAdmin = await isSenderAdmin(sock, rJid, sJid);
              if (!isAdmin) {
                try {
                  await sock.sendMessage(rJid, { delete: msg.key });
                  await sock.groupParticipantsUpdate(rJid, [sJid], 'remove');
                  await sock.sendMessage(rJid, { text: `🛡️ @${sPhone} expulsado por enviar enlaces.`, mentions: [sJid] });
                } catch {}
                continue;
              }
            }
            if (textContent.startsWith('.')) {
              console.log(`👥 [Grupo] ${rJid} | De: ${sPhone} | "${textContent}"`);
              const res = await handleGroupCommand(sock, msg, textContent, rJid, sJid, u, isOwner);
              if (res && res.handled) {
                try {
                  await sock.sendMessage(rJid, {
                    react: { text: res.success ? '✅' : '❌', key: msg.key }
                  });
                } catch (e) {}
              }
            }
            continue;
          }

          // Privado
          if (textContent.startsWith('.')) {
            console.log(`📩 [Privado] ${username} | De: ${sPhone || 'Tú'} | "${textContent}"`);
            if (!isOwner) continue;
            const res = await handleCommand(sock, msg, textContent, sData, this);
            if (!res || !res.success) {
              try { await sock.sendMessage(rJid, { react: { text: '❌', key: msg.key } }); } catch {}
              const reason = res?.reason || `El comando "${textContent.split(' ')[0]}" no existe.`;
              const sugg = res?.suggestion || '• Escribe *.menu* para abrir el panel.\n• Escribe *.guia* para ver el instructivo.';
              await sock.sendMessage(rJid, { text: `❌ *COMANDO NO VÁLIDO*\n\n⚠️ *Razón:* ${reason}\n\n💡 *Cómo solucionarlo:*\n${sugg}` }, { quoted: msg });
            } else {
              try { await sock.sendMessage(rJid, { react: { text: '✅', key: msg.key } }); } catch {}
            }
            continue;
          }

          // IA Ventas
          if (!isOwner && !fromMe && db.isAIActive(username)) {
            const last = lastAIReplyMap.get(rJid) || 0;
            if (Date.now() - last < 3000) continue;
            lastAIReplyMap.set(rJid, Date.now());
            console.log(`🤖 [IA] +${sPhone}: "${textContent}"`);
            try {
              await sock.sendPresenceUpdate('composing', rJid);
              const reply = await aiService.generateSalesResponse(username, textContent);
              if (reply) await sock.sendMessage(rJid, { text: reply });
            } catch {}
          }
        }
      } catch (err) {
        console.error('[Upsert Error]', err.message);
      }
    });

    return { success: true };
  }

  async logoutSession(username) {
    const s = this.sessions.get(username);
    if (s?.sock) { try { await s.sock.logout(); } catch {} }
    this.cleanupSessionFolder(username);
    this.sessions.delete(username);
    this.emitToUser(username, 'connection_status', { status: 'disconnected' });
    return { success: true };
  }

  cleanupSessionFolder(username) {
    const p1 = path.join(__dirname, '..', 'sessions', username);
    const p2 = path.join(__dirname, '..', 'data', 'sessions', username);
    try { if (fs.existsSync(p1)) fs.rmSync(p1, { recursive: true, force: true }); } catch {}
    try { if (fs.existsSync(p2)) fs.rmSync(p2, { recursive: true, force: true }); } catch {}
  }

  initAllActiveSessions() {
    console.log('[BotManager] Restaurando sesiones guardadas...');
    const users = db.getAllUsers();
    for (const u of users) {
      if (u.status === 'active') {
        const sDir = getSessionDir(u.username);
        if (fs.existsSync(path.join(sDir, 'creds.json'))) {
          console.log(`[BotManager] Autoconectando sesión: ${u.username}`);
          this.startSession(u.username, false).catch(e => console.error(`[Boot Error] ${u.username}:`, e.message));
        }
      }
    }
  }
}

module.exports = new BotManager();
