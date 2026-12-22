const Database = require('better-sqlite3');
const path = require('path');
const fs = require('fs');

const dataDir = path.join(__dirname, '..', 'data');
if (!fs.existsSync(dataDir)) fs.mkdirSync(dataDir, { recursive: true });

const uploadsDir = path.join(__dirname, '..', 'uploads');
if (!fs.existsSync(uploadsDir)) fs.mkdirSync(uploadsDir, { recursive: true });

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
    bot_enabled INTEGER DEFAULT 0,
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

try { db.exec('ALTER TABLE group_settings ADD COLUMN bot_enabled INTEGER DEFAULT 0'); } catch (e) {}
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

  // === MÉTODOS DEL COMUNICADOR === //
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
    cancelActiveNotices: (groupJid) => {
    return db.prepare("UPDATE notices SET status = 'expired' WHERE group_jid = ? AND status = 'active'").run(groupJid);
  },
  cancelNoticeByMessageId: (msgId) => {
    return db.prepare("UPDATE notices SET status = 'expired' WHERE message_id = ?").run(msgId);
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
