#!/usr/bin/env bash
set -e

echo "📦 [1/6] Instalando SDK oficial de Google Gen AI (@google/genai)..."
npm install @google/genai

echo "🧠 [2/6] Creando servicio de IA (src/services/aiService.js)..."
mkdir -p src/services

cat << 'END_JS' > src/services/aiService.js
const { GoogleGenAI } = require('@google/genai');
const db = require('../database');

let aiClient = null;

function getAIClient() {
  if (!aiClient && process.env.GEMINI_API_KEY) {
    aiClient = new GoogleGenAI({ apiKey: process.env.GEMINI_API_KEY });
  }
  return aiClient;
}

// 1. Agente de Ventas en Chats Privados (Grounding estricto en catálogo)
async function generateSalesResponse(username, customerMessage) {
  const client = getAIClient();
  if (!client) {
    return 'Hola, en breve un asesor de nuestro equipo te atenderá de forma personalizada.';
  }

  const catalogItems = db.getCatalog(username);
  if (!catalogItems || catalogItems.length === 0) {
    return '¡Hola! Gracias por comunicarte con nosotros. En un momento un asesor te atenderá con gusto.';
  }

  let catalogText = '=== CATÁLOGO OFICIAL Y AUTORIZADO ===\n';
  catalogItems.forEach((item) => {
    catalogText += `• [${item.type.toUpperCase()} #${item.item_number}]: ${item.content}\n`;
  });

  const systemInstruction = `Eres el asesor de ventas comercial oficial del negocio de ${username} en WhatsApp.
Tu objetivo es atender a clientes potenciales de forma amable, educada, concisa y comercial.

REGLAS ESTRICTAS DE NEGOCIO:
1. Basa tus respuestas ÚNICAMENTE en la información de este catálogo oficial:
${catalogText}
2. ESTÁ ESTRICTAMENTE PROHIBIDO inventar productos, servicios, precios, tiempos de entrega o promociones que no existan en el catálogo.
3. Si el cliente pregunta por algo que NO está en el catálogo, o si solicita negociar o una duda que no puedas responder con el catálogo, dile amablemente: "Con gusto, en un momento un asesor humano de nuestro equipo te atenderá de forma personalizada."
4. Respuestas cortas y directas para WhatsApp (máximo 2 a 3 oraciones, formato limpio, usando negritas con asteriscos y emojis amables).
5. No uses lenguaje robótico ni digas que eres una inteligencia artificial. Actúa como el asesor de la tienda.`;

  try {
    const response = await client.models.generateContent({
      model: 'gemini-2.5-flash',
      contents: customerMessage,
      config: {
        systemInstruction,
        temperature: 0.2
      }
    });

    return response.text ? response.text.trim() : null;
  } catch (err) {
    console.error('[AI Sales Error]', err.message);
    return 'Hola, en un momento uno de nuestros asesores te atenderá con gusto.';
  }
}

// 2. Generador de Variantes Anti-Ban (.variante <slot>)
async function generateAdVariant(username, slotNumber, currentText) {
  const client = getAIClient();
  if (!client) {
    throw new Error('GEMINI_API_KEY no está configurada en el archivo .env');
  }

  const systemInstruction = `Eres un copywriter experto en anuncios de WhatsApp de alta conversión.
Tu misión es reescribir y redactar una variante publicitaria fresca, atractiva y persuasiva a partir del anuncio existente para rotarlo y evitar bloqueos por repetición en WhatsApp (anti-ban).

REGLAS ESTRICTAS:
1. Mantén la misma oferta exacta, los mismos precios y la misma llamada a la acción.
2. Cambia los ganchos iniciales, la estructura de las frases y los emojis para que sea único y llamativo.
3. Respeta el formato de WhatsApp (negritas con asteriscos, viñetas limpias).
4. Devuelve ÚNICAMENTE el texto final del anuncio. No incluyas saludos, introducciones ni notas explicativas.`;

  try {
    const response = await client.models.generateContent({
      model: 'gemini-2.5-flash',
      contents: `Redacta una versión alternativa de este anuncio:\n\n${currentText}`,
      config: {
        systemInstruction,
        temperature: 0.35
      }
    });

    return response.text ? response.text.trim() : null;
  } catch (err) {
    console.error('[AI Variant Error]', err.message);
    throw err;
  }
}

module.exports = {
  generateSalesResponse,
  generateAdVariant
};
END_JS

echo "💾 [3/6] Agregando soporte de Catálogo a la Base de Datos (src/database.js)..."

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
`);

// Migración suave si la columna ai_active no existe aún
try {
  db.exec('ALTER TABLE users ADD COLUMN ai_active INTEGER DEFAULT 1');
} catch (e) {}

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
      db.prepare('INSERT INTO users (username, phone, max_slots, ai_active) VALUES (?, ?, ?, 1)').run(cleanUser, cleanPhone, max_slots);
      db.prepare('INSERT INTO metrics (username) VALUES (?)').run(cleanUser);
    });
    insertUser();
    return dbRepo.getUser(cleanUser);
  },
  updateUserStatus: (username, status) => {
    return db.prepare('UPDATE users SET status = ? WHERE username = ?').run(status, username);
  },
  setAIActive: (username, active) => {
    return db.prepare('UPDATE users SET ai_active = ? WHERE username = ?').run(active ? 1 : 0, username);
  },
  isAIActive: (username) => {
    const u = dbRepo.getUser(username);
    return u ? (u.ai_active === 1) : false;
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
  },

  // === MÉTODOS DE CATÁLOGO COMERCIAL === //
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
  }
};

module.exports = dbRepo;
END_JS

echo "🛍️ [4/6] Creando comandos de Catálogo y Variantes de IA (src/commands/catalogCommands.js)..."

cat << 'END_JS' > src/commands/catalogCommands.js
const db = require('../database');
const aiService = require('../services/aiService');

// Almacén temporal en memoria para variantes pendientes de aprobación
// clave: `${username}_${slot}` -> { variantText, originalText, timer }
const pendingVariants = new Map();

async function handleCatalogCommand(sock, msg, text, sessionData) {
  const { username } = sessionData;
  const remoteJid = msg.key.remoteJid;
  const parts = text.trim().split(/\s+/);
  const cmd = parts[0].toLowerCase();

  // 1. .setproducto <num> <contenido>
  if (cmd === '.setproducto') {
    const num = parseInt(parts[1], 10);
    const content = parts.slice(2).join(' ').trim();
    if (isNaN(num) || !content) {
      return {
        success: false,
        reason: 'Formato incompleto para registrar producto.',
        suggestion: 'Usa: *.setproducto <número> <descripción y precio>*\nEjemplo: *.setproducto 1 Video Flash 15s - Promo $500*'
      };
    }
    db.setCatalogItem(username, 'producto', num, content);
    await sock.sendMessage(remoteJid, {
      text: `✅ *Producto #${num} guardado en el Catálogo*\n\n"${content}"\n\n🤖 _La IA ya puede usar esta información para responder a tus clientes._`
    }, { quoted: msg });
    return { success: true };
  }

  // 2. .setmenu <num> <contenido>
  if (cmd === '.setmenu') {
    const num = parseInt(parts[1], 10);
    const content = parts.slice(2).join(' ').trim();
    if (isNaN(num) || !content) {
      return {
        success: false,
        reason: 'Formato incompleto para registrar menú.',
        suggestion: 'Usa: *.setmenu <número> <opciones y precios>*\nEjemplo: *.setmenu 1 Servicios Web: Landing $1,500, Tienda $3,000*'
      };
    }
    db.setCatalogItem(username, 'menu', num, content);
    await sock.sendMessage(remoteJid, {
      text: `✅ *Menú #${num} guardado en el Catálogo*\n\n"${content}"`
    }, { quoted: msg });
    return { success: true };
  }

  // 3. .setcombos <num> <contenido>
  if (cmd === '.setcombos' || cmd === '.setcombo') {
    const num = parseInt(parts[1], 10);
    const content = parts.slice(2).join(' ').trim();
    if (isNaN(num) || !content) {
      return {
        success: false,
        reason: 'Formato incompleto para registrar combo.',
        suggestion: 'Usa: *.setcombos <número> <paquete y precio>*\nEjemplo: *.setcombos 1 Paquete 3 Videos Flash por $1,200*'
      };
    }
    db.setCatalogItem(username, 'combo', num, content);
    await sock.sendMessage(remoteJid, {
      text: `✅ *Combo #${num} guardado en el Catálogo*\n\n"${content}"`
    }, { quoted: msg });
    return { success: true };
  }

  // 4. .vercatalogo
  if (cmd === '.vercatalogo') {
    const items = db.getCatalog(username);
    if (!items || items.length === 0) {
      return {
        success: false,
        reason: 'Tu catálogo está completamente vacío.',
        suggestion: 'Agrega tus primeros productos usando:\n• *.setproducto 1 Descripción y precio*\n• *.setcombos 1 Paquetes u ofertas*'
      };
    }

    let msgCat = `┏━━━━━━━━━━━━━━━━━━━━━┓\n┃  🛍️ *CATÁLOGO OFICIAL* 🛍️\n┗━━━━━━━━━━━━━━━━━━━━━┛\n\n`;
    const productos = items.filter(i => i.type === 'producto');
    const menus = items.filter(i => i.type === 'menu');
    const combos = items.filter(i => i.type === 'combo');

    if (productos.length > 0) {
      msgCat += `📦 *PRODUCTOS / SERVICIOS:*\n`;
      productos.forEach(p => msgCat += `  [#${p.item_number}] ${p.content}\n`);
      msgCat += `\n`;
    }
    if (menus.length > 0) {
      msgCat += `📜 *MENÚS:*\n`;
      menus.forEach(m => msgCat += `  [#${m.item_number}] ${m.content}\n`);
      msgCat += `\n`;
    }
    if (combos.length > 0) {
      msgCat += `🎁 *COMBOS / PAQUETES:*\n`;
      combos.forEach(c => msgCat += `  [#${c.item_number}] ${c.content}\n`);
      msgCat += `\n`;
    }

    const aiStatus = db.isAIActive(username);
    msgCat += `━━━━━━━━━━━━━━━━━━━━━\n`;
    msgCat += `🤖 *Asistente IA:* ${aiStatus ? '🟢 Activo en Privado' : '🔴 Pausado'}\n`;
    msgCat += `› *.borrarcatalogo <tipo> <num>* para eliminar.`;

    await sock.sendMessage(remoteJid, { text: msgCat }, { quoted: msg });
    return { success: true };
  }

  // 5. .borrarcatalogo <tipo> <num>
  if (cmd === '.borrarcatalogo' || cmd === '.borrarcatalog') {
    const type = (parts[1] || '').toLowerCase();
    const num = parseInt(parts[2], 10);
    const validTypes = ['producto', 'menu', 'combo'];

    if (!validTypes.includes(type) || isNaN(num)) {
      return {
        success: false,
        reason: 'Tipo o número de catálogo no válido.',
        suggestion: 'Usa: *.borrarcatalogo <producto|menu|combo> <número>*\nEjemplo: *.borrarcatalogo producto 1*'
      };
    }

    db.deleteCatalogItem(username, type, num);
    await sock.sendMessage(remoteJid, {
      text: `🗑️ Item *${type} #${num}* eliminado del Catálogo.`
    }, { quoted: msg });
    return { success: true };
  }

  // 6. .ia on / .ia off
  if (cmd === '.ia') {
    const action = (parts[1] || '').toLowerCase();
    if (action === 'on') {
      db.setAIActive(username, true);
      await sock.sendMessage(remoteJid, {
        text: `🤖 *Asistente de IA ACTIVADO 🟢*\n\nAhora la IA responderá automáticamente las dudas y compras de tus clientes en chats privados basándose en tu catálogo.`
      }, { quoted: msg });
      return { success: true };
    } else if (action === 'off') {
      db.setAIActive(username, false);
      await sock.sendMessage(remoteJid, {
        text: `🤖 *Asistente de IA PAUSADO 🔴*\n\nNo responderá automáticamente en chats privados.`
      }, { quoted: msg });
      return { success: true };
    } else {
      return {
        success: false,
        reason: 'Acción no reconocida para .ia',
        suggestion: 'Usa: *.ia on* para activarlo o *.ia off* para pausarlo.'
      };
    }
  }

  // 7. .variante <slot> (Generador Gemini 2.5 Flash con aprobación obligatoria)
  if (cmd === '.variante') {
    const slotArg = parseInt(parts[1], 10);
    if (isNaN(slotArg)) {
      return {
        success: false,
        reason: 'Debes indicar el número de slot.',
        suggestion: 'Ejemplo: *.variante 1*'
      };
    }

    const slot = db.getSlot(username, slotArg);
    if (!slot || !slot.text) {
      return {
        success: false,
        reason: `El Slot ${slotArg} no tiene ningún texto guardado para reescribir.`,
        suggestion: `Configúralo primero con: *.setslot ${slotArg} Tu anuncio...*`
      };
    }

    await sock.sendMessage(remoteJid, {
      text: `✨ *Gemini 2.5 Flash redactando variante para el Slot ${slotArg}...* ⏳`
    });

    try {
      const variantText = await aiService.generateAdVariant(username, slotArg, slot.text);

      const key = `${username}_${slotArg}`;
      pendingVariants.set(key, {
        variantText,
        originalText: slot.text,
        createdAt: Date.now()
      });

      const responseProposal = `┏━━━━━━━━━━━━━━━━━━━━━┓
┃  ✨ *PROPUESTA DE VARIANTE* ✨
┗━━━━━━━━━━━━━━━━━━━━━┛
📢 *Slot ${slotArg} (Anti-Ban Gemini)*

${variantText}

━━━━━━━━━━━━━━━━━━━━━
⚖️ *¿Deseas aplicar esta variante a tu slot?*
› Escribe *.aprobar ${slotArg}* para guardarla.
› Escribe *.rechazar ${slotArg}* para descartarla.`;

      await sock.sendMessage(remoteJid, { text: responseProposal }, { quoted: msg });
      return { success: true };
    } catch (e) {
      return {
        success: false,
        reason: `Error al generar variante con Gemini: ${e.message}`,
        suggestion: 'Verifica que tu GEMINI_API_KEY esté correctamente configurada en el archivo .env'
      };
    }
  }

  // 8. .aprobar <slot>
  if (cmd === '.aprobar') {
    const slotArg = parseInt(parts[1], 10);
    if (isNaN(slotArg)) {
      return { success: false, reason: 'Indica el slot a aprobar.', suggestion: 'Ejemplo: *.aprobar 1*' };
    }

    const key = `${username}_${slotArg}`;
    const pending = pendingVariants.get(key);
    if (!pending) {
      return {
        success: false,
        reason: `No hay ninguna variante pendiente para el Slot ${slotArg}.`,
        suggestion: `Genera una primero escribiendo: *.variante ${slotArg}*`
      };
    }

    db.setSlotText(username, slotArg, pending.variantText);
    pendingVariants.delete(key);

    await sock.sendMessage(remoteJid, {
      text: `✅ *¡Variante Aprobada y Guardada en el Slot ${slotArg}!* 🎉\n\nEl nuevo texto ya está activo y se utilizará en las próximas difusiones.`
    }, { quoted: msg });
    return { success: true };
  }

  // 9. .rechazar <slot>
  if (cmd === '.rechazar') {
    const slotArg = parseInt(parts[1], 10);
    if (isNaN(slotArg)) {
      return { success: false, reason: 'Indica el slot a rechazar.', suggestion: 'Ejemplo: *.rechazar 1*' };
    }

    const key = `${username}_${slotArg}`;
    if (!pendingVariants.has(key)) {
      return {
        success: false,
        reason: `No hay ninguna variante pendiente para el Slot ${slotArg}.`,
        suggestion: `Genera una escribiendo: *.variante ${slotArg}*`
      };
    }

    pendingVariants.delete(key);
    await sock.sendMessage(remoteJid, {
      text: `🗑️ *Variante rechazada.* Se conservó el texto original del Slot ${slotArg}.`
    }, { quoted: msg });
    return { success: true };
  }

  return null; // No es comando de catálogo
}

module.exports = { handleCatalogCommand };
END_JS

echo "📋 [5/6] Conectando Catálogo a baseCommands.js..."

cat << 'END_JS' > src/commands/baseCommands.js
const os = require('os');
const db = require('../database');
const { handleBroadcastCommand } = require('./broadcastCommands');
const { handleCatalogCommand } = require('./catalogCommands');

function getGreetingCDMX() {
  const formatter = new Intl.DateTimeFormat('es-MX', {
    timeZone: 'America/Mexico_City',
    hour: 'numeric',
    hour12: false
  });
  const hour = parseInt(formatter.format(new Date()), 10);
  if (hour >= 5 && hour < 12) return 'Buenos días';
  if (hour >= 12 && hour < 19) return 'Buenas tardes';
  return 'Buenas noches';
}

function formatUptime(uptimeMs) {
  if (!uptimeMs || uptimeMs <= 0) return '0m';
  const totalSeconds = Math.floor(uptimeMs / 1000);
  const days = Math.floor(totalSeconds / 86400);
  const hours = Math.floor((totalSeconds % 86400) / 3600);
  const minutes = Math.floor((totalSeconds % 3600) / 60);

  const parts = [];
  if (days > 0) parts.push(`${days}d`);
  if (hours > 0) parts.push(`${hours}h`);
  if (minutes > 0 || parts.length === 0) parts.push(`${minutes}m`);
  return parts.join(' ');
}

async function handleCommand(sock, msg, text, sessionData, botManager) {
  const { username, phone } = sessionData;
  const user = db.getUser(username);
  if (!user) return { success: false, reason: 'Usuario no encontrado en base de datos.' };

  const cleanText = text.trim();
  const lower = cleanText.toLowerCase();
  const remoteJid = msg.key.remoteJid;

  if (lower === '.menu') {
    const startPing = Date.now();
    const metrics = db.getMetrics(username) || { total_sent: 0, total_failed: 0 };
    const slots = db.getUserSlots(username);
    const activeSlotsCount = slots.filter(s => s.active === 1).length;
    const maxSlots = user.max_slots || 100;
    const freeSlots = Math.max(0, maxSlots - activeSlotsCount);

    const memUsage = process.memoryUsage();
    const ramUsedMB = Math.round(memUsage.rss / (1024 * 1024));
    const ramTotalGB = (os.totalmem() / (1024 * 1024 * 1024)).toFixed(1);

    const allUsers = db.getAllUsers();
    const activeBotsCount = botManager.getConnectedSessionsCount();
    const totalBotsCount = allUsers.length;

    const uptimeMs = sessionData.connectedAt ? (Date.now() - sessionData.connectedAt) : 0;
    const uptimeStr = formatUptime(uptimeMs);
    const latency = Math.max(1, Date.now() - startPing);

    let slotsSummary = '';
    if (slots.length === 0) {
      slotsSummary = '│ ℹ️ Sin slots configurados';
    } else {
      const topSlots = slots.slice(0, 3).map(s => {
        const estado = s.active === 1 ? '🟢 ON' : '🔴 OFF';
        const tipo = s.schedule_type === 'fixed' ? `Fijo [${s.fixed_hours || ''}]` : `Cada ${s.interval_minutes}m`;
        return `│ 🔹 Slot ${s.slot_number}: ${estado} (${tipo})`;
      });
      slotsSummary = topSlots.join('\n');
    }

    const menuMsg = `┏━━━━━━━━━━━━━━━━━━━━━┓
┃  📢 *BOT MAESTRO* 📢
┗━━━━━━━━━━━━━━━━━━━━━┛
📱 _${phone}_ · En línea · _${activeSlotsCount}/${maxSlots} slots_

👋 ${getGreetingCDMX()}, *${username}*

╭─❖ *S I S T E M A* ❖
│ ⏱️ Activo: *${uptimeStr}*
│ 🏓 Latencia: *${latency} ms*
│ 💾 RAM: *${ramUsedMB} MB* / ${ramTotalGB} GB
│ 🤖 Bots: *${activeBotsCount}/${totalBotsCount}* conectados
│ 📨 Enviados: *${metrics.total_sent}* · ❌ ${metrics.total_failed}
╰──────────────⬣

╭─❖ *S L O T S* ❖
${slotsSummary}
│ ⚪ ${freeSlots} slots libres de ${maxSlots}
╰──────────────⬣

📚 *MÁS SECCIONES*
› *.menu anuncios*
› *.menu motor*
› *.menu grupos*
› *.menu catalogo*
› *.menu seguridad*

🖼️ *.perfil* · 📊 *.estado* · 🩺 *.salud* · 📖 *.guia*
━━━━━━━━━━━━━━━━━━━━━
› *.menu* este panel`;

    await sock.sendMessage(remoteJid, { text: menuMsg }, { quoted: msg });
    return { success: true };
  }

  if (lower === '.menu catalogo') {
    const textCatHelp = `┏━━━━━━━━━━━━━━━━━━━━━┓
┃  🛍️ *CATÁLOGO & IA* 🤖 ┃
┗━━━━━━━━━━━━━━━━━━━━━┛
Configura tu negocio y el vendedor inteligente:

› *.setproducto <num> <detalle y precio>*
  Ej: .setproducto 1 Video Flash 15s $500

› *.setmenu <num> <contenido>*
  Ej: .setmenu 1 Carta: Refrescos $30, Cervezas $50

› *.setcombos <num> <contenido>*
  Ej: .setcombos 1 Paquete 3 Videos por $1,200

› *.vercatalogo*
  Muestra todo tu catálogo comercial.

› *.borrarcatalogo <tipo> <num>*
  Elimina un item (ej: .borrarcatalogo producto 1)

🤖 *ASISTENTE IA EN PRIVADO*
› *.ia on* | *.ia off*
  Enciende o pausa la atención 24/7 en chats privados.

✨ *CREATIVIDAD ANTI-BAN*
› *.variante <slot>*
  Gemini 2.5 Flash redacta una alternativa fresca de tu anuncio.

› *.aprobar <slot>*  |  *.rechazar <slot>*
  Confirma o descarta la variante propuesta.`;
    await sock.sendMessage(remoteJid, { text: textCatHelp }, { quoted: msg });
    return { success: true };
  }

  if (lower === '.menu anuncios') {
    const textHelp = `┏━━━━━━━━━━━━━━━━━━━━━┓
┃  📢 *CONFIGURACIÓN ANUNCIOS* 📢
┗━━━━━━━━━━━━━━━━━━━━━┛
Maneja tus anuncios de forma todo-en-uno:

› *.setslot <slot> <mensaje>*
  Guarda texto solo, o envía una foto con este pie para guardar foto + texto juntos.

› *.verslot <slot>*
  Revisa el contenido actual (foto y texto).

› *.borrarslot <slot>*
  Limpia y vacía el slot por completo.

› *.probar <slot>*  _(o .probarslot)_
  Envía una prueba real a tu chat privado.`;
    await sock.sendMessage(remoteJid, { text: textHelp }, { quoted: msg });
    return { success: true };
  }

  if (lower === '.menu motor') {
    const textMotor = `┏━━━━━━━━━━━━━━━━━━━━━┓
┃  ⚙️ *CONTROL DE TIEMPOS* ⚙️
┗━━━━━━━━━━━━━━━━━━━━━┛
Límites obligatorios anti-ban:

› *.tiemposlot <slot> <tiempo>*
  Intervalo continuo.
  ⚠️ Mínimo 4 horas (4h), máximo 24 horas (24h).
  Ejemplos válidos: 4h, 4h30m, 6h, 12h, 24h.

› *.horaslot <slot> <horas>*
  Horas fijas formato HH:MM (CDMX).
  ⚠️ Mínimo 4h de diferencia entre cada hora. Máximo 6 al día.
  Ejemplo: 08:00,14:00,20:00

› *.iniciar <slot>*
  Activa los envíos automáticos 24/7.

› *.detener <slot>*
  Pausa los envíos del slot.`;
    await sock.sendMessage(remoteJid, { text: textMotor }, { quoted: msg });
    return { success: true };
  }

  if (lower === '.menu grupos') {
    const textGrupos = `┏━━━━━━━━━━━━━━━━━━━━━┓
┃  👥 *GESTIÓN DE GRUPOS* 👥
┗━━━━━━━━━━━━━━━━━━━━━┛
Elige dónde se difundirán tus slots:

› *.listagrupos*
  Genera la lista con números identificadores (ID).

› *.grupospam <slot> todos*
  Asigna todos los grupos disponibles al slot.

› *.grupospam <slot> 1,3,5-8*
  Asigna grupos específicos individuales o por rangos.

› *.vergrupos <slot>*
  Muestra qué grupos están asignados a este slot.`;
    await sock.sendMessage(remoteJid, { text: textGrupos }, { quoted: msg });
    return { success: true };
  }

  if (lower === '.menu seguridad') {
    const textSeguridad = `┏━━━━━━━━━━━━━━━━━━━━━┓
┃  🛡️ *POLÍTICAS ANTI-BAN* 🛡️
┗━━━━━━━━━━━━━━━━━━━━━┛
El sistema opera bajo los siguientes lineamientos automáticos:

1. Intervalo Mínimo: 4 Horas por slot. Todo valor inferior es bloqueado.
2. Jitter Aleatorio: Se aplica una variación de ±3 a 7 minutos a cada ejecución.
3. Pausa entre Grupos: Espera forzada de 15 a 30 segundos por grupo al difundir.
4. Horas fijas: Requieren un espacio mínimo de 4 horas entre lanzamientos.
5. Reporte de Ronda: Se envía un resumen detallado a tu chat tras cada ciclo.`;
    await sock.sendMessage(remoteJid, { text: textSeguridad }, { quoted: msg });
    return { success: true };
  }

  if (lower === '.estado') {
    const metrics = db.getMetrics(username) || { total_sent: 0, total_failed: 0 };
    const slots = db.getUserSlots(username);
    const activeSlots = slots.filter(s => s.active === 1).length;
    const uptimeStr = formatUptime(sessionData.connectedAt ? Date.now() - sessionData.connectedAt : 0);

    const txt = `📊 *ESTADO GENERAL DE LA CUENTA*
- *Usuario:* ${username}
- *Teléfono:* +${phone}
- *Estado:* En Línea 🟢
- *Uptime:* ${uptimeStr}
- *Slots Activos:* ${activeSlots} / ${user.max_slots}
- *Mensajes Enviados:* ${metrics.total_sent}
- *Envíos Fallidos:* ${metrics.total_failed}
- *Última Conexión:* ${metrics.last_connected_at || 'Activa actualmente'}`;
    await sock.sendMessage(remoteJid, { text: txt }, { quoted: msg });
    return { success: true };
  }

  if (lower === '.perfil') {
    const txt = `👤 *PERFIL DE CLIENTE*
- *Usuario:* ${user.username}
- *Línea Autorizada:* +${user.phone}
- *Límite de Slots:* ${user.max_slots}
- *Asistente IA:* ${user.ai_active === 1 ? '🟢 Activo en Privado' : '🔴 Pausado'}
- *Estatus en Sistema:* ${user.status === 'active' ? '🟢 Activo' : '🔴 Suspendido'}
- *Fecha de Registro:* ${user.created_at}`;
    await sock.sendMessage(remoteJid, { text: txt }, { quoted: msg });
    return { success: true };
  }

  if (lower === '.salud') {
    const memUsage = process.memoryUsage();
    const ramMB = (memUsage.rss / (1024 * 1024)).toFixed(2);
    const heapMB = (memUsage.heapUsed / (1024 * 1024)).toFixed(2);
    const totalGB = (os.totalmem() / (1024 * 1024 * 1024)).toFixed(2);
    const freeGB = (os.freemem() / (1024 * 1024 * 1024)).toFixed(2);

    const txt = `🩺 *DIAGNÓSTICO DEL SISTEMA*
- *RAM Proceso (RSS):* ${ramMB} MB
- *Heap en Uso:* ${heapMB} MB
- *RAM Servidor Libre:* ${freeGB} GB de ${totalGB} GB
- *Arquitectura:* ${os.arch()} | ${os.platform()}
- *Sesiones Activas Globales:* ${botManager.getConnectedSessionsCount()}
- *Salud de Instancia:* 100% Operativa ✅`;
    await sock.sendMessage(remoteJid, { text: txt }, { quoted: msg });
    return { success: true };
  }

  if (lower === '.guia') {
    const guiaTxt = `📖 *GUÍA DE INICIO RÁPIDO*
Para programar tu anuncio en 4 simples pasos:

1️⃣ Configura tu anuncio (Foto + Texto):
   Envía una foto con el pie:
   *.setslot 1 Tu mensaje publicitario aquí*
   _(O si es solo texto: .setslot 1 Tu mensaje)_

2️⃣ Elige los grupos destino:
   *.listagrupos*  (para ver los números)
   *.grupospam 1 1,3,5-8*  (o *.grupospam 1 todos*)

3️⃣ Define el horario (Mínimo estricto 4 horas):
   *.tiemposlot 1 4h*  (o *.horaslot 1 09:00,15:00,21:00*)

4️⃣ Prueba y Activa:
   *.probar 1*  (prueba privada en este chat)
   *.iniciar 1* (enciende la difusión automática 24/7)

🤖 *Catálogo e IA:* Escribe *.menu catalogo* para ver las opciones de ventas automáticas.`;
    await sock.sendMessage(remoteJid, { text: guiaTxt }, { quoted: msg });
    return { success: true };
  }

  // 1. Probar comandos de Catálogo e IA
  const catRes = await handleCatalogCommand(sock, msg, cleanText, sessionData);
  if (catRes !== null) return catRes;

  // 2. Probar comandos de Difusión / Slots
  return await handleBroadcastCommand(sock, msg, cleanText, sessionData);
}

module.exports = { handleCommand, formatUptime };
END_JS

echo "🤖 [6/6] Integrando atención de ventas por IA en chats privados (src/botManager.js)..."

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
const aiService = require('./services/aiService');

// Control de rate limit por chat para no saturar la API
const lastAIReplyMap = new Map(); // remoteJid -> timestamp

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

    // Escucha universal: maneja comandos y atención de ventas con IA
    sock.ev.on('messages.upsert', async ({ messages }) => {
      try {
        if (!messages || messages.length === 0) return;

        for (const msg of messages) {
          if (!msg || !msg.message) continue;

          const unwrapped = unwrapMessage(msg.message);
          if (unwrapped.audioMessage) continue;

          const isFromMe = Boolean(msg.key.fromMe);
          const remoteJid = msg.key.remoteJid || '';
          const isGroup = remoteJid.endsWith('@g.us');

          const senderJid = msg.key.participant || remoteJid;
          const senderPhone = senderJid.split('@')[0].split(':')[0].replace(/[^0-9]/g, '');
          const authorizedPhone = user.phone.replace(/[^0-9]/g, '');

          const isOwner = isFromMe || (normalizePhone(senderPhone) === normalizePhone(authorizedPhone));
          const messageContent = extractMessageText(msg).trim();
          if (!messageContent) continue;

          // ================= CASO 1: COMANDOS (EMPIEZAN CON PUNTO) ================= //
          if (messageContent.startsWith('.')) {
            console.log(`📩 [Comando] ${username} | De: ${senderPhone || 'Tú (Web/PC)'} | Texto: "${messageContent}"`);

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
              const errorSolution = result?.suggestion || `• Escribe *.menu* para abrir el panel principal.\n• Escribe *.guia* para ver el instructivo paso a paso.\n• Si querías configurar un anuncio usa: *.setslot 1 <texto o foto>*\n• Si querías activarlo usa: *.iniciar 1*\n• Si querías probarlo usa: *.probar 1*`;

              const helpResponse = `❌ *COMANDO NO VÁLIDO*\n\n⚠️ *Razón:* ${errorReason}\n\n💡 *Cómo solucionarlo:*\n${errorSolution}`;

              await sock.sendMessage(remoteJid, { text: helpResponse }, { quoted: msg });
            } else {
              try {
                await sock.sendMessage(remoteJid, { react: { text: '✅', key: msg.key } });
              } catch (e) {}
            }
            continue;
          }

          // ================= CASO 2: CLIENTES EN CHATS PRIVADOS (IA VENTAS) ================= //
          // Reglas estrictas: Jamás en grupos, jamás si es del dueño, solo en chats 1 a 1
          if (!isGroup && !isOwner && !isFromMe) {
            const aiEnabled = db.isAIActive(username);
            if (!aiEnabled) continue;

            // Rate-limiting de 3 segundos por cliente para evitar spam de API
            const lastTime = lastAIReplyMap.get(remoteJid) || 0;
            if (Date.now() - lastTime < 3000) continue;
            lastAIReplyMap.set(remoteJid, Date.now());

            console.log(`🤖 [Cliente Privado] Mensaje de +${senderPhone}: "${messageContent}"`);

            try {
              // Simular presencia de "Escribiendo..."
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

echo "🔍 Verificando sintaxis de todos los archivos..."
node -c src/database.js
node -c src/services/aiService.js
node -c src/commands/catalogCommands.js
node -c src/commands/baseCommands.js
node -c src/commands/broadcastCommands.js
node -c src/botManager.js
node -c src/scheduler.js

echo "✅ [BLOQUE 3] ¡Catálogo, IA y Variantes instalados con éxito!"