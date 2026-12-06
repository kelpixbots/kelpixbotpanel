#!/usr/bin/env bash
set -e

echo "📦 [1/5] Actualizando Base de Datos con soporte de Paquetes y Grupos..."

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
    antilink INTEGER DEFAULT 0,
    welcome INTEGER DEFAULT 0,
    welcome_text TEXT,
    bye_text TEXT,
    admin_only_bot INTEGER DEFAULT 0,
    schedule_text TEXT,
    created_at DATETIME DEFAULT CURRENT_TIMESTAMP,
    FOREIGN KEY(username) REFERENCES users(username) ON DELETE CASCADE
  );
`);

// Migración suave si faltan columnas en users
try { db.exec('ALTER TABLE users ADD COLUMN mod_diffusion INTEGER DEFAULT 1'); } catch (e) {}
try { db.exec('ALTER TABLE users ADD COLUMN mod_ai_sales INTEGER DEFAULT 1'); } catch (e) {}
try { db.exec('ALTER TABLE users ADD COLUMN mod_group_admin INTEGER DEFAULT 1'); } catch (e) {}

const dbRepo = {
  getUser: (username) => {
    return db.prepare('SELECT * FROM users WHERE username = ?').get(username);
  },
  getUserByPhone: (phone) => {
    return db.prepare('SELECT * FROM users WHERE phone = ?').get(phone);
  },
  getAllUsers: () => {
    return db.prepare(`
      SELECT u.*, 
             COALESCE(m.total_sent, 0) as total_sent, 
             COALESCE(m.total_failed, 0) as total_failed,
             m.last_connected_at,
             m.last_error
      FROM users u
      LEFT JOIN metrics m ON u.username = m.username
      ORDER BY u.created_at DESC
    `).all();
  },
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
  updateUserStatus: (username, status) => {
    return db.prepare('UPDATE users SET status = ? WHERE username = ?').run(status, username);
  },
  updateUserModules: (username, { mod_diffusion, mod_ai_sales, mod_group_admin }) => {
    return db.prepare(`
      UPDATE users 
      SET mod_diffusion = ?, mod_ai_sales = ?, mod_group_admin = ? 
      WHERE username = ?
    `).run(mod_diffusion ? 1 : 0, mod_ai_sales ? 1 : 0, mod_group_admin ? 1 : 0, username);
  },
  setAIActive: (username, active) => {
    return db.prepare('UPDATE users SET ai_active = ? WHERE username = ?').run(active ? 1 : 0, username);
  },
  isAIActive: (username) => {
    const u = dbRepo.getUser(username);
    return u ? (u.ai_active === 1 && u.mod_ai_sales === 1) : false;
  },
  deleteUser: (username) => {
    return db.prepare('DELETE FROM users WHERE username = ?').run(username);
  },
  getMetrics: (username) => {
    return db.prepare('SELECT * FROM metrics WHERE username = ?').get(username);
  },
  updateLastConnected: (username) => {
    return db.prepare("UPDATE metrics SET last_connected_at = CURRENT_TIMESTAMP, last_error = NULL WHERE username = ?").run(username);
  },
  updateLastError: (username, errorMsg) => {
    return db.prepare('UPDATE metrics SET last_error = ? WHERE username = ?').run(errorMsg, username);
  },
  incrementSent: (username) => {
    return db.prepare('UPDATE metrics SET total_sent = total_sent + 1 WHERE username = ?').run(username);
  },
  incrementFailed: (username) => {
    return db.prepare('UPDATE metrics SET total_failed = total_failed + 1 WHERE username = ?').run(username);
  },
  getUserSlots: (username) => {
    return db.prepare('SELECT * FROM slots WHERE username = ? ORDER BY slot_number ASC').all(username);
  },
  getActiveSlotsCount: (username) => {
    const res = db.prepare('SELECT COUNT(*) as count FROM slots WHERE username = ? AND active = 1').get(username);
    return res ? res.count : 0;
  },
  getSlot: (username, slotNumber) => {
    return db.prepare('SELECT * FROM slots WHERE username = ? AND slot_number = ?').get(username, slotNumber);
  },
  ensureSlotExists: (username, slotNumber) => {
    const existing = dbRepo.getSlot(username, slotNumber);
    if (!existing) {
      db.prepare(`
        INSERT INTO slots (username, slot_number, schedule_type, interval_minutes, active) 
        VALUES (?, ?, 'interval', 240, 0)
      `).run(username, slotNumber);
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
  clearSlotText: (username, slotNumber) => {
    return db.prepare('UPDATE slots SET text = NULL WHERE username = ? AND slot_number = ?').run(username, slotNumber);
  },
  clearSlotImage: (username, slotNumber) => {
    const slot = dbRepo.getSlot(username, slotNumber);
    if (slot && slot.image_path && fs.existsSync(slot.image_path)) {
      try { fs.unlinkSync(slot.image_path); } catch (e) {}
    }
    return db.prepare('UPDATE slots SET image_path = NULL WHERE username = ? AND slot_number = ?').run(username, slotNumber);
  },
  setSlotInterval: (username, slotNumber, minutes) => {
    dbRepo.ensureSlotExists(username, slotNumber);
    return db.prepare(`
      UPDATE slots 
      SET schedule_type = 'interval', interval_minutes = ?, fixed_hours = NULL 
      WHERE username = ? AND slot_number = ?
    `).run(minutes, username, slotNumber);
  },
  setSlotFixedHours: (username, slotNumber, hoursString) => {
    dbRepo.ensureSlotExists(username, slotNumber);
    return db.prepare(`
      UPDATE slots 
      SET schedule_type = 'fixed', fixed_hours = ?, interval_minutes = NULL 
      WHERE username = ? AND slot_number = ?
    `).run(hoursString, username, slotNumber);
  },
  setSlotTargetGroups: (username, slotNumber, groupsJson) => {
    dbRepo.ensureSlotExists(username, slotNumber);
    return db.prepare('UPDATE slots SET target_groups = ? WHERE username = ? AND slot_number = ?').run(groupsJson, username, slotNumber);
  },
  setSlotActive: (username, slotNumber, active, nextRunAt = null) => {
    dbRepo.ensureSlotExists(username, slotNumber);
    return db.prepare(`
      UPDATE slots 
      SET active = ?, next_run_at = ? 
      WHERE username = ? AND slot_number = ?
    `).run(active ? 1 : 0, nextRunAt, username, slotNumber);
  },
  updateSlotNextRun: (username, slotNumber, nextRunAt) => {
    return db.prepare('UPDATE slots SET next_run_at = ? WHERE username = ? AND slot_number = ?').run(nextRunAt, username, slotNumber);
  },
  incrementSlotSent: (username, slotNumber) => {
    db.prepare('UPDATE slots SET sent_count = sent_count + 1 WHERE username = ? AND slot_number = ?').run(username, slotNumber);
    dbRepo.incrementSent(username);
  },
  incrementSlotFailed: (username, slotNumber) => {
    db.prepare('UPDATE slots SET fail_count = fail_count + 1 WHERE username = ? AND slot_number = ?').run(username, slotNumber);
    dbRepo.incrementFailed(username);
  },
  getDueSlots: () => {
    return db.prepare(`
      SELECT s.*, u.status as user_status, u.phone as user_phone
      FROM slots s
      JOIN users u ON s.username = u.username
      WHERE s.active = 1 
        AND u.status = 'active'
        AND u.mod_diffusion = 1
        AND s.next_run_at IS NOT NULL 
        AND s.next_run_at <= CURRENT_TIMESTAMP
    `).all();
  },
  saveGroupCache: (username, groupsList) => {
    const insertTransaction = db.transaction(() => {
      db.prepare('DELETE FROM group_cache WHERE username = ?').run(username);
      const insert = db.prepare('INSERT INTO group_cache (username, group_index, jid, name) VALUES (?, ?, ?, ?)');
      groupsList.forEach((grp, idx) => {
        insert.run(username, idx + 1, grp.jid, grp.name);
      });
    });
    insertTransaction();
  },
  getGroupCache: (username) => {
    return db.prepare('SELECT group_index, jid, name FROM group_cache WHERE username = ? ORDER BY group_index ASC').all(username);
  },

  // Catálogo
  setCatalogItem: (username, type, itemNumber, content) => {
    return db.prepare(`
      INSERT INTO catalog (username, type, item_number, content)
      VALUES (?, ?, ?, ?)
      ON CONFLICT(username, type, item_number) DO UPDATE SET content = excluded.content
    `).run(username, type, itemNumber, content);
  },
  getCatalog: (username) => {
    return db.prepare('SELECT * FROM catalog WHERE username = ? ORDER BY type ASC, item_number ASC').all(username);
  },
  deleteCatalogItem: (username, type, itemNumber) => {
    return db.prepare('DELETE FROM catalog WHERE username = ? AND type = ? AND item_number = ?').run(username, type, itemNumber);
  },
  clearCatalog: (username) => {
    return db.prepare('DELETE FROM catalog WHERE username = ?').run(username);
  },

  // Configuración de Grupos
  getGroupSettings: (groupJid) => {
    return db.prepare('SELECT * FROM group_settings WHERE group_jid = ?').get(groupJid);
  },
  setGroupSetting: (groupJid, username, key, value) => {
    const existing = db.prepare('SELECT * FROM group_settings WHERE group_jid = ?').get(groupJid);
    if (!existing) {
      db.prepare(`
        INSERT INTO group_settings (group_jid, username, ${key})
        VALUES (?, ?, ?)
      `).run(groupJid, username, value);
    } else {
      db.prepare(`UPDATE group_settings SET ${key} = ? WHERE group_jid = ?`).run(value, groupJid);
    }
    return dbRepo.getGroupSettings(groupJid);
  }
};

module.exports = dbRepo;
END_JS

echo "🪼 [2/5] Creando Motor de Moderación de Grupos (src/commands/groupCommands.js)..."

# 2. src/commands/groupCommands.js
cat << 'END_JS' > src/commands/groupCommands.js
const sharp = require('sharp');
const { downloadMediaMessage } = require('@whiskeysockets/baileys');
const db = require('../database');

// Comprueba si un usuario es administrador del grupo
async function isSenderAdmin(sock, groupJid, senderJid) {
  try {
    const meta = await sock.groupMetadata(groupJid);
    const cleanSender = senderJid.split('@')[0].split(':')[0];
    const participant = meta.participants.find(p => p.id.split('@')[0].split(':')[0] === cleanSender);
    return participant?.admin === 'admin' || participant?.admin === 'superadmin';
  } catch (e) {
    return false;
  }
}

// Comprueba si el bot es administrador del grupo
async function isBotAdmin(sock, groupJid) {
  try {
    const meta = await sock.groupMetadata(groupJid);
    const botClean = sock.user.id.split('@')[0].split(':')[0];
    const botParticipant = meta.participants.find(p => p.id.split('@')[0].split(':')[0] === botClean);
    return botParticipant?.admin === 'admin' || botParticipant?.admin === 'superadmin';
  } catch (e) {
    return false;
  }
}

async function handleGroupCommand(sock, msg, text, groupJid, senderJid, user, isOwner) {
  const parts = text.trim().split(/\s+/);
  const cmd = parts[0].toLowerCase();
  const subCmd = (parts[1] || '').toLowerCase();

  // Comprobar si el plan del usuario incluye moderación de grupos
  if (user.mod_group_admin !== 1) {
    await sock.sendMessage(groupJid, {
      text: '⚠️ *MÓDULO NO CONTRATADO*\n\nEste bot no tiene activado el Módulo de Moderación Grupal. Contacta al administrador para habilitar este paquete.'
    }, { quoted: msg });
    return { success: false, handled: true };
  }

  const senderIsAdmin = await isSenderAdmin(sock, groupJid, senderJid) || isOwner;
  const botIsAdmin = await isBotAdmin(sock, groupJid);
  const settings = db.getGroupSettings(groupJid) || {};

  // Modo Admin Solo: si está activo, los no-admins no pueden usar comandos
  if (settings.admin_only_bot === 1 && !senderIsAdmin) {
    return { success: false, handled: true };
  }

  // ================= 1. MENÚ PRINCIPAL DEL GRUPO ================= //
  if (cmd === '.menu' || cmd === '.menuadmins') {
    const menuGrupal = `» 👋🏻 𝖻𝗂𝖾𝗇𝗏𝖾𝗇𝗂𝖽𝗈 𝖺𝗅 menu principal 𝖽𝖾 🫧🧽Admins 𝐤𝐞𝐥𝐩𝐢𝐱 𝐬𝐭𝐨𝐫𝐞🧽🫧 𝖺𝗊𝗎𝗂́ 𝖾𝗇𝖼𝗈𝗇𝗍𝗋𝖺𝗋𝖺𝗌 𝗅𝗈𝗌 𝖼𝗈𝗆𝖺𝗇𝖽𝗈𝗌 𝗉𝖺𝗋𝖺 𝗆𝖺𝗇𝗍𝖾𝗇𝖾𝗋 𝗎𝗇 𝗍𝗈𝗍𝖺𝗅 𝗈𝗋𝖽𝖾𝗇 𝖾𝗇 𝗍𝗎𝗌 Grupos!

╭┈┈⊰ 🪼 𝗣𝗥𝗜𝗡𝗖𝗜𝗣𝗔𝗟 🪼
┊ 🪼 *.menu*
┊ 🐙 *.horario*
┊ 🦀 *.n <aviso>* (Notificación hidetag)
┊ 🫧 *.todos* (Mención general)
┊ 🧽 *.s* (Crear Sticker respondiendo a foto)
╰┈┈┈┈┈┈┈┈┈⊰

╭┈┈⊰ ⚙️ 𝗠𝗢𝗗𝗘𝗥𝗔𝗖𝗜𝗢́𝗡 ⚙️
┊ 🛡️ *.on / .off antilink*
┊ 👋🏻 *.on / .off welcome*
┊ 🔒 *.on / .off modoadmin*
┊ 🚫 *.kick* (Responde al mensaje o etiqueta)
┊ 👑 *.promote* (Dar admin a un miembro)
┊ 🗑️ *.del* (Eliminar mensaje respondiendo)
┊ 🚪 *.grupo abrir* / *.grupo cerrar*
┊ ⏰ *.sethorario <texto>*
┊ 💬 *.setwelcome <texto>*
╰┈┈┈┈┈┈┈┈┈⊰`;

    await sock.sendMessage(groupJid, { text: menuGrupal }, { quoted: msg });
    return { success: true, handled: true };
  }

  // ================= 2. STICKERS (.s) ================= //
  if (cmd === '.s' || cmd === '.sticker') {
    let targetMsg = msg.message?.imageMessage ? msg : null;
    const quotedImage = msg.message?.extendedTextMessage?.contextInfo?.quotedMessage?.imageMessage;
    if (quotedImage) {
      targetMsg = { message: { imageMessage: quotedImage } };
    }

    if (!targetMsg) {
      await sock.sendMessage(groupJid, {
        text: '❌ Para crear un sticker, envía una imagen con el texto *.s* o responde a una imagen con *.s*'
      }, { quoted: msg });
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
      await sock.sendMessage(groupJid, { text: `❌ Error al convertir sticker: ${e.message}` }, { quoted: msg });
      return { success: false, handled: true };
    }
  }

  // ================= 3. HORARIO (.horario / .sethorario) ================= //
  if (cmd === '.horario') {
    if (!settings.schedule_text) {
      await sock.sendMessage(groupJid, {
        text: 'ℹ️ No hay ningún horario configurado en este grupo.\n\n_Para configurar uno escribe: .sethorario <tu horario o reglas>_'
      }, { quoted: msg });
      return { success: true, handled: true };
    }
    const horarioTxt = `┏━━━━━━━━━━━━━━━━━━━━━┓
┃  ⏰ *HORARIO DEL GRUPO* ⏰
┗━━━━━━━━━━━━━━━━━━━━━┛

${settings.schedule_text}`;
    await sock.sendMessage(groupJid, { text: horarioTxt }, { quoted: msg });
    return { success: true, handled: true };
  }

  if (cmd === '.sethorario') {
    if (!senderIsAdmin) {
      await sock.sendMessage(groupJid, { text: '❌ Solo los administradores pueden configurar el horario.' }, { quoted: msg });
      return { success: false, handled: true };
    }
    const scheduleContent = parts.slice(1).join(' ').trim();
    if (!scheduleContent) {
      await sock.sendMessage(groupJid, { text: '❌ Debes escribir el horario.\nEjemplo: *.sethorario Abierto de 9:00 AM a 10:00 PM todos los días*' }, { quoted: msg });
      return { success: false, handled: true };
    }
    db.setGroupSetting(groupJid, user.username, 'schedule_text', scheduleContent);
    await sock.sendMessage(groupJid, { text: '✅ *Horario del grupo guardado con éxito.*' }, { quoted: msg });
    return { success: true, handled: true };
  }

  // ================= 4. COMANDO .n (NOTIFICACIÓN HIDETAG) ================= //
  if (cmd === '.n') {
    if (!senderIsAdmin) {
      await sock.sendMessage(groupJid, { text: '❌ Solo los administradores pueden enviar notificaciones con mención general.' }, { quoted: msg });
      return { success: false, handled: true };
    }
    const noticeText = parts.slice(1).join(' ').trim();
    if (!noticeText) {
      await sock.sendMessage(groupJid, { text: '❌ Escribe el aviso a notificar.\nEjemplo: *.n Atención: Hoy cerramos a las 9 PM*' }, { quoted: msg });
      return { success: false, handled: true };
    }

    try {
      const meta = await sock.groupMetadata(groupJid);
      const allParticipants = meta.participants.map(p => p.id);
      const formattedNotice = `╭┈┈⊰ 📢 *AVISO DE ADMINISTRACIÓN* 📢
┊
┊ ${noticeText}
┊
╰┈┈┈┈┈┈┈┈┈⊰`;
      await sock.sendMessage(groupJid, {
        text: formattedNotice,
        mentions: allParticipants
      });
      return { success: true, handled: true };
    } catch (e) {
      await sock.sendMessage(groupJid, { text: `❌ Error al notificar: ${e.message}` }, { quoted: msg });
      return { success: false, handled: true };
    }
  }

  // ================= 5. COMANDO .todos (TAGALL) ================= //
  if (cmd === '.todos') {
    if (!senderIsAdmin) {
      await sock.sendMessage(groupJid, { text: '❌ Solo los administradores pueden usar .todos' }, { quoted: msg });
      return { success: false, handled: true };
    }
    try {
      const meta = await sock.groupMetadata(groupJid);
      const allParticipants = meta.participants.map(p => p.id);
      let tagList = `╭┈┈⊰ 📢 *CONVOCATORIA GENERAL (${allParticipants.length})* 📢\n`;
      meta.participants.forEach(p => {
        tagList += `┊ 👤 @${p.id.split('@')[0]}\n`;
      });
      tagList += `╰┈┈┈┈┈┈┈┈┈⊰`;
      await sock.sendMessage(groupJid, { text: tagList, mentions: allParticipants });
      return { success: true, handled: true };
    } catch (e) {
      await sock.sendMessage(groupJid, { text: `❌ Error: ${e.message}` }, { quoted: msg });
      return { success: false, handled: true };
    }
  }

  // ================= 6. ACTIVAR / DESACTIVAR MODOS (.on / .off) ================= //
  if (cmd === '.on' || cmd === '.off') {
    if (!senderIsAdmin) {
      await sock.sendMessage(groupJid, { text: '❌ Solo los administradores pueden cambiar los ajustes del grupo.' }, { quoted: msg });
      return { success: false, handled: true };
    }
    const enable = (cmd === '.on') ? 1 : 0;
    const estadoStr = enable ? 'ACTIVADO 🟢' : 'DESACTIVADO 🔴';

    if (subCmd === 'antilink') {
      if (enable && !botIsAdmin) {
        await sock.sendMessage(groupJid, { text: '⚠️ Para activar Anti-Link, primero debes hacer Administrador al Bot en este grupo para que pueda borrar mensajes y expulsar.' }, { quoted: msg });
        return { success: false, handled: true };
      }
      db.setGroupSetting(groupJid, user.username, 'antilink', enable);
      await sock.sendMessage(groupJid, { text: `🛡️ *Anti-Link ${estadoStr}*\n_Cualquier enlace de otro grupo causará expulsión automática._` }, { quoted: msg });
      return { success: true, handled: true };
    }

    if (subCmd === 'welcome') {
      db.setGroupSetting(groupJid, user.username, 'welcome', enable);
      await sock.sendMessage(groupJid, { text: `👋🏻 *Bienvenida automática ${estadoStr}*` }, { quoted: msg });
      return { success: true, handled: true };
    }

    if (subCmd === 'modoadmin') {
      db.setGroupSetting(groupJid, user.username, 'admin_only_bot', enable);
      await sock.sendMessage(groupJid, { text: `🔒 *Modo Solo Admins ${estadoStr}*\n_El bot solo responderá comandos enviados por administradores._` }, { quoted: msg });
      return { success: true, handled: true };
    }

    await sock.sendMessage(groupJid, {
      text: '❌ Ajuste no reconocido.\nUsa:\n• *.on antilink* / *.off antilink*\n• *.on welcome* / *.off welcome*\n• *.on modoadmin* / *.off modoadmin*'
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
      await sock.sendMessage(groupJid, { text: '❌ Escribe el texto de bienvenida.\nEjemplo: *.setwelcome ¡Hola @user, bienvenido al grupo! Lee las reglas.*' }, { quoted: msg });
      return { success: false, handled: true };
    }
    db.setGroupSetting(groupJid, user.username, 'welcome_text', welcomeMsg);
    await sock.sendMessage(groupJid, { text: '✅ *Mensaje de bienvenida guardado.* (Recuerda activar con *.on welcome*)' }, { quoted: msg });
    return { success: true, handled: true };
  }

  // ================= 8. EXPULSAR (.kick) ================= //
  if (cmd === '.kick') {
    if (!senderIsAdmin) {
      await sock.sendMessage(groupJid, { text: '❌ Solo los administradores pueden expulsar miembros.' }, { quoted: msg });
      return { success: false, handled: true };
    }
    if (!botIsAdmin) {
      await sock.sendMessage(groupJid, { text: '⚠️ El bot necesita ser Administrador del grupo para poder expulsar miembros.' }, { quoted: msg });
      return { success: false, handled: true };
    }

    const contextInfo = msg.message?.extendedTextMessage?.contextInfo;
    let target = contextInfo?.participant;
    if (!target && contextInfo?.mentionedJid?.length > 0) {
      target = contextInfo.mentionedJid[0];
    }

    if (!target) {
      await sock.sendMessage(groupJid, { text: '❌ Responde al mensaje del usuario que deseas expulsar con *.kick* o etiquétalo: *.kick @usuario*' }, { quoted: msg });
      return { success: false, handled: true };
    }

    try {
      await sock.groupParticipantsUpdate(groupJid, [target], 'remove');
      await sock.sendMessage(groupJid, { text: `🚫 @${target.split('@')[0]} fue expulsado del grupo.`, mentions: [target] });
      return { success: true, handled: true };
    } catch (e) {
      await sock.sendMessage(groupJid, { text: `❌ No se pudo expulsar: ${e.message}` }, { quoted: msg });
      return { success: false, handled: true };
    }
  }

  // ================= 9. DAR ADMIN (.promote) ================= //
  if (cmd === '.promote') {
    if (!senderIsAdmin) {
      await sock.sendMessage(groupJid, { text: '❌ Solo administradores pueden promover a otros miembros.' }, { quoted: msg });
      return { success: false, handled: true };
    }
    if (!botIsAdmin) {
      await sock.sendMessage(groupJid, { text: '⚠️ El bot necesita ser Administrador para promover miembros.' }, { quoted: msg });
      return { success: false, handled: true };
    }

    const contextInfo = msg.message?.extendedTextMessage?.contextInfo;
    let target = contextInfo?.participant;
    if (!target && contextInfo?.mentionedJid?.length > 0) {
      target = contextInfo.mentionedJid[0];
    }

    if (!target) {
      await sock.sendMessage(groupJid, { text: '❌ Responde al mensaje del usuario con *.promote* o etiquétalo: *.promote @usuario*' }, { quoted: msg });
      return { success: false, handled: true };
    }

    try {
      await sock.groupParticipantsUpdate(groupJid, [target], 'promote');
      await sock.sendMessage(groupJid, { text: `👑 @${target.split('@')[0]} ahora es Administrador del grupo.`, mentions: [target] });
      return { success: true, handled: true };
    } catch (e) {
      await sock.sendMessage(groupJid, { text: `❌ Error: ${e.message}` }, { quoted: msg });
      return { success: false, handled: true };
    }
  }

  // ================= 10. ELIMINAR MENSAJE (.del) ================= //
  if (cmd === '.del') {
    if (!senderIsAdmin) {
      await sock.sendMessage(groupJid, { text: '❌ Solo administradores pueden borrar mensajes con .del' }, { quoted: msg });
      return { success: false, handled: true };
    }
    if (!botIsAdmin) {
      await sock.sendMessage(groupJid, { text: '⚠️ El bot necesita ser Administrador para poder borrar mensajes ajenos.' }, { quoted: msg });
      return { success: false, handled: true };
    }

    const contextInfo = msg.message?.extendedTextMessage?.contextInfo;
    if (!contextInfo || !contextInfo.stanzaId) {
      await sock.sendMessage(groupJid, { text: '❌ Responde al mensaje que deseas borrar con *.del*' }, { quoted: msg });
      return { success: false, handled: true };
    }

    try {
      const deleteKey = {
        remoteJid: groupJid,
        fromMe: false,
        id: contextInfo.stanzaId,
        participant: contextInfo.participant
      };
      await sock.sendMessage(groupJid, { delete: deleteKey });
      return { success: true, handled: true };
    } catch (e) {
      await sock.sendMessage(groupJid, { text: `❌ No se pudo borrar el mensaje: ${e.message}` }, { quoted: msg });
      return { success: false, handled: true };
    }
  }

  // ================= 11. ABRIR / CERRAR GRUPO (.grupo abrir / cerrar) ================= //
  if (cmd === '.grupo') {
    if (!senderIsAdmin) {
      await sock.sendMessage(groupJid, { text: '❌ Solo administradores pueden abrir o cerrar el grupo.' }, { quoted: msg });
      return { success: false, handled: true };
    }
    if (!botIsAdmin) {
      await sock.sendMessage(groupJid, { text: '⚠️ El bot necesita ser Administrador para cambiar los ajustes del grupo.' }, { quoted: msg });
      return { success: false, handled: true };
    }

    if (subCmd === 'cerrar') {
      await sock.groupSettingUpdate(groupJid, 'announcement');
      await sock.sendMessage(groupJid, { text: '🔒 *GRUPO CERRADO*\n_Solo los administradores pueden enviar mensajes ahora._' });
      return { success: true, handled: true };
    }

    if (subCmd === 'abrir') {
      await sock.groupSettingUpdate(groupJid, 'not_announcement');
      await sock.sendMessage(groupJid, { text: '🔓 *GRUPO ABIERTO*\n_Todos los integrantes pueden enviar mensajes._' });
      return { success: true, handled: true };
    }

    await sock.sendMessage(groupJid, { text: '❌ Usa: *.grupo abrir* o *.grupo cerrar*' }, { quoted: msg });
    return { success: false, handled: true };
  }

  return { success: false, handled: false };
}

module.exports = {
  handleGroupCommand,
  isSenderAdmin,
  isBotAdmin
};
END_JS

echo "🛡️ [3/5] Integrando enrutador y filtro Anti-Link en botManager.js..."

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

          // ================= MUNDO 1: GRUPOS (@g.us) ================= //
          if (isGroup) {
            const groupSettings = db.getGroupSettings(remoteJid) || {};

            // 1.1 Filtro Anti-Link de WhatsApp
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
                        text: `🛡️ @${senderPhone} fue expulsado automáticamente por enviar enlaces de WhatsApp prohibidos.`,
                        mentions: [senderJid]
                      });
                    } catch (e) {}
                  }
                  continue;
                }
              }
            }

            // 1.2 Comandos dentro del grupo
            if (messageContent.startsWith('.')) {
              console.log(`👥 [Comando Grupo] ${remoteJid} | De: ${senderPhone} | Texto: "${messageContent}"`);
              await handleGroupCommand(sock, msg, messageContent, remoteJid, senderJid, user, isOwner);
            }
            continue;
          }

          // ================= MUNDO 2: CHATS PRIVADOS ================= //

          // 2.1 Dueño del Bot ejecutando Comandos
          if (messageContent.startsWith('.')) {
            console.log(`📩 [Comando Privado] ${username} | De: ${senderPhone || 'Tú (Web/PC)'} | Texto: "${messageContent}"`);

            if (!isOwner) {
              console.log(`⚠️ Comando ignorado: ${senderPhone} no es el dueño.`);
              continue;
            }

            const result = await handleCommand(sock, msg, messageContent, sessionData, this);

            if (!result || !result.success) {
              try {
                await sock.sendMessage(remoteJid, { react: { text: '❌', key: msg.key } });
              } catch (e) {}

              const errorReason = result?.reason || `El comando "${messageContent.split(' ')[0]}" no existe en el sistema.`;
              const errorSolution = result?.suggestion || `• Escribe *.menu* para abrir el panel principal.\n• Escribe *.guia* para ver el paso a paso.\n• Para configurar un anuncio usa: *.setslot 1 <texto o foto>*\n• Para activarlo usa: *.iniciar 1*\n• Para probarlo usa: *.probarslot 1*`;

              const helpResponse = `❌ *COMANDO NO VÁLIDO*\n\n⚠️ *Razón:* ${errorReason}\n\n💡 *Cómo solucionarlo:*\n${errorSolution}`;
              await sock.sendMessage(remoteJid, { text: helpResponse }, { quoted: msg });
            } else {
              try {
                await sock.sendMessage(remoteJid, { react: { text: '✅', key: msg.key } });
              } catch (e) {}
            }
            continue;
          }

          // 2.2 Clientes externos en Privado: Vendedor con IA (Gemini 2.5 Flash)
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

echo "🌐 [4/5] Actualizando API de Admin con switches de paquetes (src/server.js)..."

# 4. src/server.js
cat << 'END_JS' > src/server.js
require('dotenv').config();
const express = require('express');
const http = require('http');
const { Server } = require('socket.io');
const path = require('path');
const db = require('./database');
const botManager = require('./botManager');
const scheduler = require('./scheduler');

const app = express();
const server = http.createServer(app);
const io = new Server(server, { cors: { origin: '*' } });

botManager.setIO(io);

const PORT = process.env.PORT || 3000;
const ADMIN_PASSWORD = process.env.ADMIN_PASSWORD || 'admin123';

app.use(express.json());
app.use(express.urlencoded({ extended: true }));
app.use(express.static(path.join(__dirname, '..', 'public')));
app.use('/uploads', express.static(path.join(__dirname, '..', 'uploads')));

const adminAuth = (req, res, next) => {
  const authHeader = req.headers['authorization'];
  const token = authHeader && authHeader.startsWith('Bearer ') ? authHeader.slice(7) : null;
  const pass = req.headers['x-admin-password'] || token || req.query.admin_pass;
  
  if (pass === ADMIN_PASSWORD) return next();
  return res.status(401).json({ error: 'Acceso denegado: Contraseña incorrecta' });
};

app.post('/api/admin/login', (req, res) => {
  const { password } = req.body;
  if (password === ADMIN_PASSWORD) {
    return res.json({ success: true, token: password });
  }
  return res.status(401).json({ error: 'Contraseña incorrecta' });
});

app.get('/api/admin/users', adminAuth, (req, res) => {
  const users = db.getAllUsers().map(user => {
    const liveSession = botManager.getSessionStatus(user.username);
    return {
      ...user,
      live_status: liveSession.status,
      uptime: liveSession.uptime
    };
  });
  res.json({ users });
});

app.post('/api/admin/users', adminAuth, (req, res) => {
  const { username, phone, max_slots } = req.body;
  if (!username || !phone) {
    return res.status(400).json({ error: 'Usuario y teléfono obligatorios' });
  }

  const cleanPhone = phone.replace(/[^0-9]/g, '');
  if (cleanPhone.length < 10 || cleanPhone.length > 15) {
    return res.status(400).json({ error: 'Teléfono con lada (10 a 15 dígitos)' });
  }

  try {
    const existing = db.getUser(username.toLowerCase().trim());
    if (existing) {
      return res.status(400).json({ error: 'Usuario ya registrado' });
    }
    const newUser = db.createUser(username, cleanPhone, max_slots ? parseInt(max_slots, 10) : 100);
    return res.json({ success: true, user: newUser });
  } catch (err) {
    return res.status(500).json({ error: err.message });
  }
});

app.patch('/api/admin/users/:username/status', adminAuth, async (req, res) => {
  const { username } = req.params;
  const { status } = req.body;

  if (!['active', 'suspended'].includes(status)) {
    return res.status(400).json({ error: 'Estatus inválido' });
  }

  db.updateUserStatus(username, status);
  if (status === 'suspended') {
    await botManager.logoutSession(username);
  }
  res.json({ success: true, username, status });
});

// Endpoint para activar/desactivar paquetes por usuario
app.patch('/api/admin/users/:username/modules', adminAuth, (req, res) => {
  const { username } = req.params;
  const { mod_diffusion, mod_ai_sales, mod_group_admin } = req.body;

  db.updateUserModules(username, { mod_diffusion, mod_ai_sales, mod_group_admin });
  botManager.emitUserMetrics(username);
  res.json({ success: true, username, modules: { mod_diffusion, mod_ai_sales, mod_group_admin } });
});

app.delete('/api/admin/users/:username', adminAuth, async (req, res) => {
  const { username } = req.params;
  await botManager.logoutSession(username);
  db.deleteUser(username);
  res.json({ success: true, message: `Usuario ${username} eliminado` });
});

app.post('/api/client/login', (req, res) => {
  const { username, phone } = req.body;
  if (!username || !phone) {
    return res.status(400).json({ error: 'Ingrese usuario y teléfono' });
  }

  const cleanUser = username.trim().toLowerCase();
  const cleanPhone = phone.replace(/[^0-9]/g, '');

  const user = db.getUser(cleanUser);
  if (!user) {
    return res.status(404).json({ error: 'Usuario no registrado' });
  }

  if (user.phone !== cleanPhone) {
    return res.status(401).json({ error: 'El número no coincide con el registrado' });
  }

  if (user.status !== 'active') {
    return res.status(403).json({ error: 'Cuenta suspendida' });
  }

  const live = botManager.getSessionStatus(cleanUser);

  res.json({
    success: true,
    user: {
      username: user.username,
      phone: user.phone,
      max_slots: user.max_slots
    },
    sessionStatus: live.status
  });
});

app.post('/api/client/request-pairing', async (req, res) => {
  const { username, phone } = req.body;
  const cleanUser = username.trim().toLowerCase();
  const cleanPhone = phone.replace(/[^0-9]/g, '');

  const user = db.getUser(cleanUser);
  if (!user || user.phone !== cleanPhone || user.status !== 'active') {
    return res.status(403).json({ error: 'Acceso no autorizado' });
  }

  try {
    const result = await botManager.startSession(cleanUser, true);
    return res.json(result);
  } catch (err) {
    return res.status(500).json({ error: err.message });
  }
});

app.post('/api/client/logout', async (req, res) => {
  const { username } = req.body;
  if (!username) return res.status(400).json({ error: 'Falta username' });
  await botManager.logoutSession(username);
  res.json({ success: true });
});

app.get('/api/client/metrics/:username', (req, res) => {
  const { username } = req.params;
  const user = db.getUser(username);
  if (!user) return res.status(404).json({ error: 'Usuario no encontrado' });

  const metrics = db.getMetrics(username) || { total_sent: 0, total_failed: 0 };
  const slots = db.getUserSlots(username);
  const activeSlots = slots.filter(s => s.active === 1).length;
  const liveSession = botManager.getSessionStatus(username);

  res.json({
    username: user.username,
    status: liveSession.status,
    uptime: liveSession.uptime,
    total_sent: metrics.total_sent,
    total_failed: metrics.total_failed,
    active_slots: activeSlots,
    max_slots: user.max_slots
  });
});

io.on('connection', (socket) => {
  socket.on('join_user', (username) => {
    if (username) {
      socket.join(`user_${username.toLowerCase()}`);
      botManager.emitUserMetrics(username.toLowerCase());
    }
  });
});

server.listen(PORT, () => {
  console.log(`===============================================`);
  console.log(`🚀 BOT MAESTRO iniciado en http://localhost:${PORT}`);
  console.log(`🛡️ Panel de Admin: http://localhost:${PORT}/admin.html`);
  console.log(`===============================================`);
  botManager.initAllActiveSessions();
  scheduler.init(botManager);
});
END_JS

echo "🎨 [5/5] Actualizando panel admin.html con interruptores de paquetes..."

# 5. public/admin.html
cat << 'END_JS' > public/admin.html
<!DOCTYPE html>
<html lang="es">
<head>
  <meta charset="UTF-8">
  <meta name="viewport" content="width=device-width, initial-scale=1.0">
  <title>Admin Panel - Bot Maestro SaaS</title>
  <style>
    :root {
      --bg: #0b0f19;
      --card: #131b2e;
      --border: #23304c;
      --primary: #25d366;
      --accent: #3b82f6;
      --danger: #ef4444;
      --text: #f8fafc;
      --text-muted: #94a3b8;
    }
    * { box-sizing: border-box; margin: 0; padding: 0; font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif; }
    body { background: var(--bg); color: var(--text); padding: 24px; min-height: 100vh; }
    .header { max-width: 1200px; margin: 0 auto 24px auto; display: flex; justify-content: space-between; align-items: center; border-bottom: 1px solid var(--border); padding-bottom: 16px; }
    .container { max-width: 1200px; margin: 0 auto; }
    .card { background: var(--card); border: 1px solid var(--border); border-radius: 12px; padding: 20px; margin-bottom: 24px; }
    input { background: #070a12; border: 1px solid var(--border); color: #fff; padding: 10px 14px; border-radius: 6px; outline: none; }
    input:focus { border-color: var(--primary); }
    button { background: var(--primary); color: #000; border: none; padding: 8px 14px; border-radius: 6px; font-weight: 600; cursor: pointer; transition: opacity 0.2s; }
    button:hover { opacity: 0.9; }
    .btn-danger { background: var(--danger); color: #fff; }
    .btn-warn { background: #eab308; color: #000; }
    table { width: 100%; border-collapse: collapse; margin-top: 10px; font-size: 0.85rem; }
    th, td { padding: 12px 10px; text-align: left; border-bottom: 1px solid var(--border); }
    th { color: var(--text-muted); font-size: 0.75rem; text-transform: uppercase; }
    .badge { padding: 4px 8px; border-radius: 12px; font-size: 0.75rem; font-weight: bold; }
    .badge-on { background: rgba(37,211,102,0.2); color: #4ade80; }
    .badge-off { background: rgba(239,68,68,0.2); color: #f87171; }
    .pill { display: inline-block; padding: 4px 8px; border-radius: 6px; font-size: 0.75rem; cursor: pointer; border: 1px solid var(--border); margin: 2px; }
    .pill-active { background: rgba(59, 130, 246, 0.25); border-color: var(--accent); color: #93c5fd; }
    .pill-inactive { background: #1a2234; color: #64748b; opacity: 0.6; }
    .hidden { display: none; }
  </style>
</head>
<body>

  <div id="login-modal" class="card" style="max-width: 400px; margin: 100px auto; text-align: center;">
    <h2 style="margin-bottom: 12px;">Acceso Administrador</h2>
    <input type="password" id="admin-pass" placeholder="Contraseña Maestra" style="width: 100%; margin-bottom: 12px;">
    <button onclick="authAdmin()" style="width: 100%;">Entrar</button>
  </div>

  <div id="admin-view" class="hidden">
    <div class="header">
      <div>
        <h1>Bot Maestro - Gestión SaaS</h1>
        <p style="color: var(--text-muted); font-size: 0.85rem;">Control multi-sesión, paquetes y licencias</p>
      </div>
      <button onclick="logoutAdmin()" class="btn-danger">Cerrar Sesión</button>
    </div>

    <div class="container">
      <div class="card">
        <h3 style="margin-bottom: 14px;">Dar de Alta Nuevo Cliente</h3>
        <form id="create-user-form" onsubmit="createUser(event)" style="display: flex; gap: 12px; flex-wrap: wrap;">
          <input type="text" id="new-user" placeholder="Usuario (ej. clandestino)" required style="flex: 1;">
          <input type="text" id="new-phone" placeholder="Teléfono con lada (ej. 5218184718269)" required style="flex: 1.5;">
          <input type="number" id="new-slots" placeholder="Máx slots" value="100" style="width: 100px;">
          <button type="submit">+ Crear Cliente</button>
        </form>
      </div>

      <div class="card">
        <div style="display: flex; justify-content: space-between; align-items: center; margin-bottom: 10px;">
          <h3>Clientes & Paquetes Activos</h3>
          <button onclick="loadUsers()" style="background: #23304c; color: #fff;">↻ Actualizar</button>
        </div>
        <table>
          <thead>
            <tr>
              <th>Usuario</th>
              <th>Teléfono</th>
              <th>Cuenta</th>
              <th>WhatsApp</th>
              <th>Uptime</th>
              <th>Paquetes Contratados (Clic para cambiar)</th>
              <th>Slots</th>
              <th>Acciones</th>
            </tr>
          </thead>
          <tbody id="users-tbody"></tbody>
        </table>
      </div>
    </div>
  </div>

  <script>
    let token = localStorage.getItem('bm_admin_token') || '';

    if (token) checkAuth();

    async function authAdmin() {
      const pass = document.getElementById('admin-pass').value;
      const res = await fetch('/api/admin/login', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ password: pass })
      });
      if (res.ok) {
        token = pass;
        localStorage.setItem('bm_admin_token', token);
        document.getElementById('login-modal').classList.add('hidden');
        document.getElementById('admin-view').classList.remove('hidden');
        loadUsers();
      } else {
        alert('Contraseña Incorrecta');
      }
    }

    async function checkAuth() {
      const res = await fetch('/api/admin/users', {
        headers: { 'x-admin-password': token }
      });
      if (res.ok) {
        document.getElementById('login-modal').classList.add('hidden');
        document.getElementById('admin-view').classList.remove('hidden');
        loadUsers();
      } else {
        localStorage.removeItem('bm_admin_token');
      }
    }

    function logoutAdmin() {
      localStorage.removeItem('bm_admin_token');
      location.reload();
    }

    async function loadUsers() {
      const res = await fetch('/api/admin/users', {
        headers: { 'x-admin-password': token }
      });
      if (!res.ok) return;
      const data = await res.json();
      const tbody = document.getElementById('users-tbody');
      tbody.innerHTML = '';

      data.users.forEach(u => {
        const tr = document.createElement('tr');
        const isOnline = u.live_status === 'connected';
        const isSuspended = u.status === 'suspended';

        const diffActive = u.mod_diffusion === 1;
        const aiActive = u.mod_ai_sales === 1;
        const groupActive = u.mod_group_admin === 1;

        tr.innerHTML = `
          <td><strong>${u.username}</strong></td>
          <td>+${u.phone}</td>
          <td><span class="badge ${isSuspended ? 'badge-off' : 'badge-on'}">${u.status.toUpperCase()}</span></td>
          <td><span class="badge ${isOnline ? 'badge-on' : 'badge-off'}">${isOnline ? 'EN LÍNEA' : 'DESCONECTADO'}</span></td>
          <td>${u.uptime || '0m'}</td>
          <td>
            <span class="pill ${diffActive ? 'pill-active' : 'pill-inactive'}" onclick="toggleModule('${u.username}', 'mod_diffusion', ${diffActive ? 0 : 1})">
              📢 Difusión ${diffActive ? '✓' : '✗'}
            </span>
            <span class="pill ${aiActive ? 'pill-active' : 'pill-inactive'}" onclick="toggleModule('${u.username}', 'mod_ai_sales', ${aiActive ? 0 : 1})">
              🤖 Ventas IA ${aiActive ? '✓' : '✗'}
            </span>
            <span class="pill ${groupActive ? 'pill-active' : 'pill-inactive'}" onclick="toggleModule('${u.username}', 'mod_group_admin', ${groupActive ? 0 : 1})">
              👥 Grupos ${groupActive ? '✓' : '✗'}
            </span>
          </td>
          <td>${u.max_slots}</td>
          <td>
            <button onclick="toggleStatus('${u.username}', '${isSuspended ? 'active' : 'suspended'}')" class="${isSuspended ? 'btn-warn' : 'btn-danger'}" style="padding: 4px 8px; font-size: 0.75rem;">
              ${isSuspended ? 'Activar' : 'Suspender'}
            </button>
            <button onclick="deleteUser('${u.username}')" class="btn-danger" style="padding: 4px 8px; font-size: 0.75rem;">
              Eliminar
            </button>
          </td>
        `;
        tbody.appendChild(tr);
      });
    }

    async function toggleModule(username, moduleName, newValue) {
      const user = (await (await fetch('/api/admin/users', { headers: { 'x-admin-password': token } })).json()).users.find(u => u.username === username);
      const payload = {
        mod_diffusion: user.mod_diffusion,
        mod_ai_sales: user.mod_ai_sales,
        mod_group_admin: user.mod_group_admin,
        [moduleName]: newValue
      };

      await fetch(`/api/admin/users/${username}/modules`, {
        method: 'PATCH',
        headers: { 'Content-Type': 'application/json', 'x-admin-password': token },
        body: JSON.stringify(payload)
      });
      loadUsers();
    }

    async function createUser(e) {
      e.preventDefault();
      const username = document.getElementById('new-user').value.trim();
      const phone = document.getElementById('new-phone').value.trim();
      const max_slots = document.getElementById('new-slots').value;

      const res = await fetch('/api/admin/users', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json', 'x-admin-password': token },
        body: JSON.stringify({ username, phone, max_slots })
      });
      const data = await res.json();
      if (!res.ok) {
        alert(data.error);
      } else {
        document.getElementById('create-user-form').reset();
        loadUsers();
      }
    }

    async function toggleStatus(username, newStatus) {
      await fetch(`/api/admin/users/${username}/status`, {
        method: 'PATCH',
        headers: { 'Content-Type': 'application/json', 'x-admin-password': token },
        body: JSON.stringify({ status: newStatus })
      });
      loadUsers();
    }

    async function deleteUser(username) {
      if (!confirm(`¿Eliminar a ${username}? Esta acción cerrará su sesión.`)) return;
      await fetch(`/api/admin/users/${username}`, {
        method: 'DELETE',
        headers: { 'x-admin-password': token }
      });
      loadUsers();
    }
  </script>
</body>
</html>
END_JS

echo "🔍 Verificando sintaxis de todos los archivos..."
node -c src/database.js
node -c src/commands/groupCommands.js
node -c src/botManager.js
node -c src/server.js

echo "✅ [MÓDULO DE GRUPOS & PAQUETES SAAS] ¡Instalación verificada con éxito!" 