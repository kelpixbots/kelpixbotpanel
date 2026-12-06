const path = require('path');
const fs = require('fs');
const sharp = require('sharp');
const { downloadMediaMessage } = require('@whiskeysockets/baileys');
const db = require('../database');

function calculateJitterMs() {
  const minMinutes = 3;
  const maxMinutes = 7;
  const minutes = Math.floor(Math.random() * (maxMinutes - minMinutes + 1)) + minMinutes;
  const sign = Math.random() < 0.5 ? -1 : 1;
  return sign * minutes * 60 * 1000;
}

function parseIntervalToMinutes(str) {
  const clean = str.trim().toLowerCase();
  const match = clean.match(/^(\d+)h(?:(\d+)m)?$/);
  if (!match) return null;

  const hours = parseInt(match[1], 10);
  const minutes = match[2] ? parseInt(match[2], 10) : 0;
  return (hours * 60) + minutes;
}

function getNextIntervalRun(intervalMinutes) {
  const baseTime = Date.now() + (intervalMinutes * 60 * 1000);
  const jitter = calculateJitterMs();
  const targetTime = Math.max(Date.now() + (10 * 60 * 1000), baseTime + jitter);
  return new Date(targetTime).toISOString().replace('T', ' ').substring(0, 19);
}

function parseAndValidateFixedHours(hoursStr) {
  const rawParts = hoursStr.split(',').map(s => s.trim());
  if (rawParts.length === 0 || rawParts.length > 6) {
    return { valid: false, error: 'Máximo 6 horarios fijos al día permitidos.', suggestion: 'Reduce los horarios a 6 o menos (ej: .horaslot 1 09:00,15:00,21:00).' };
  }

  const timesInMinutes = [];
  for (const part of rawParts) {
    const m = part.match(/^([01]?\d|2[0-3]):([0-5]\d)$/);
    if (!m) {
      return { valid: false, error: `Formato inválido en "${part}".`, suggestion: 'Usa formato de 24 horas HH:MM separado por comas (ejemplo: .horaslot 1 08:30,14:00,20:00).' };
    }
    const mins = (parseInt(m[1], 10) * 60) + parseInt(m[2], 10);
    timesInMinutes.push(mins);
  }

  timesInMinutes.sort((a, b) => a - b);

  for (let i = 0; i < timesInMinutes.length - 1; i++) {
    if ((timesInMinutes[i + 1] - timesInMinutes[i]) < 240) {
      return { valid: false, error: 'Debe haber al menos 4 horas de diferencia entre cada horario.', suggestion: 'Asegúrate de separar cada hora por 4 horas o más (ej: 09:00,15:00,21:00).' };
    }
  }

  if (timesInMinutes.length > 1) {
    const circularDiff = (1440 - timesInMinutes[timesInMinutes.length - 1]) + timesInMinutes[0];
    if (circularDiff < 240) {
      return { valid: false, error: 'La diferencia entre la última hora del día y la primera del día siguiente debe ser mínimo 4 horas.', suggestion: 'Ajusta la última hora para dejar 4 horas libres hasta la primera de la mañana.' };
    }
  }

  return { valid: true, cleanString: rawParts.join(',') };
}

function getNextFixedHourRun(hoursStr) {
  const parts = hoursStr.split(',').map(s => s.trim());
  const now = new Date();

  const formatter = new Intl.DateTimeFormat('en-US', {
    timeZone: 'America/Mexico_City',
    year: 'numeric', month: '2-digit', day: '2-digit',
    hour: '2-digit', minute: '2-digit', second: '2-digit',
    hour12: false
  });
  const partsCDMX = formatter.formatToParts(now);
  const getPart = (type) => partsCDMX.find(p => p.type === type).value;

  const currentYear = parseInt(getPart('year'), 10);
  const currentMonth = parseInt(getPart('month'), 10) - 1;
  const currentDay = parseInt(getPart('day'), 10);
  const currentHour = parseInt(getPart('hour'), 10);
  const currentMinute = parseInt(getPart('minute'), 10);
  const currentTotalMins = (currentHour * 60) + currentMinute;

  let chosenHour = null;
  let chosenMin = null;
  let isTomorrow = false;

  const sortedCandidates = parts.map(p => {
    const [h, m] = p.split(':').map(Number);
    return { h, m, total: (h * 60) + m };
  }).sort((a, b) => a.total - b.total);

  const future = sortedCandidates.find(c => c.total > currentTotalMins + 5);
  if (future) {
    chosenHour = future.h;
    chosenMin = future.m;
  } else {
    chosenHour = sortedCandidates[0].h;
    chosenMin = sortedCandidates[0].m;
    isTomorrow = true;
  }

  const targetDate = new Date(Date.UTC(currentYear, currentMonth, currentDay + (isTomorrow ? 1 : 0), chosenHour + 6, chosenMin, 0));
  const jitterMs = calculateJitterMs();
  const finalDate = new Date(targetDate.getTime() + jitterMs);

  return finalDate.toISOString().replace('T', ' ').substring(0, 19);
}

function parseGroupSelection(str, cachedGroups) {
  const clean = str.trim().toLowerCase();
  if (clean === 'todos') {
    return cachedGroups.map(g => ({ jid: g.jid, name: g.name }));
  }

  const selectedIndices = new Set();
  const tokens = clean.split(',');

  for (const token of tokens) {
    const t = token.trim();
    if (t.includes('-')) {
      const [startStr, endStr] = t.split('-').map(s => s.trim());
      const start = parseInt(startStr, 10);
      const end = parseInt(endStr, 10);
      if (isNaN(start) || isNaN(end) || start > end) return null;
      for (let i = start; i <= end; i++) selectedIndices.add(i);
    } else {
      const num = parseInt(t, 10);
      if (isNaN(num)) return null;
      selectedIndices.add(num);
    }
  }

  const result = [];
  for (const idx of selectedIndices) {
    const found = cachedGroups.find(g => g.group_index === idx);
    if (found) {
      result.push({ jid: found.jid, name: found.name });
    }
  }

  return result.length > 0 ? result : null;
}

async function handleBroadcastCommand(sock, msg, text, sessionData) {
  const { username } = sessionData;
  const remoteJid = msg.key.remoteJid;
  const user = db.getUser(username);
  if (!user) return { success: false, reason: 'Usuario no autenticado.' };

  const parts = text.trim().split(/\s+/);
  const cmd = parts[0].toLowerCase();
  const slotArg = parseInt(parts[1], 10);

  // 1. .setslot <slot> [texto]
  if (cmd === '.setslot' || cmd === '.settexto' || cmd === '.setimagen') {
    if (isNaN(slotArg) || slotArg < 1 || slotArg > user.max_slots) {
      return {
        success: false,
        reason: `El número de slot "${parts[1] || ''}" no es válido.`,
        suggestion: `Elige un número del 1 al ${user.max_slots}.\nEjemplo: *.setslot 1 Tu anuncio aquí*`
      };
    }

    let imageMsg = msg.message?.imageMessage;
    let quotedMsg = msg.message?.extendedTextMessage?.contextInfo?.quotedMessage?.imageMessage;
    let targetMessageObj = null;

    if (imageMsg) {
      targetMessageObj = msg;
    } else if (quotedMsg) {
      targetMessageObj = { message: { imageMessage: quotedMsg } };
    }

    let explicitText = parts.slice(2).join(' ').trim();
    let quotedCaption = quotedMsg?.caption ? quotedMsg.caption.trim() : '';
    let directCaption = (imageMsg && imageMsg.caption) ? imageMsg.caption.replace(/^\.set[a-zA-Z0-9]+\s+\d+\s*/i, '').trim() : '';

    let finalText = explicitText || quotedCaption || directCaption || '';
    let savedImage = false;
    let sizeKB = 0;

    if (targetMessageObj) {
      try {
        const buffer = await downloadMediaMessage(
          targetMessageObj,
          'buffer',
          {},
          { reuploadRequest: sock.updateMediaMessage }
        );

        let compressedBuffer = await sharp(buffer)
          .resize({ width: 1280, height: 1280, fit: 'inside', withoutEnlargement: true })
          .jpeg({ quality: 78, progressive: true })
          .toBuffer();

        if (compressedBuffer.length > 200 * 1024) {
          compressedBuffer = await sharp(buffer)
            .resize({ width: 1024, height: 1024, fit: 'inside', withoutEnlargement: true })
            .jpeg({ quality: 65 })
            .toBuffer();
        }

        const userUploadDir = path.join(__dirname, '..', 'uploads', username);
        if (!fs.existsSync(userUploadDir)) {
          fs.mkdirSync(userUploadDir, { recursive: true });
        }

        const filePath = path.join(userUploadDir, `slot_${slotArg}.jpg`);
        fs.writeFileSync(filePath, compressedBuffer);
        db.setSlotImage(username, slotArg, filePath);
        sizeKB = Math.round(compressedBuffer.length / 1024);
        savedImage = true;
      } catch (err) {
        console.error('[Error Sharp SetSlot]', err);
      }
    }

    if (finalText) {
      db.setSlotText(username, slotArg, finalText);
    }

    const currentSlot = db.getSlot(username, slotArg);
    const hasImageNow = currentSlot && currentSlot.image_path && fs.existsSync(currentSlot.image_path);
    const hasTextNow = currentSlot && currentSlot.text;

    if (savedImage && finalText) {
      await sock.sendMessage(remoteJid, {
        text: `✅ *Slot ${slotArg} configurado al 100% (Foto + Texto)*\n\n📝 *Texto:* "${finalText}"\n🖼️ *Imagen:* Optimizada a ${sizeKB} KB (< 200 KB seguro)`
      }, { quoted: msg });
      return { success: true };
    } else if (savedImage) {
      if (hasTextNow) {
        await sock.sendMessage(remoteJid, {
          text: `✅ *Imagen actualizada en Slot ${slotArg} (${sizeKB} KB)*\n📝 Conservando texto anterior: "${currentSlot.text}"`
        }, { quoted: msg });
      } else {
        await sock.sendMessage(remoteJid, {
          text: `✅ *Imagen asignada al Slot ${slotArg} (${sizeKB} KB)*\n💡 _Tip: Para agregarle texto escribe: .setslot ${slotArg} Tu texto..._`
        }, { quoted: msg });
      }
      return { success: true };
    } else if (finalText) {
      if (hasImageNow) {
        await sock.sendMessage(remoteJid, {
          text: `✅ *Texto actualizado en Slot ${slotArg}:*\n"${finalText}"\n🖼️ _(Conservando foto guardada previamente)_`
        }, { quoted: msg });
      } else {
        await sock.sendMessage(remoteJid, {
          text: `✅ *Texto guardado en Slot ${slotArg}:*\n"${finalText}"`
        }, { quoted: msg });
      }
      return { success: true };
    } else {
      return {
        success: false,
        reason: 'No especificaste ningún texto ni enviaste foto para este slot.',
        suggestion: `• Envía una foto con el pie: *.setslot ${slotArg} Tu anuncio*\n• O responde a una foto con: *.setslot ${slotArg}*\n• O escribe solo texto: *.setslot ${slotArg} Tu anuncio*`
      };
    }
  }

  // 2. .verslot / .vertexto
  if (cmd === '.verslot' || cmd === '.vertexto') {
    if (isNaN(slotArg)) {
      return { success: false, reason: 'No indicaste el número de slot.', suggestion: 'Usa: *.verslot 1* (o el número que quieras consultar).' };
    }
    const slot = db.getSlot(username, slotArg);
    if (!slot || (!slot.text && !slot.image_path)) {
      return { success: false, reason: `El Slot ${slotArg} está completamente vacío.`, suggestion: `Configúralo primero enviando: *.setslot ${slotArg} Tu texto publicitario*` };
    }

    let txt = `📋 *CONTENIDO DEL SLOT ${slotArg}*\n\n`;
    txt += `📝 *Texto:* ${slot.text || '_Sin texto asignado_'}\n`;
    txt += `🖼️ *Imagen:* ${slot.image_path && fs.existsSync(slot.image_path) ? 'Sí adjunta (' + Math.round(fs.statSync(slot.image_path).size / 1024) + ' KB)' : 'Ninguna'}\n`;
    txt += `⏱️ *Programación:* ${slot.schedule_type === 'fixed' ? 'Fija [' + slot.fixed_hours + ']' : 'Cada ' + slot.interval_minutes + 'm'}\n`;
    txt += `🟢 *Estado:* ${slot.active === 1 ? 'Activo 🚀' : 'Detenido ⏸️'}`;

    await sock.sendMessage(remoteJid, { text: txt }, { quoted: msg });
    return { success: true };
  }

  // 3. .borrarslot
  if (cmd === '.borrarslot' || cmd === '.borrartexto' || cmd === '.borrarimagen') {
    if (isNaN(slotArg)) {
      return { success: false, reason: 'No indicaste el slot a borrar.', suggestion: 'Ejemplo: *.borrarslot 1*' };
    }
    db.clearSlotText(username, slotArg);
    db.clearSlotImage(username, slotArg);
    await sock.sendMessage(remoteJid, { text: `🗑️ Slot ${slotArg} vaciado por completo.` }, { quoted: msg });
    return { success: true };
  }

  // 4. .listagrupos
  if (cmd === '.listagrupos') {
    await sock.sendMessage(remoteJid, { text: `🔍 Consultando tus grupos en WhatsApp...` });
    try {
      const groupsData = await sock.groupFetchAllParticipating();
      const groupsList = Object.values(groupsData).map(g => ({
        jid: g.id,
        name: g.subject || 'Sin Nombre'
      }));

      if (groupsList.length === 0) {
        return { success: false, reason: 'Tu cuenta de WhatsApp no pertenece a ningún grupo.', suggestion: 'Únete o crea un grupo en tu WhatsApp y vuelve a intentar.' };
      }

      db.saveGroupCache(username, groupsList);

      let msgList = `╭─❖ *GRUPOS DISPONIBLES (${groupsList.length})* ❖\n`;
      groupsList.forEach((g, idx) => {
        msgList += `│ *${idx + 1}.* ${g.name.substring(0, 32)}\n`;
      });
      msgList += `╰──────────────⬣\n\n`;
      msgList += `📌 *Para asignarlos a un slot usa:*\n`;
      msgList += `› *.grupospam 1 todos*\n`;
      msgList += `› *.grupospam 1 1,3,5-8*`;

      await sock.sendMessage(remoteJid, { text: msgList }, { quoted: msg });
      return { success: true };
    } catch (e) {
      return { success: false, reason: `Error consultando grupos: ${e.message}`, suggestion: 'Reintenta en unos momentos.' };
    }
  }

  // 5. .grupospam / .gruposlot
  if (cmd === '.grupospam' || cmd === '.gruposlot') {
    if (isNaN(slotArg) || !parts[2]) {
      return {
        success: false,
        reason: 'Faltan parámetros en el comando.',
        suggestion: `Usa: *.grupospam ${slotArg || 1} todos* para todos los grupos.\nO usa: *.grupospam ${slotArg || 1} 1,3,5-10* para números específicos.`
      };
    }

    const cached = db.getGroupCache(username);
    if (cached.length === 0) {
      return {
        success: false,
        reason: 'Aún no has sincronizado la lista de grupos.',
        suggestion: 'Escribe primero *.listagrupos* para que el bot detecte tus grupos y números.'
      };
    }

    const targets = parseGroupSelection(parts[2], cached);
    if (!targets) {
      return {
        success: false,
        reason: `La selección de grupos "${parts[2]}" no es válida.`,
        suggestion: 'Revisa los números disponibles usando *.listagrupos* y vuelve a intentar.'
      };
    }

    db.setSlotTargetGroups(username, slotArg, JSON.stringify(targets));
    await sock.sendMessage(remoteJid, {
      text: `✅ *Slot ${slotArg} configurado con ${targets.length} grupos destino.*`
    }, { quoted: msg });
    return { success: true };
  }

  // 6. .vergrupos
  if (cmd === '.vergrupos') {
    if (isNaN(slotArg)) {
      return { success: false, reason: 'Indica el número de slot.', suggestion: 'Ejemplo: *.vergrupos 1*' };
    }
    const slot = db.getSlot(username, slotArg);
    if (!slot || !slot.target_groups) {
      return { success: false, reason: `El Slot ${slotArg} no tiene grupos asignados.`, suggestion: `Asígnalos escribiendo: *.grupospam ${slotArg} todos*` };
    }

    const groups = JSON.parse(slot.target_groups || '[]');
    let txt = `👥 *GRUPOS DEL SLOT ${slotArg} (${groups.length})*\n`;
    groups.slice(0, 30).forEach((g, i) => {
      txt += `• ${i + 1}. ${g.name}\n`;
    });
    if (groups.length > 30) txt += `_... y ${groups.length - 30} grupos más._`;
    await sock.sendMessage(remoteJid, { text: txt }, { quoted: msg });
    return { success: true };
  }

  // 7. .tiemposlot / .tiempospam
  if (cmd === '.tiempospam' || cmd === '.tiemposlot') {
    if (isNaN(slotArg) || !parts[2]) {
      return {
        success: false,
        reason: 'Falta especificar el intervalo de tiempo.',
        suggestion: `Ejemplos válidos:\n• *.tiemposlot 1 4h* (cada 4 horas)\n• *.tiemposlot 1 6h30m* (cada 6h y media)\n• *.tiemposlot 1 12h*`
      };
    }

    const minutes = parseIntervalToMinutes(parts[2]);
    if (!minutes) {
      return {
        success: false,
        reason: `El formato de tiempo "${parts[2]}" no se reconoce.`,
        suggestion: 'Usa formatos como: 4h, 4h30m, 6h, 12h, 24h.'
      };
    }

    if (minutes < 240 || minutes > 1440) {
      return {
        success: false,
        reason: '⚠️ LÍMITE ANTI-BAN: WhatsApp bloquea cuentas con envíos muy frecuentes.',
        suggestion: `Configura un intervalo de mínimo *4h* y máximo *24h*.\nEjemplo seguro: *.tiemposlot ${slotArg} 4h*`
      };
    }

    db.setSlotInterval(username, slotArg, minutes);
    await sock.sendMessage(remoteJid, {
      text: `✅ *Intervalo del Slot ${slotArg} fijado cada ${parts[2]}*\n🎲 Se aplicará jitter aleatorio de ±3 a 7 minutos en cada ciclo.`
    }, { quoted: msg });
    return { success: true };
  }

  // 8. .horaslot / .horaspam
  if (cmd === '.horaspam' || cmd === '.horaslot') {
    if (isNaN(slotArg) || !parts[2]) {
      return {
        success: false,
        reason: 'Falta especificar las horas fijas.',
        suggestion: 'Usa formato HH:MM (24 horas) separadas por coma.\nEjemplo: *.horaslot 1 09:00,15:00,21:00*'
      };
    }

    const validation = parseAndValidateFixedHours(parts[2]);
    if (!validation.valid) {
      return { success: false, reason: validation.error, suggestion: validation.suggestion };
    }

    db.setSlotFixedHours(username, slotArg, validation.cleanString);
    await sock.sendMessage(remoteJid, {
      text: `✅ *Horas fijas del Slot ${slotArg} configuradas en:* ${validation.cleanString} (Hora CDMX)\n🛡️ Cumple separación mínima de 4 horas.`
    }, { quoted: msg });
    return { success: true };
  }

  // 9. .probar / .probarslot / .probarspam
  if (cmd === '.probarslot' || cmd === '.probar' || cmd === '.probarspam') {
    if (isNaN(slotArg)) {
      return { success: false, reason: 'Falta indicar el número de slot a probar.', suggestion: 'Ejemplo: *.probar 1*' };
    }
    const slot = db.getSlot(username, slotArg);
    if (!slot || (!slot.text && !slot.image_path)) {
      return {
        success: false,
        reason: `El Slot ${slotArg} no tiene texto ni foto configurados.`,
        suggestion: `Configúralo primero enviando:\n*.setslot ${slotArg} Tu anuncio aquí*`
      };
    }

    await sock.sendMessage(remoteJid, { text: `📢 *[VISTA PREVIA DEL SLOT ${slotArg}]*` });

    if (slot.image_path && fs.existsSync(slot.image_path)) {
      await sock.sendMessage(remoteJid, {
        image: fs.readFileSync(slot.image_path),
        caption: slot.text || ''
      });
    } else if (slot.text) {
      await sock.sendMessage(remoteJid, { text: slot.text });
    }

    return { success: true };
  }

  // 10. .iniciar / .iniciarslot / .iniciarspam
  if (cmd === '.iniciar' || cmd === '.iniciarslot' || cmd === '.iniciarspam') {
    if (isNaN(slotArg)) {
      return { success: false, reason: 'Falta indicar el slot que deseas activar.', suggestion: 'Ejemplo: *.iniciar 1*' };
    }
    const slot = db.getSlot(username, slotArg);
    if (!slot || (!slot.text && !slot.image_path)) {
      return {
        success: false,
        reason: `El Slot ${slotArg} está vacío.`,
        suggestion: `Debes configurarle un texto o foto antes de encenderlo:\n*.setslot ${slotArg} Tu mensaje publicitario*`
      };
    }

    const targetGroups = JSON.parse(slot.target_groups || '[]');
    if (targetGroups.length === 0) {
      return {
        success: false,
        reason: `El Slot ${slotArg} no tiene ningún grupo asignado.`,
        suggestion: `Asigna tus grupos primero escribiendo:\n*.grupospam ${slotArg} todos*`
      };
    }

    let nextRun = null;
    if (slot.schedule_type === 'fixed') {
      nextRun = getNextFixedHourRun(slot.fixed_hours || '09:00');
    } else {
      nextRun = getNextIntervalRun(slot.interval_minutes || 240);
    }

    db.setSlotActive(username, slotArg, true, nextRun);
    await sock.sendMessage(remoteJid, {
      text: `🚀 *Slot ${slotArg} ACTIVADO con éxito*\n\n🎯 Grupos destino: *${targetGroups.length}*\n⏱️ Próximo lanzamiento programado: *${nextRun}* (con jitter aleatorio)\n🛡️ Pausa entre grupos: *15 a 30 segundos*\n📩 _Recibirás la tarjeta de 'Ronda Completa' en este chat al terminar cada difusión._`
    }, { quoted: msg });
    return { success: true };
  }

  // 11. .detener / .detenerslot / .detenerspam
  if (cmd === '.detener' || cmd === '.detenerslot' || cmd === '.detenerspam') {
    if (isNaN(slotArg)) {
      return { success: false, reason: 'Falta indicar el slot que deseas pausar.', suggestion: 'Ejemplo: *.detener 1*' };
    }
    db.setSlotActive(username, slotArg, false, null);
    await sock.sendMessage(remoteJid, { text: `⏸️ *Slot ${slotArg} DETENIDO.* Se han pausado los envíos automáticos.` }, { quoted: msg });
    return { success: true };
  }

  // Si no coincide con ningún comando de broadcast
  return {
    success: false,
    reason: `El comando "${cmd}" no existe.`,
    suggestion: `• Escribe *.menu* para ver el listado de comandos válidos.\n• Escribe *.guia* para ver los 4 pasos para publicar un anuncio.`
  };
}

module.exports = {
  handleBroadcastCommand,
  getNextIntervalRun,
  getNextFixedHourRun
};
