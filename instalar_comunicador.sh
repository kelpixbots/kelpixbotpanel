#!/usr/bin/env bash
set -e

echo "📦 [1/4] Actualizando Base de Datos con tablas de Comunicados y Reacciones..."

# 1. src/database.js
cat << 'END_JS' > src/database.js
const Database = require('better-sqlite3');
const path = require('path');
const fs = require('fs');

const dataDir = path.join(__dirname, '..', 'data');
if (!fs.existsSync(dataDir)) {
  fs.mkdirSync(dataDir, { recursive: true });
}

const uploadsDir = path.join(__dirname, '..', 'uploads');
if (!fs.existsSync(uploadsDir)) {
  fs.mkdirSync(uploadsDir, { recursive: true });
}

const db = new Database(path.join(dataDir, 'bot_maestro.db'));
db.pragma('journal_mode = WAL');
db.pragma('foreign_keys = ON');

db.exec(`
  CREATE TABLE IF NOT EXISTS users (
    username TEXT PRIMARY KEY,
    phone TEXT NOT NULL,
    status TEXT DEFAULT 'active' CHECK(status IN ('active', 'suspended')),
    max_slots INTEGER DEFAULT 100,
    mod_diffusion INTEGER DEFAULT 1,
    mod_ai_sales INTEGER DEFAULT 1,
    mod_group_admin INTEGER DEFAULT 1,
    ai_active INTEGER DEFAULT 1,
    theme TEXT DEFAULT 'dark',
    created_at DATETIME DEFAULT CURRENT_TIMESTAMP
  );

  CREATE TABLE IF NOT EXISTS slots (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    username TEXT NOT NULL,
    slot_number INTEGER NOT NULL,
    text TEXT,
    image_path TEXT,
    schedule_type TEXT DEFAULT 'interval' CHECK(schedule_type IN ('interval', 'fixed')),
    interval_minutes INTEGER DEFAULT 240,
    fixed_hours TEXT,
    target_groups TEXT DEFAULT '[]',
    active INTEGER DEFAULT 0,
    next_run_at DATETIME,
    sent_count INTEGER DEFAULT 0,
    fail_count INTEGER DEFAULT 0,
    UNIQUE(username, slot_number),
    FOREIGN KEY(username) REFERENCES users(username) ON DELETE CASCADE
  );

  CREATE TABLE IF NOT EXISTS metrics (
    username TEXT PRIMARY KEY,
    total_sent INTEGER DEFAULT 0,
    total_failed INTEGER DEFAULT 0,
    last_connected_at DATETIME,
    last_error TEXT,
    FOREIGN KEY(username) REFERENCES users(username) ON DELETE CASCADE
  );

  CREATE TABLE IF NOT EXISTS catalog (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    username TEXT NOT NULL,
    type TEXT NOT NULL CHECK(type IN ('producto', 'menu', 'combo')),
    item_number INTEGER NOT NULL,
    content TEXT NOT NULL,
    image_path TEXT,
    UNIQUE(username, type, item_number),
    FOREIGN KEY(username) REFERENCES users(username) ON DELETE CASCADE
  );

  CREATE TABLE IF NOT EXISTS group_cache (
    username TEXT NOT NULL,
    group_index INTEGER NOT NULL,
    jid TEXT NOT NULL,
    name TEXT NOT NULL,
    PRIMARY KEY(username, group_index),
    FOREIGN KEY(username) REFERENCES users(username) ON DELETE CASCADE
  );

  CREATE TABLE IF NOT EXISTS group_settings (
    group_jid TEXT PRIMARY KEY,
    username TEXT NOT NULL,
    group_mode TEXT DEFAULT 'general',
    antilink INTEGER DEFAULT 0,
    welcome INTEGER DEFAULT 0,
    welcome_text TEXT,
    bye_text TEXT,
    admin_only_bot INTEGER DEFAULT 0,
    schedule_text TEXT,
    created_at DATETIME DEFAULT CURRENT_TIMESTAMP,
    FOREIGN KEY(username) REFERENCES users(username) ON DELETE CASCADE
  );

  CREATE TABLE IF NOT EXISTS notices (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    username TEXT NOT NULL,
    group_jid TEXT NOT NULL,
    group_name TEXT,
    message_id TEXT NOT NULL,
    sender_jid TEXT NOT NULL,
    text TEXT NOT NULL,
    deadline_at DATETIME NOT NULL,
    reminder_interval_hours INTEGER DEFAULT 4,
    reminder_count INTEGER DEFAULT 0,
    max_reminders INTEGER DEFAULT 3,
    status TEXT DEFAULT 'active' CHECK(status IN ('active', 'completed', 'expired')),
    created_at DATETIME DEFAULT CURRENT_TIMESTAMP,
    FOREIGN KEY(username) REFERENCES users(username) ON DELETE CASCADE
  );

  CREATE TABLE IF NOT EXISTS notice_reactions (
    notice_id INTEGER NOT NULL,
    participant_jid TEXT NOT NULL,
    emoji TEXT,
    reacted_at DATETIME DEFAULT CURRENT_TIMESTAMP,
    PRIMARY KEY(notice_id, participant_jid),
    FOREIGN KEY(notice_id) REFERENCES notices(id) ON DELETE CASCADE
  );
`);

try { db.exec('ALTER TABLE group_settings ADD COLUMN group_mode TEXT DEFAULT "general"'); } catch (e) {}

const dbRepo = {
  getUser: (username) => db.prepare('SELECT * FROM users WHERE username = ?').get(username),
  getUserByPhone: (phone) => db.prepare('SELECT * FROM users WHERE phone = ?').get(phone),
  getAllUsers: () => db.prepare(`
    SELECT u.*, 
           COALESCE(m.total_sent, 0) as total_sent, 
           COALESCE(m.total_failed, 0) as total_failed,
           m.last_connected_at,
           m.last_error
    FROM users u
    LEFT JOIN metrics m ON u.username = m.username
    ORDER BY u.created_at DESC
  `).all(),
  createUser: (username, phone, max_slots = 100) => {
    const cleanUser = username.trim().toLowerCase();
    const cleanPhone = phone.replace(/[^0-9]/g, '');
    const insertUser = db.transaction(() => {
      db.prepare(`
        INSERT INTO users (username, phone, max_slots, mod_diffusion, mod_ai_sales, mod_group_admin, ai_active) 
        VALUES (?, ?, ?, 1, 1, 1, 1)
      `).run(cleanUser, cleanPhone, max_slots);
      db.prepare('INSERT INTO metrics (username) VALUES (?)').run(cleanUser);
    });
    insertUser();
    return dbRepo.getUser(cleanUser);
  },
  updateUserStatus: (username, status) => db.prepare('UPDATE users SET status = ? WHERE username = ?').run(status, username),
  updateUserModules: (username, { mod_diffusion, mod_ai_sales, mod_group_admin }) => db.prepare(`
    UPDATE users SET mod_diffusion = ?, mod_ai_sales = ?, mod_group_admin = ? WHERE username = ?
  `).run(mod_diffusion ? 1 : 0, mod_ai_sales ? 1 : 0, mod_group_admin ? 1 : 0, username),
  setAIActive: (username, active) => db.prepare('UPDATE users SET ai_active = ? WHERE username = ?').run(active ? 1 : 0, username),
  isAIActive: (username) => {
    const u = dbRepo.getUser(username);
    return u ? (u.ai_active === 1 && u.mod_ai_sales === 1) : false;
  },
  deleteUser: (username) => db.prepare('DELETE FROM users WHERE username = ?').run(username),
  getMetrics: (username) => db.prepare('SELECT * FROM metrics WHERE username = ?').get(username),
  updateLastConnected: (username) => db.prepare("UPDATE metrics SET last_connected_at = CURRENT_TIMESTAMP, last_error = NULL WHERE username = ?").run(username),
  updateLastError: (username, errorMsg) => db.prepare('UPDATE metrics SET last_error = ? WHERE username = ?').run(errorMsg, username),
  incrementSent: (username) => db.prepare('UPDATE metrics SET total_sent = total_sent + 1 WHERE username = ?').run(username),
  incrementFailed: (username) => db.prepare('UPDATE metrics SET total_failed = total_failed + 1 WHERE username = ?').run(username),
  getUserSlots: (username) => db.prepare('SELECT * FROM slots WHERE username = ? ORDER BY slot_number ASC').all(username),
  getActiveSlotsCount: (username) => {
    const res = db.prepare('SELECT COUNT(*) as count FROM slots WHERE username = ? AND active = 1').get(username);
    return res ? res.count : 0;
  },
  getSlot: (username, slotNumber) => db.prepare('SELECT * FROM slots WHERE username = ? AND slot_number = ?').get(username, slotNumber),
  ensureSlotExists: (username, slotNumber) => {
    const existing = dbRepo.getSlot(username, slotNumber);
    if (!existing) {
      db.prepare(`INSERT INTO slots (username, slot_number, schedule_type, interval_minutes, active) VALUES (?, ?, 'interval', 240, 0)`).run(username, slotNumber);
      return dbRepo.getSlot(username, slotNumber);
    }
    return existing;
  },
  setSlotText: (username, slotNumber, text) => {
    dbRepo.ensureSlotExists(username, slotNumber);
    return db.prepare('UPDATE slots SET text = ? WHERE username = ? AND slot_number = ?').run(text, username, slotNumber);
  },
  setSlotImage: (username, slotNumber, imagePath) => {
    dbRepo.ensureSlotExists(username, slotNumber);
    return db.prepare('UPDATE slots SET image_path = ? WHERE username = ? AND slot_number = ?').run(imagePath, username, slotNumber);
  },
  clearSlotText: (username, slotNumber) => db.prepare('UPDATE slots SET text = NULL WHERE username = ? AND slot_number = ?').run(username, slotNumber),
  clearSlotImage: (username, slotNumber) => {
    const slot = dbRepo.getSlot(username, slotNumber);
    if (slot && slot.image_path && fs.existsSync(slot.image_path)) {
      try { fs.unlinkSync(slot.image_path); } catch (e) {}
    }
    return db.prepare('UPDATE slots SET image_path = NULL WHERE username = ? AND slot_number = ?').run(username, slotNumber);
  },
  setSlotInterval: (username, slotNumber, minutes) => {
    dbRepo.ensureSlotExists(username, slotNumber);
    return db.prepare(`UPDATE slots SET schedule_type = 'interval', interval_minutes = ?, fixed_hours = NULL WHERE username = ? AND slot_number = ?`).run(minutes, username, slotNumber);
  },
  setSlotFixedHours: (username, slotNumber, hoursString) => {
    dbRepo.ensureSlotExists(username, slotNumber);
    return db.prepare(`UPDATE slots SET schedule_type = 'fixed', fixed_hours = ?, interval_minutes = NULL WHERE username = ? AND slot_number = ?`).run(hoursString, username, slotNumber);
  },
  setSlotTargetGroups: (username, slotNumber, groupsJson) => {
    dbRepo.ensureSlotExists(username, slotNumber);
    return db.prepare('UPDATE slots SET target_groups = ? WHERE username = ? AND slot_number = ?').run(groupsJson, username, slotNumber);
  },
  setSlotActive: (username, slotNumber, active, nextRunAt = null) => {
    dbRepo.ensureSlotExists(username, slotNumber);
    return db.prepare(`UPDATE slots SET active = ?, next_run_at = ? WHERE username = ? AND slot_number = ?`).run(active ? 1 : 0, nextRunAt, username, slotNumber);
  },
  updateSlotNextRun: (username, slotNumber, nextRunAt) => db.prepare('UPDATE slots SET next_run_at = ? WHERE username = ? AND slot_number = ?').run(nextRunAt, username, slotNumber),
  incrementSlotSent: (username, slotNumber) => {
    db.prepare('UPDATE slots SET sent_count = sent_count + 1 WHERE username = ? AND slot_number = ?').run(username, slotNumber);
    dbRepo.incrementSent(username);
  },
  incrementSlotFailed: (username, slotNumber) => {
    db.prepare('UPDATE slots SET fail_count = fail_count + 1 WHERE username = ? AND slot_number = ?').run(username, slotNumber);
    dbRepo.incrementFailed(username);
  },
  getDueSlots: () => db.prepare(`
    SELECT s.*, u.status as user_status, u.phone as user_phone
    FROM slots s
    JOIN users u ON s.username = u.username
    WHERE s.active = 1 AND u.status = 'active' AND u.mod_diffusion = 1 AND s.next_run_at IS NOT NULL AND s.next_run_at <= CURRENT_TIMESTAMP
  `).all(),
  saveGroupCache: (username, groupsList) => {
    const insertTransaction = db.transaction(() => {
      db.prepare('DELETE FROM group_cache WHERE username = ?').run(username);
      const insert = db.prepare('INSERT INTO group_cache (username, group_index, jid, name) VALUES (?, ?, ?, ?)');
      groupsList.forEach((grp, idx) => insert.run(username, idx + 1, grp.jid, grp.name));
    });
    insertTransaction();
  },
  getGroupCache: (username) => db.prepare('SELECT group_index, jid, name FROM group_cache WHERE username = ? ORDER BY group_index ASC').all(username),
  setCatalogItem: (username, type, itemNumber, content) => db.prepare(`
    INSERT INTO catalog (username, type, item_number, content) VALUES (?, ?, ?, ?)
    ON CONFLICT(username, type, item_number) DO UPDATE SET content = excluded.content
  `).run(username, type, itemNumber, content),
  getCatalog: (username) => db.prepare('SELECT * FROM catalog WHERE username = ? ORDER BY type ASC, item_number ASC').all(username),
  deleteCatalogItem: (username, type, itemNumber) => db.prepare('DELETE FROM catalog WHERE username = ? AND type = ? AND item_number = ?').run(username, type, itemNumber),
  clearCatalog: (username) => db.prepare('DELETE FROM catalog WHERE username = ?').run(username),
  getGroupSettings: (groupJid) => db.prepare('SELECT * FROM group_settings WHERE group_jid = ?').get(groupJid),
  setGroupSetting: (groupJid, username, key, value) => {
    const existing = db.prepare('SELECT * FROM group_settings WHERE group_jid = ?').get(groupJid);
    if (!existing) {
      db.prepare(`INSERT INTO group_settings (group_jid, username, ${key}) VALUES (?, ?, ?)`).run(groupJid, username, value);
    } else {
      db.prepare(`UPDATE group_settings SET ${key} = ? WHERE group_jid = ?`).run(value, groupJid);
    }
    return dbRepo.getGroupSettings(groupJid);
  },

  // === MÉTODOS DEL COMUNICADOR (NOTICES & REACTIONS) === //
  createNotice: ({ username, group_jid, group_name, message_id, sender_jid, text, deadline_at, reminder_interval_hours = 4 }) => {
    return db.prepare(`
      INSERT INTO notices (username, group_jid, group_name, message_id, sender_jid, text, deadline_at, reminder_interval_hours)
      VALUES (?, ?, ?, ?, ?, ?, ?, ?)
    `).run(username, group_jid, group_name, message_id, sender_jid, text, deadline_at, reminder_interval_hours);
  },
  getNoticeByMessageId: (messageId) => {
    return db.prepare('SELECT * FROM notices WHERE message_id = ?').get(messageId);
  },
  recordNoticeReaction: (noticeId, participantJid, emoji) => {
    return db.prepare(`
      INSERT INTO notice_reactions (notice_id, participant_jid, emoji)
      VALUES (?, ?, ?)
      ON CONFLICT(notice_id, participant_jid) DO UPDATE SET emoji = excluded.emoji, reacted_at = CURRENT_TIMESTAMP
    `).run(noticeId, participantJid, emoji);
  },
  getNoticeReactions: (noticeId) => {
    return db.prepare('SELECT * FROM notice_reactions WHERE notice_id = ?').all(noticeId);
  },
  getDueNotices: () => {
    return db.prepare(`
      SELECT * FROM notices 
      WHERE status = 'active' 
        AND reminder_count < max_reminders 
        AND deadline_at <= CURRENT_TIMESTAMP
    `).all();
  },
  updateNoticeNextRun: (noticeId, nextRun, newCount, newStatus = 'active') => {
    return db.prepare(`
      UPDATE notices 
      SET deadline_at = ?, reminder_count = ?, status = ? 
      WHERE id = ?
    `).run(nextRun, newCount, newStatus, noticeId);
  }
};

module.exports = dbRepo;
END_JS

echo "🪼 [2/4] Actualizando Group Commands (.n inteligente, .setmodo y competitivos)..."

# 2. src/commands/groupCommands.js
cat << 'END_JS' > src/commands/groupCommands.js
const sharp = require('sharp');
const { downloadMediaMessage } = require('@whiskeysockets/baileys');
const db = require('../database');

async function isSenderAdmin(sock, groupJid, senderJid) {
  try {
    const meta = await sock.groupMetadata(groupJid);
    const cleanSender = senderJid.split('@')[0].split(':')[0];
    const participant = meta.participants.find(p => p.id.split('@')[0].split(':')[0] === cleanSender);
    return participant?.admin === 'admin' || participant?.admin === 'superadmin';
  } catch (e) { return false; }
}

async function isBotAdmin(sock, groupJid) {
  try {
    const meta = await sock.groupMetadata(groupJid);
    const botClean = sock.user.id.split('@')[0].split(':')[0];
    const botParticipant = meta.participants.find(p => p.id.split('@')[0].split(':')[0] === botClean);
    return botParticipant?.admin === 'admin' || botParticipant?.admin === 'superadmin';
  } catch (e) { return false; }
}

// Parsea tiempos como "2h", "30m", "4h"
function parseTimeToMinutes(str) {
  if (!str) return null;
  const match = str.trim().toLowerCase().match(/^(\d+)(h|m)$/);
  if (!match) return null;
  const val = parseInt(match[1], 10);
  return match[2] === 'h' ? val * 60 : val;
}

async function handleGroupCommand(sock, msg, text, groupJid, senderJid, user, isOwner) {
  const parts = text.trim().split(/\s+/);
  const cmd = parts[0].toLowerCase();
  const subCmd = (parts[1] || '').toLowerCase();

  if (user.mod_group_admin !== 1) {
    await sock.sendMessage(groupJid, {
      text: '⚠️ *MÓDULO NO CONTRATADO*\n\nEste bot no tiene activado el Módulo de Moderación Grupal.'
    }, { quoted: msg });
    return { success: false, handled: true };
  }

  const senderIsAdmin = await isSenderAdmin(sock, groupJid, senderJid) || isOwner;
  const botIsAdmin = await isBotAdmin(sock, groupJid);
  const settings = db.getGroupSettings(groupJid) || {};

  if (settings.admin_only_bot === 1 && !senderIsAdmin) {
    return { success: false, handled: true };
  }

  // ================= 1. MENÚS GRUPALES (.menu / .menuadmins / .menuventas / .menufreefire) ================= //
  if (cmd === '.menu' || cmd === '.menuadmins') {
    const mode = settings.group_mode || 'general';

    if (mode === 'freefire' && cmd === '.menu') {
      return await sendFreeFireMenu(sock, groupJid, msg);
    }
    if (mode === 'ventas' && cmd === '.menu') {
      return await sendVentasMenu(sock, groupJid, msg);
    }

    const menuGeneral = `» 👋🏻 𝖻𝗂𝖾𝗇𝗏𝖾𝗇𝗂𝖽𝗈 𝖺𝗅 menu principal 𝖽𝖾 🫧🧽Admins 𝐤𝐞𝐥𝐩𝐢𝐱 𝐬𝐭𝐨𝐫𝐞🧽🫧

╭┈┈⊰ 🪼 𝗣𝗥𝗜𝗡𝗖𝗜𝗣𝗔𝗟 🪼
┊ 🪼 *.menu*
┊ 🐙 *.menuadmins*
┊ 🦀 *.menuventas*
┊ 🫧 *.menufreefire*
┊ 🧽 *.horario*
┊ 🌟 *.s* (Crear Sticker respondiendo a foto)
╰┈┈┈┈┈┈┈┈┈⊰

╭┈┈⊰ 📢 𝗖𝗢𝗠𝗨𝗡𝗜𝗖𝗔𝗗𝗢𝗦 📢
┊ 📌 *.n <aviso>* (Aviso rápido hidetag)
┊ ⏰ *.n 2h 4h <aviso>* (Comunicador con seguimiento)
┊ 👥 *.todos* (Mención general)
╰┈┈┈┈┈┈┈┈┈⊰

╭┈┈⊰ ⚙️ 𝗠𝗢𝗗𝗘𝗥𝗔𝗖𝗜𝗢́𝗡 ⚙️
┊ 🛡️ *.on / .off antilink*
┊ 👋🏻 *.on / .off welcome*
┊ 🔒 *.on / .off modoadmin*
┊ 🚫 *.kick* · 👑 *.promote* · 🗑️ *.del*
┊ 🚪 *.grupo abrir* / *.grupo cerrar*
┊ ⏰ *.sethorario <texto>*
┊ 💬 *.setwelcome <texto>*
┊ 🏷️ *.setmodo <general | ventas | freefire>*
╰┈┈┈┈┈┈┈┈┈⊰`;

    await sock.sendMessage(groupJid, { text: menuGeneral }, { quoted: msg });
    return { success: true, handled: true };
  }

  if (cmd === '.menufreefire') {
    return await sendFreeFireMenu(sock, groupJid, msg);
  }

  if (cmd === '.menuventas') {
    return await sendVentasMenu(sock, groupJid, msg);
  }

  // Selector de modo de grupo: .setmodo <general | ventas | freefire>
  if (cmd === '.setmodo') {
    if (!senderIsAdmin) {
      await sock.sendMessage(groupJid, { text: '❌ Solo los administradores pueden cambiar el modo del grupo.' }, { quoted: msg });
      return { success: false, handled: true };
    }
    const targetMode = subCmd;
    if (!['general', 'ventas', 'freefire'].includes(targetMode)) {
      await sock.sendMessage(groupJid, {
        text: '❌ Modo no reconocido. Usa:\n• *.setmodo general*\n• *.setmodo ventas*\n• *.setmodo freefire*'
      }, { quoted: msg });
      return { success: false, handled: true };
    }
    db.setGroupSetting(groupJid, user.username, 'group_mode', targetMode);
    await sock.sendMessage(groupJid, {
      text: `✅ *Modo del grupo cambiado a [${targetMode.toUpperCase()}]*\nAhora al escribir *.menu* se mostrará la plantilla especializada.`
    }, { quoted: msg });
    return { success: true, handled: true };
  }

  // ================= 2. COMUNICADOR INTELIGENTE (.n) ================= //
  if (cmd === '.n') {
    if (!senderIsAdmin) {
      await sock.sendMessage(groupJid, { text: '❌ Solo los administradores pueden enviar comunicados.' }, { quoted: msg });
      return { success: false, handled: true };
    }

    // Comprobar si tiene argumentos de tiempo: .n 2h 4h <mensaje> o .n 2h <mensaje>
    const time1 = parseTimeToMinutes(parts[1]);
    const time2 = parseTimeToMinutes(parts[2]);

    let isTrackingNotice = false;
    let initialMins = 0;
    let intervalHours = 4;
    let noticeText = '';

    if (time1 && time2) {
      isTrackingNotice = true;
      initialMins = time1;
      intervalHours = Math.max(1, Math.round(time2 / 60));
      noticeText = parts.slice(3).join(' ').trim();
    } else if (time1) {
      isTrackingNotice = true;
      initialMins = time1;
      intervalHours = 4;
      noticeText = parts.slice(2).join(' ').trim();
    } else {
      noticeText = parts.slice(1).join(' ').trim();
    }

    if (!noticeText) {
      await sock.sendMessage(groupJid, {
        text: `❌ Debes escribir el mensaje del aviso.\n\nEjemplos:\n• Aviso rápido: *.n Atención a todos hoy.*\n• Con seguimiento: *.n 2h 4h Por favor confirmen de enterados.*`
      }, { quoted: msg });
      return { success: false, handled: true };
    }

    try {
      const meta = await sock.groupMetadata(groupJid);
      const allParticipants = meta.participants.map(p => p.id);

      if (isTrackingNotice) {
        const formattedNotice = `╭┈┈⊰ 📢 *COMUNICADO OBLIGATORIO* 📢
┊
┊ ${noticeText}
┊
╰┈┈┈┈┈┈┈┈┈⊰
👉 *Por favor REACCIONA con cualquier emoji a este mensaje para confirmar que estás enterado(a).*
⏳ _Tiempo límite para confirmar: ${parts[1]}_`;

        const sentMsg = await sock.sendMessage(groupJid, {
          text: formattedNotice,
          mentions: allParticipants
        });

        // Calcular primera fecha límite
        const deadlineDate = new Date(Date.now() + (initialMins * 60 * 1000));
        const deadlineISO = deadlineDate.toISOString().replace('T', ' ').substring(0, 19);

        // Guardar comunicado en la base de datos
        db.createNotice({
          username: user.username,
          group_jid: groupJid,
          group_name: meta.subject || 'Grupo',
          message_id: sentMsg.key.id,
          sender_jid: senderJid,
          text: noticeText,
          deadline_at: deadlineISO,
          reminder_interval_hours: intervalHours
        });

        console.log(`📌 [Comunicador] Guardado seguimiento de aviso #${sentMsg.key.id} en ${groupJid}`);
      } else {
        // Aviso rápido tradicional sin seguimiento
        const quickNotice = `╭┈┈⊰ 📢 *AVISO DE ADMINISTRACIÓN* 📢
┊
┊ ${noticeText}
┊
╰┈┈┈┈┈┈┈┈┈⊰`;
        await sock.sendMessage(groupJid, { text: quickNotice, mentions: allParticipants });
      }

      return { success: true, handled: true };
    } catch (e) {
      await sock.sendMessage(groupJid, { text: `❌ Error al notificar: ${e.message}` }, { quoted: msg });
      return { success: false, handled: true };
    }
  }

  // ================= 3. TAGALL (.todos) ================= //
  if (cmd === '.todos') {
    if (!senderIsAdmin) {
      await sock.sendMessage(groupJid, { text: '❌ Solo los administradores pueden usar .todos' }, { quoted: msg });
      return { success: false, handled: true };
    }
    try {
      const meta = await sock.groupMetadata(groupJid);
      const allParticipants = meta.participants.map(p => p.id);
      let tagList = `╭┈┈⊰ 📢 *CONVOCATORIA GENERAL (${allParticipants.length})* 📢\n`;
      meta.participants.forEach(p => { tagList += `┊ 👤 @${p.id.split('@')[0]}\n`; });
      tagList += `╰┈┈┈┈┈┈┈┈┈⊰`;
      await sock.sendMessage(groupJid, { text: tagList, mentions: allParticipants });
      return { success: true, handled: true };
    } catch (e) {
      await sock.sendMessage(groupJid, { text: `❌ Error: ${e.message}` }, { quoted: msg });
      return { success: false, handled: true };
    }
  }

  // ================= 4. STICKERS (.s) ================= //
  if (cmd === '.s' || cmd === '.sticker') {
    let targetMsg = msg.message?.imageMessage ? msg : null;
    const quotedImage = msg.message?.extendedTextMessage?.contextInfo?.quotedMessage?.imageMessage;
    if (quotedImage) targetMsg = { message: { imageMessage: quotedImage } };

    if (!targetMsg) {
      await sock.sendMessage(groupJid, { text: '❌ Envía una foto con *.s* o responde a una foto con *.s*' }, { quoted: msg });
      return { success: false, handled: true };
    }

    try {
      const buffer = await downloadMediaMessage(targetMsg, 'buffer', {}, { reuploadRequest: sock.updateMediaMessage });
      const webpBuffer = await sharp(buffer)
        .resize(512, 512, { fit: 'contain', background: { r: 0, g: 0, b: 0, alpha: 0 } })
        .webp({ quality: 80 })
        .toBuffer();

      await sock.sendMessage(groupJid, { sticker: webpBuffer }, { quoted: msg });
      return { success: true, handled: true };
    } catch (e) {
      await sock.sendMessage(groupJid, { text: `❌ Error sticker: ${e.message}` }, { quoted: msg });
      return { success: false, handled: true };
    }
  }

  // ================= 5. HORARIO (.horario / .sethorario) ================= //
  if (cmd === '.horario') {
    if (!settings.schedule_text) {
      await sock.sendMessage(groupJid, {
        text: 'ℹ️ No hay ningún horario configurado en este grupo.\n\n_Para configurar uno escribe: .sethorario <tu horario o reglas>_'
      }, { quoted: msg });
      return { success: true, handled: true };
    }
    await sock.sendMessage(groupJid, {
      text: `┏━━━━━━━━━━━━━━━━━━━━━┓\n┃  ⏰ *HORARIO DEL GRUPO* ⏰\n┗━━━━━━━━━━━━━━━━━━━━━┛\n\n${settings.schedule_text}`
    }, { quoted: msg });
    return { success: true, handled: true };
  }

  if (cmd === '.sethorario') {
    if (!senderIsAdmin) {
      await sock.sendMessage(groupJid, { text: '❌ Solo administradores pueden configurar el horario.' }, { quoted: msg });
      return { success: false, handled: true };
    }
    const scheduleContent = parts.slice(1).join(' ').trim();
    if (!scheduleContent) {
      await sock.sendMessage(groupJid, { text: '❌ Escribe el horario. Ejemplo: *.sethorario Abierto de 9 AM a 10 PM*' }, { quoted: msg });
      return { success: false, handled: true };
    }
    db.setGroupSetting(groupJid, user.username, 'schedule_text', scheduleContent);
    await sock.sendMessage(groupJid, { text: '✅ *Horario del grupo guardado con éxito.*' }, { quoted: msg });
    return { success: true, handled: true };
  }

  // ================= 6. ACTIVAR / DESACTIVAR (.on / .off) ================= //
  if (cmd === '.on' || cmd === '.off') {
    if (!senderIsAdmin) {
      await sock.sendMessage(groupJid, { text: '❌ Solo los administradores pueden cambiar los ajustes.' }, { quoted: msg });
      return { success: false, handled: true };
    }
    const enable = (cmd === '.on') ? 1 : 0;
    const estadoStr = enable ? 'ACTIVADO 🟢' : 'DESACTIVADO 🔴';

    if (subCmd === 'antilink') {
      if (enable && !botIsAdmin) {
        await sock.sendMessage(groupJid, { text: '⚠️ Haz Administrador al Bot primero para que pueda expulsar infractores de links.' }, { quoted: msg });
        return { success: false, handled: true };
      }
      db.setGroupSetting(groupJid, user.username, 'antilink', enable);
      await sock.sendMessage(groupJid, { text: `🛡️ *Anti-Link ${estadoStr}* (Expulsión automática activa)` }, { quoted: msg });
      return { success: true, handled: true };
    }

    if (subCmd === 'welcome') {
      db.setGroupSetting(groupJid, user.username, 'welcome', enable);
      await sock.sendMessage(groupJid, { text: `👋🏻 *Bienvenida automática ${estadoStr}*` }, { quoted: msg });
      return { success: true, handled: true };
    }

    if (subCmd === 'modoadmin') {
      db.setGroupSetting(groupJid, user.username, 'admin_only_bot', enable);
      await sock.sendMessage(groupJid, { text: `🔒 *Modo Solo Admins ${estadoStr}*` }, { quoted: msg });
      return { success: true, handled: true };
    }

    await sock.sendMessage(groupJid, {
      text: '❌ Ajuste no reconocido. Usa:\n• *.on antilink* / *.off antilink*\n• *.on welcome* / *.off welcome*\n• *.on modoadmin* / *.off modoadmin*'
    }, { quoted: msg });
    return { success: false, handled: true };
  }

  // ================= 7. BIENVENIDA (.setwelcome) ================= //
  if (cmd === '.setwelcome') {
    if (!senderIsAdmin) {
      await sock.sendMessage(groupJid, { text: '❌ Solo administradores pueden configurar la bienvenida.' }, { quoted: msg });
      return { success: false, handled: true };
    }
    const welcomeMsg = parts.slice(1).join(' ').trim();
    if (!welcomeMsg) {
      await sock.sendMessage(groupJid, { text: '❌ Ejemplo: *.setwelcome ¡Hola @user, bienvenido al grupo!*' }, { quoted: msg });
      return { success: false, handled: true };
    }
    db.setGroupSetting(groupJid, user.username, 'welcome_text', welcomeMsg);
    await sock.sendMessage(groupJid, { text: '✅ *Bienvenida guardada.* (Actívala con *.on welcome*)' }, { quoted: msg });
    return { success: true, handled: true };
  }

  // ================= 8. MODERACIÓN BÁSICA (.kick, .promote, .del, .grupo) ================= //
  if (cmd === '.kick') {
    if (!senderIsAdmin || !botIsAdmin) {
      await sock.sendMessage(groupJid, { text: '❌ Requiere permisos de administrador (tuyos y del bot).' }, { quoted: msg });
      return { success: false, handled: true };
    }
    const contextInfo = msg.message?.extendedTextMessage?.contextInfo;
    const target = contextInfo?.participant || (contextInfo?.mentionedJid?.length > 0 ? contextInfo.mentionedJid[0] : null);
    if (!target) {
      await sock.sendMessage(groupJid, { text: '❌ Responde al mensaje del usuario o etiquétalo: *.kick @usuario*' }, { quoted: msg });
      return { success: false, handled: true };
    }
    await sock.groupParticipantsUpdate(groupJid, [target], 'remove');
    await sock.sendMessage(groupJid, { text: `🚫 @${target.split('@')[0]} fue expulsado.`, mentions: [target] });
    return { success: true, handled: true };
  }

  if (cmd === '.promote') {
    if (!senderIsAdmin || !botIsAdmin) {
      await sock.sendMessage(groupJid, { text: '❌ Requiere permisos de administrador.' }, { quoted: msg });
      return { success: false, handled: true };
    }
    const contextInfo = msg.message?.extendedTextMessage?.contextInfo;
    const target = contextInfo?.participant || (contextInfo?.mentionedJid?.length > 0 ? contextInfo.mentionedJid[0] : null);
    if (!target) {
      await sock.sendMessage(groupJid, { text: '❌ Responde al mensaje del usuario con *.promote*' }, { quoted: msg });
      return { success: false, handled: true };
    }
    await sock.groupParticipantsUpdate(groupJid, [target], 'promote');
    await sock.sendMessage(groupJid, { text: `👑 @${target.split('@')[0]} ahora es Administrador.`, mentions: [target] });
    return { success: true, handled: true };
  }

  if (cmd === '.del') {
    if (!senderIsAdmin || !botIsAdmin) {
      await sock.sendMessage(groupJid, { text: '❌ Requiere permisos de administrador.' }, { quoted: msg });
      return { success: false, handled: true };
    }
    const contextInfo = msg.message?.extendedTextMessage?.contextInfo;
    if (!contextInfo?.stanzaId) {
      await sock.sendMessage(groupJid, { text: '❌ Responde al mensaje que deseas borrar con *.del*' }, { quoted: msg });
      return { success: false, handled: true };
    }
    await sock.sendMessage(groupJid, {
      delete: { remoteJid: groupJid, fromMe: false, id: contextInfo.stanzaId, participant: contextInfo.participant }
    });
    return { success: true, handled: true };
  }

  if (cmd === '.grupo') {
    if (!senderIsAdmin || !botIsAdmin) {
      await sock.sendMessage(groupJid, { text: '❌ Requiere permisos de administrador.' }, { quoted: msg });
      return { success: false, handled: true };
    }
    if (subCmd === 'cerrar') {
      await sock.groupSettingUpdate(groupJid, 'announcement');
      await sock.sendMessage(groupJid, { text: '🔒 *GRUPO CERRADO* (Solo administradores escriben).' });
      return { success: true, handled: true };
    }
    if (subCmd === 'abrir') {
      await sock.groupSettingUpdate(groupJid, 'not_announcement');
      await sock.sendMessage(groupJid, { text: '🔓 *GRUPO ABIERTO* (Todos pueden escribir).' });
      return { success: true, handled: true };
    }
    await sock.sendMessage(groupJid, { text: '❌ Usa: *.grupo abrir* o *.grupo cerrar*' }, { quoted: msg });
    return { success: false, handled: true };
  }

  // ================= 9. DINÁMICAS COMPETITIVAS (FREE FIRE) ================= //
  const ffCommands = ['.4vs4', '.6vs6', '.8vs8', '.12vs12', '.16vs16', '.20vs20', '.24vs24', '.donarsala', '.reglaslideres'];
  if (ffCommands.includes(cmd)) {
    const salaName = cmd.replace('.', '').toUpperCase();
    if (cmd === '.donarsala') {
      await sock.sendMessage(groupJid, {
        text: `🎟️ *DONACIÓN DE SALA*\n\n¡Gracias por donar la sala para la escuadra! Por favor pasa ID y contraseña al administrador.`
      }, { quoted: msg });
      return { success: true, handled: true };
    }
    if (cmd === '.reglaslideres') {
      await sock.sendMessage(groupJid, {
        text: `📜 *REGLAS DE LÍDERES COMPETITIVO*\n\n1. Respetar los horarios de sala pactados.\n2. Sin toxicidad ni insultos.\n3. Grabación de pantalla obligatoria si se solicita.`
      }, { quoted: msg });
      return { success: true, handled: true };
    }

    const tablaVersus = `┏━━━━━━━━━━━━━━━━━━━━━┓
┃  🎮 *SALA ${salaName}* 🎮
┗━━━━━━━━━━━━━━━━━━━━━┛

👑 *ESCUADRA A:*
1. 
2. 
3. 
4. 

⚔️ *ESCUADRA B:*
1. 
2. 
3. 
4. 

⏰ Hora pactada: Reacciona para apartar cupo.`;
    await sock.sendMessage(groupJid, { text: tablaVersus }, { quoted: msg });
    return { success: true, handled: true };
  }

  return { success: false, handled: false };
}

async function sendFreeFireMenu(sock, groupJid, msg) {
  const txt = `┏━━━━━━━━━━━━━━━━━━━━━┓
┃  🎮 *MENÚ FREE FIRE* 🎮
┗━━━━━━━━━━━━━━━━━━━━━┛
Comandos competitivos de salas:

╭┈┈⊰ 🪼 𝗦𝗔𝗟𝗔𝗦 🪼
┊ 🌟 *.4vs4*
┊ 🪼 *.6vs6*
┊ 🐙 *.8vs8*
┊ 🦀 *.12vs12*
┊ 🫧 *.16vs16*
┊ 🧽 *.20vs20*
┊ 🌟 *.24vs24*
┊ 🎟️ *.donarsala*
┊ 📜 *.reglaslideres*
╰┈┈┈┈┈┈┈┈┈⊰`;
  await sock.sendMessage(groupJid, { text: txt }, { quoted: msg });
  return { success: true, handled: true };
}

async function sendVentasMenu(sock, groupJid, msg) {
  const txt = `┏━━━━━━━━━━━━━━━━━━━━━┓
┃  🛍️ *MENÚ DE VENTAS* 🛍️
┗━━━━━━━━━━━━━━━━━━━━━┛
Comandos comerciales del grupo:

╭┈┈⊰ 🪼 𝗖𝗔𝗧𝗔́𝗟𝗢𝗚𝗢 🪼
┊ 📦 *.stock* (Ver disponibilidad)
┊ 📜 *.horario* (Horario de entregas)
┊ 💳 *.bancas* (Métodos de pago)
┊ 🛡️ *.reglas* (Garantías de compra)
╰┈┈┈┈┈┈┈┈┈⊰`;
  await sock.sendMessage(groupJid, { text: txt }, { quoted: msg });
  return { success: true, handled: true };
}

module.exports = {
  handleGroupCommand,
  isSenderAdmin,
  isBotAdmin
};
END_JS

echo "🔍 [3/4] Conectando rastreo de Reacciones en botManager.js..."

# 3. src/botManager.js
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
const { handleGroupCommand, isSenderAdmin, isBotAdmin } = require('./commands/groupCommands');
const aiService = require('./services/aiService');

const lastAIReplyMap = new Map();

function normalizePhone(p) {
  let clean = (p || '').replace(/[^0-9]/g, '');
  if (clean.startsWith('521') && clean.length === 13) {
    clean = '52' + clean.slice(3);
  }
  return clean;
}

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
      mod_diffusion: user.mod_diffusion,
      mod_ai_sales: user.mod_ai_sales,
      mod_group_admin: user.mod_group_admin,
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

    const sessionDir = process.env.RAILWAY_ENVIRONMENT
      ? path.join(__dirname, '..', 'data', 'sessions', username)
      : path.join(__dirname, '..', 'sessions', username);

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
          console.log(`[Baileys] Sesión cerrada (LoggedOut): ${username}`);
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

    // ================= RASTREADOR DE REACCIONES DEL COMUNICADOR ================= //
    sock.ev.on('messages.reaction', async (reactions) => {
      try {
        if (!reactions || reactions.length === 0) return;
        for (const r of reactions) {
          const messageId = r.key?.id;
          if (!messageId) continue;
          const emoji = r.reaction?.text;
          if (!emoji) continue;

          const notice = db.getNoticeByMessageId(messageId);
          if (!notice || notice.status !== 'active') continue;

          const participantJid = r.key?.participant || r.participant || r.key?.remoteJid;
          if (!participantJid) continue;

          db.recordNoticeReaction(notice.id, participantJid, emoji);
          console.log(`👍 [Comunicador] Reacción registrada de ${participantJid.split('@')[0]} con ${emoji}`);

          // Comprobar si ya reaccionaron todos los miembros
          try {
            const meta = await sock.groupMetadata(notice.group_jid);
            const reactionsList = db.getNoticeReactions(notice.id);
            const reactedSet = new Set(reactionsList.map(item => item.participant_jid.split('@')[0].split(':')[0]));

            const botClean = sock.user.id.split('@')[0].split(':')[0];
            const senderClean = notice.sender_jid.split('@')[0].split(':')[0];

            const pending = meta.participants.filter(p => {
              const cleanP = p.id.split('@')[0].split(':')[0];
              return cleanP !== botClean && cleanP !== senderClean && !reactedSet.has(cleanP);
            });

            if (pending.length === 0) {
              db.updateNoticeNextRun(notice.id, null, notice.reminder_count, 'completed');
              await sock.sendMessage(notice.group_jid, {
                text: `🎉 *¡TODOS ENTERADOS!*\n\nTodos los integrantes del grupo han confirmado de enterados con su reacción al comunicado.`
              });
            }
          } catch (err) {}
        }
      } catch (e) {
        console.error('[Reactions Listener Error]', e.message);
      }
    });

    // Evento de Bienvenida en Grupos
    sock.ev.on('group-participants.update', async ({ id, participants, action }) => {
      try {
        if (action !== 'add') return;
        const groupSettings = db.getGroupSettings(id);
        if (!groupSettings || groupSettings.welcome !== 1) return;

        const defaultWelcome = '¡Hola @user! Bienvenido(a) al grupo. Por favor revisa las reglas y los horarios.';
        const welcomeTemplate = groupSettings.welcome_text || defaultWelcome;

        for (const userJid of participants) {
          const mentionText = `@${userJid.split('@')[0]}`;
          const finalMsg = welcomeTemplate.replace(/@user/gi, mentionText);
          await sock.sendMessage(id, { text: finalMsg, mentions: [userJid] });
        }
      } catch (err) {
        console.error('[Welcome Error]', err.message);
      }
    });

    // Escucha universal y triaje de mensajes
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
          const messageContent = extractMessageText(msg).trim();
          if (!messageContent) continue;

          // ================= MUNDO 1: GRUPOS ================= //
          if (isGroup) {
            const groupSettings = db.getGroupSettings(remoteJid) || {};

            // 1.1 Anti-Link
            if (groupSettings.antilink === 1 && !isFromMe) {
              const hasLink = /chat\.whatsapp\.com\/[a-zA-Z0-9]+/i.test(messageContent);
              if (hasLink) {
                const isAdmin = await isSenderAdmin(sock, remoteJid, senderJid);
                if (!isAdmin) {
                  const botAdmin = await isBotAdmin(sock, remoteJid);
                  if (botAdmin) {
                    try {
                      await sock.sendMessage(remoteJid, { delete: msg.key });
                      await sock.groupParticipantsUpdate(remoteJid, [senderJid], 'remove');
                      await sock.sendMessage(remoteJid, {
                        text: `🛡️ @${senderPhone} fue expulsado automáticamente por enviar enlaces no autorizados.`,
                        mentions: [senderJid]
                      });
                    } catch (e) {}
                  }
                  continue;
                }
              }
            }

            // 1.2 Comandos de Grupo
            if (messageContent.startsWith('.')) {
              console.log(`👥 [Comando Grupo] ${remoteJid} | De: ${senderPhone} | Texto: "${messageContent}"`);
              await handleGroupCommand(sock, msg, messageContent, remoteJid, senderJid, user, isOwner);
            }
            continue;
          }

          // ================= MUNDO 2: PRIVADO DUEÑO ================= //
          if (messageContent.startsWith('.')) {
            console.log(`📩 [Comando Privado] ${username} | De: ${senderPhone || 'Tú (Web/PC)'} | Texto: "${messageContent}"`);

            if (!isOwner) {
              console.log(`⚠️ Ignorado: ${senderPhone} no es el dueño.`);
              continue;
            }

            const result = await handleCommand(sock, msg, messageContent, sessionData, this);

            if (!result || !result.success) {
              try {
                await sock.sendMessage(remoteJid, { react: { text: '❌', key: msg.key } });
              } catch (e) {}

              const errorReason = result?.reason || `El comando "${messageContent.split(' ')[0]}" no existe en el sistema.`;
              const errorSolution = result?.suggestion || `• Escribe *.menu* para abrir el panel de control.\n• Escribe *.guia* para ver el instructivo paso a paso.\n• Para configurar un anuncio usa: *.setslot 1 <texto o foto>*\n• Para activarlo usa: *.iniciar 1*`;

              const helpResponse = `❌ *COMANDO NO VÁLIDO*\n\n⚠️ *Razón:* ${errorReason}\n\n💡 *Cómo solucionarlo:*\n${errorSolution}`;
              await sock.sendMessage(remoteJid, { text: helpResponse }, { quoted: msg });
            } else {
              try {
                await sock.sendMessage(remoteJid, { react: { text: '✅', key: msg.key } });
              } catch (e) {}
            }
            continue;
          }

          // ================= MUNDO 3: CLIENTES EXTERNOS EN PRIVADO (IA) ================= //
          if (!isOwner && !isFromMe) {
            const aiEnabled = db.isAIActive(username);
            if (!aiEnabled) continue;

            const lastTime = lastAIReplyMap.get(remoteJid) || 0;
            if (Date.now() - lastTime < 3000) continue;
            lastAIReplyMap.set(remoteJid, Date.now());

            console.log(`🤖 [Cliente Privado] Mensaje de +${senderPhone}: "${messageContent}"`);

            try {
              await sock.sendPresenceUpdate('composing', remoteJid);
              const aiReply = await aiService.generateSalesResponse(username, messageContent);
              if (aiReply) {
                await sock.sendMessage(remoteJid, { text: aiReply });
                console.log(`🤖 [IA Gemini] Respondido con éxito a +${senderPhone}`);
              }
            } catch (err) {
              console.error('[AI Reply Error]', err.message);
            }
          }
        }
      } catch (err) {
        console.error(`[Messages Upsert Error] ${username}:`, err.message);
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
    const sessionDir = process.env.RAILWAY_ENVIRONMENT
      ? path.join(__dirname, '..', 'data', 'sessions', username)
      : path.join(__dirname, '..', 'sessions', username);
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
        const sessionDir = process.env.RAILWAY_ENVIRONMENT
          ? path.join(__dirname, '..', 'data', 'sessions', user.username)
          : path.join(__dirname, '..', 'sessions', user.username);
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

echo "⏰ [4/4] Conectando recordatorios del Comunicador al Scheduler (src/scheduler.js)..."

# 4. src/scheduler.js
cat << 'END_JS' > src/scheduler.js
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

  // 1. Ejecutar difusiones de slots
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
            roundFailed++;
            db.incrementSlotFailed(slot.username, slot.slot_number);
          }

          this.botManager.emitUserMetrics(slot.username);

          if (i < groups.length - 1) {
            const pauseTime = getRandomGroupDelay();
            await sleep(pauseTime);
          }
        }

        const durationMs = Date.now() - startTime;
        const formattedDuration = formatDuration(durationMs);

        let nextRun = null;
        if (slot.schedule_type === 'fixed') {
          nextRun = getNextFixedHourRun(slot.fixed_hours || '09:00');
        } else {
          nextRun = getNextIntervalRun(slot.interval_minutes || 240);
        }

        db.updateSlotNextRun(slot.username, slot.slot_number, nextRun);
        this.botManager.emitUserMetrics(slot.username);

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
        } catch (e) {}
      }
    } catch (err) {
      console.error('[Scheduler Error]', err);
    } finally {
      this.isProcessing = false;
    }
  }

  // 2. Ejecutar recordatorios del Comunicador (.n con seguimiento)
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

          // Filtrar faltantes (excluyendo bot y admin emisor)
          const pending = meta.participants.filter(p => {
            const cleanP = p.id.split('@')[0].split(':')[0];
            return cleanP !== botClean && cleanP !== senderClean && !reactedSet.has(cleanP);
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
          console.log(`📢 [Comunicador] Enviando recordatorio privado #${newCount} a ${pending.length} personas faltantes...`);

          // Enviar mensajes privados 1 a 1 con pausas anti-ban de 20 a 35 segundos
          for (let i = 0; i < pending.length; i++) {
            const target = pending[i];
            const targetJid = target.id.split(':')[0] + '@s.whatsapp.net';

            const reminderMsg = `⚠️ *COMUNICADO OBLIGATORIO PENDIENTE*

🤖 _Hola, soy el asistente virtual del grupo *${notice.group_name || 'tu grupo'}*. Por favor NO me respondas con texto a este mensaje._

📌 *Aviso pendiente:*
"${notice.text}"

👉 Tienes que entrar al grupo y **REACCIONAR con cualquier emoji al mensaje** para confirmar que estás enterado(a) obligatoriamente.

⏳ _Recordatorio #${newCount} de ${notice.max_reminders}._`;

            try {
              await session.sock.sendMessage(targetJid, { text: reminderMsg });
              console.log(`📩 [Comunicador DM] Recordatorio enviado a +${targetJid.split('@')[0]}`);
            } catch (dmErr) {}

            // Pausa de 20 a 35s entre DMs para no ser detectado como spam
            if (i < pending.length - 1) {
              const pauseMs = Math.floor(Math.random() * (35000 - 20000 + 1)) + 20000;
              console.log(`🛡️ [Anti-Ban] Pausa de ${(pauseMs / 1000).toFixed(1)}s antes del siguiente recordatorio...`);
              await sleep(pauseMs);
            }
          }

          // Si ya llegó al límite de 3 recordatorios, finalizar
          if (newCount >= notice.max_reminders) {
            db.updateNoticeNextRun(notice.id, null, newCount, 'expired');
            await session.sock.sendMessage(notice.group_jid, {
              text: `⚠️ *Plazo de seguimiento finalizado*\n\nSe enviaron ${notice.max_reminders} recordatorios al privado. Hubo ${pending.length} integrantes que no confirmaron de enterados.`
            });
          } else {
            // Programar el próximo recordatorio
            const intervalHours = notice.reminder_interval_hours || 4;
            const nextDeadline = new Date(Date.now() + (intervalHours * 3600 * 1000)).toISOString().replace('T', ' ').substring(0, 19);
            db.updateNoticeNextRun(notice.id, nextDeadline, newCount, 'active');
          }

        } catch (err) {
          console.error(`[Notice Processing Error] Notice #${notice.id}:`, err.message);
        }
      }
    } catch (err) {
      console.error('[Notice Fatal]', err);
    } finally {
      this.isProcessingNotices = false;
    }
  }
}

module.exports = new BroadcastScheduler();
END_JS

echo "🔍 Verificando sintaxis de todos los archivos..."
node -c src/database.js
node -c src/commands/groupCommands.js
node -c src/botManager.js
node -c src/scheduler.js

echo "✅ [COMUNICADOR & MENÚS MODULARES] ¡Instalación verificada con éxito!"