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
`);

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
      db.prepare('INSERT INTO users (username, phone, max_slots) VALUES (?, ?, ?)').run(cleanUser, cleanPhone, max_slots);
      db.prepare('INSERT INTO metrics (username) VALUES (?)').run(cleanUser);
    });
    insertUser();
    return dbRepo.getUser(cleanUser);
  },
  updateUserStatus: (username, status) => {
    return db.prepare('UPDATE users SET status = ? WHERE username = ?').run(status, username);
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
  }
};

module.exports = dbRepo;
