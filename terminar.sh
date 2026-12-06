#!/usr/bin/env bash
set -e

echo "🛍️ Creando src/commands/catalogCommands.js..."

cat << 'END_JS' > src/commands/catalogCommands.js
const db = require('../database');
const aiService = require('../services/aiService');

const pendingVariants = new Map();

async function handleCatalogCommand(sock, msg, text, sessionData) {
  const { username } = sessionData;
  const remoteJid = msg.key.remoteJid;
  const parts = text.trim().split(/\s+/);
  const cmd = parts[0].toLowerCase();
  const num = parseInt(parts[1], 10);
  const content = parts.slice(2).join(' ').trim();

  // .setproducto, .setmenu, .setcombos
  if (cmd === '.setproducto' || cmd === '.setmenu' || cmd === '.setcombos' || cmd === '.setcombo') {
    const type = cmd.includes('producto') ? 'producto' : (cmd.includes('menu') ? 'menu' : 'combo');
    if (isNaN(num) || !content) {
      return { success: false, reason: `Faltan datos para ${type}.`, suggestion: `Usa: *${cmd} <número> <descripción y precio>*` };
    }
    db.setCatalogItem(username, type, num, content);
    await sock.sendMessage(remoteJid, { text: `✅ *${type.toUpperCase()} #${num} guardado en el Catálogo*\n\n"${content}"` }, { quoted: msg });
    return { success: true };
  }

  // .vercatalogo
  if (cmd === '.vercatalogo') {
    const items = db.getCatalog(username);
    if (!items || items.length === 0) {
      return { success: false, reason: 'Tu catálogo está vacío.', suggestion: 'Agrega productos con: *.setproducto 1 Descripción y precio*' };
    }
    let txt = `┏━━━━━━━━━━━━━━━━━━━━━┓\n┃  🛍️ *CATÁLOGO OFICIAL* 🛍️\n┗━━━━━━━━━━━━━━━━━━━━━┛\n\n`;
    items.forEach(i => { txt += `• [${i.type.toUpperCase()} #${i.item_number}]: ${i.content}\n`; });
    txt += `\n🤖 *Asistente IA:* ${db.isAIActive(username) ? '🟢 Activo en Privado' : '🔴 Pausado'}`;
    await sock.sendMessage(remoteJid, { text: txt }, { quoted: msg });
    return { success: true };
  }

  // .borrarcatalogo <tipo> <num>
  if (cmd === '.borrarcatalogo' || cmd === '.borrarcatalog') {
    const type = (parts[1] || '').toLowerCase();
    const itemNum = parseInt(parts[2], 10);
    if (!['producto', 'menu', 'combo'].includes(type) || isNaN(itemNum)) {
      return { success: false, reason: 'Tipo o número inválido.', suggestion: 'Usa: *.borrarcatalogo <producto|menu|combo> <número>*' };
    }
    db.deleteCatalogItem(username, type, itemNum);
    await sock.sendMessage(remoteJid, { text: `🗑️ Item *${type} #${itemNum}* eliminado del Catálogo.` }, { quoted: msg });
    return { success: true };
  }

  // .ia on / .ia off
  if (cmd === '.ia') {
    const action = (parts[1] || '').toLowerCase();
    if (action === 'on' || action === 'off') {
      db.setAIActive(username, action === 'on');
      await sock.sendMessage(remoteJid, { text: `🤖 *Asistente de IA ${action === 'on' ? 'ACTIVADO 🟢' : 'PAUSADO 🔴'}*` }, { quoted: msg });
      return { success: true };
    }
    return { success: false, reason: 'Acción no válida.', suggestion: 'Usa: *.ia on* o *.ia off*' };
  }

  // .variante <slot>
  if (cmd === '.variante') {
    if (isNaN(num)) return { success: false, reason: 'Indica el slot.', suggestion: 'Ejemplo: *.variante 1*' };
    const slot = db.getSlot(username, num);
    if (!slot || !slot.text) return { success: false, reason: `El Slot ${num} no tiene texto.`, suggestion: `Configúralo con *.setslot ${num} Tu texto*` };
    await sock.sendMessage(remoteJid, { text: `✨ *Gemini 2.5 Flash redactando variante para el Slot ${num}...* ⏳` });
    try {
      const variantText = await aiService.generateAdVariant(username, num, slot.text);
      pendingVariants.set(`${username}_${num}`, variantText);
      const prop = `┏━━━━━━━━━━━━━━━━━━━━━┓\n┃  ✨ *PROPUESTA DE VARIANTE* ✨\n┗━━━━━━━━━━━━━━━━━━━━━┛\n📢 *Slot ${num} (Gemini)*\n\n${variantText}\n\n━━━━━━━━━━━━━━━━━━━━━\n› Escribe *.aprobar ${num}* para guardarla.\n› Escribe *.rechazar ${num}* para descartarla.`;
      await sock.sendMessage(remoteJid, { text: prop }, { quoted: msg });
      return { success: true };
    } catch (e) {
      return { success: false, reason: `Error Gemini: ${e.message}`, suggestion: 'Revisa tu GEMINI_API_KEY en .env' };
    }
  }

  // .aprobar <slot>
  if (cmd === '.aprobar') {
    if (isNaN(num)) return { success: false, reason: 'Indica el slot.', suggestion: 'Ejemplo: *.aprobar 1*' };
    const key = `${username}_${num}`;
    const variantText = pendingVariants.get(key);
    if (!variantText) return { success: false, reason: `No hay variante pendiente para Slot ${num}.`, suggestion: `Genera una con: *.variante ${num}*` };
    db.setSlotText(username, num, variantText);
    pendingVariants.delete(key);
    await sock.sendMessage(remoteJid, { text: `✅ *¡Variante Aprobada y Guardada en el Slot ${num}!* 🎉` }, { quoted: msg });
    return { success: true };
  }

  // .rechazar <slot>
  if (cmd === '.rechazar') {
    if (isNaN(num)) return { success: false, reason: 'Indica el slot.', suggestion: 'Ejemplo: *.rechazar 1*' };
    pendingVariants.delete(`${username}_${num}`);
    await sock.sendMessage(remoteJid, { text: `🗑️ *Variante rechazada.* Se conservó el texto original del Slot ${num}.` }, { quoted: msg });
    return { success: true };
  }

  return null;
}

module.exports = { handleCatalogCommand };
END_JS

echo "🔍 Verificando sintaxis de todos los archivos..."
node -c src/database.js
node -c src/services/aiService.js
node -c src/commands/catalogCommands.js
node -c src/commands/groupCommands.js
node -c src/commands/broadcastCommands.js
node -c src/commands/baseCommands.js
node -c src/botManager.js
node -c src/scheduler.js
node -c src/server.js

echo "✅ [Listo] Todos los archivos verificados al 100%."
echo "🚀 Arrancando servidor..."
pkill -f node 2>/dev/null || true
npm start