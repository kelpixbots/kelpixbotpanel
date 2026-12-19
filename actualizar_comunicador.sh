#!/usr/bin/env bash
set -e

echo "📦 Actualizando src/commands/groupCommands.js con nuevo diseño de .n..."

cat << 'END_JS' > src/commands/groupCommands.js
const sharp = require('sharp');
const { downloadMediaMessage } = require('@whiskeysockets/baileys');
const db = require('../database');

// Comprobar si el emisor es Admin (reconociendo números con y sin lada)
async function isSenderAdmin(sock, groupJid, senderJid) {
  try {
    const meta = await sock.groupMetadata(groupJid);
    const sClean = (senderJid || '').split('@')[0].split(':')[0].replace(/[^0-9]/g, '');
    const participant = meta.participants.find(p => {
      const pClean = (p.id || '').split('@')[0].split(':')[0].replace(/[^0-9]/g, '');
      return (
        p.id === senderJid ||
        pClean === sClean ||
        (pClean.length >= 8 && sClean.length >= 8 && pClean.endsWith(sClean.slice(-8)))
      );
    });
    return participant?.admin === 'admin' || participant?.admin === 'superadmin';
  } catch (e) {
    return false;
  }
}

// Analizador flexible de tiempos: acepta "5 min", "5m", "5 minutos", "2h", "4 horas", etc.
function parseNoticeArgs(fullText) {
  let raw = fullText.replace(/^\.n\s+/i, '').trim();
  const timeRegex = /^(\d+)\s*(m|min|mins|minutos?|h|hrs?|horas?)\b\s*/i;

  let time1Mins = null;
  let time2Hours = null;

  const match1 = raw.match(timeRegex);
  if (match1) {
    const val = parseInt(match1[1], 10);
    const unit = match1[2].toLowerCase();
    time1Mins = unit.startsWith('h') ? val * 60 : val;
    raw = raw.slice(match1[0].length).trim();

    const match2 = raw.match(timeRegex);
    if (match2) {
      const val2 = parseInt(match2[1], 10);
      const unit2 = match2[2].toLowerCase();
      const mins2 = unit2.startsWith('h') ? val2 * 60 : val2;
      time2Hours = Math.max(1, Math.round(mins2 / 60));
      raw = raw.slice(match2[0].length).trim();
    }
  }

  return {
    isTracking: Boolean(time1Mins),
    initialMins: time1Mins || 0,
    intervalHours: time2Hours || 4,
    cleanMessage: raw
  };
}

function formatFriendlyTime(totalMins) {
  if (totalMins < 60) return `${totalMins} minuto${totalMins === 1 ? '' : 's'}`;
  const hrs = Math.floor(totalMins / 60);
  const mins = totalMins % 60;
  if (mins === 0) return `${hrs} hora${hrs === 1 ? '' : 's'}`;
  return `${hrs} h ${mins} min`;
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
  const settings = db.getGroupSettings(groupJid) || {};

  if (settings.admin_only_bot === 1 && !senderIsAdmin) {
    return { success: false, handled: true };
  }

  // ================= 1. MENÚS GRUPALES ================= //
  if (cmd === '.menu' || cmd === '.menuadmins') {
    const mode = settings.group_mode || 'general';
    if (mode === 'freefire' && cmd === '.menu') return await sendFreeFireMenu(sock, groupJid, msg);
    if (mode === 'ventas' && cmd === '.menu') return await sendVentasMenu(sock, groupJid, msg);

    const menuGeneral = `» 👋🏻 𝖻𝗂𝖾𝗇𝗏𝖾𝗇𝗂𝖽𝗈 𝖺𝗅 menu principal 𝖽𝖾 🫧🧽Admins 𝐤𝐞𝐥pix 𝐬𝐭𝐨𝐫𝐞🧽🫧

╭┈┈⊰ 🪼 𝗣𝗥𝗜𝗡𝗖𝗜𝗣𝗔𝗟 🪼
┊ 🪼 *.menu*
┊ 🐙 *.menuadmins*
┊ 🦀 *.menuventas*
┊ 🫧 *.menufreefire*
┊ 🧽 *.horario*
┊ 🌟 *.s* (Crear Sticker)
╰┈┈┈┈┈┈┈┈┈⊰

╭┈┈⊰ 📢 𝗖𝗢𝗠𝗨𝗡𝗜𝗖𝗔𝗗𝗢𝗦 📢
┊ 📌 *.n <aviso>* (Aviso rápido)
┊ ⏰ *.n 5 min 4h <aviso>* (Comunicador con seguimiento)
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

  if (cmd === '.menufreefire') return await sendFreeFireMenu(sock, groupJid, msg);
  if (cmd === '.menuventas') return await sendVentasMenu(sock, groupJid, msg);

  if (cmd === '.setmodo') {
    if (!senderIsAdmin) {
      await sock.sendMessage(groupJid, { text: '❌ Solo los administradores pueden cambiar el modo del grupo.' }, { quoted: msg });
      return { success: false, handled: true };
    }
    const targetMode = subCmd;
    if (!['general', 'ventas', 'freefire'].includes(targetMode)) {
      await sock.sendMessage(groupJid, { text: '❌ Modos válidos: *.setmodo general*, *.setmodo ventas*, *.setmodo freefire*' }, { quoted: msg });
      return { success: false, handled: true };
    }
    db.setGroupSetting(groupJid, user.username, 'group_mode', targetMode);
    await sock.sendMessage(groupJid, { text: `✅ *Modo del grupo cambiado a [${targetMode.toUpperCase()}]*` }, { quoted: msg });
    return { success: true, handled: true };
  }

  // ================= 2. COMUNICADOR INTELIGENTE (.n) ================= //
  if (cmd === '.n') {
    if (!senderIsAdmin) {
      await sock.sendMessage(groupJid, { text: '❌ Solo los administradores pueden enviar comunicados.' }, { quoted: msg });
      return { success: false, handled: true };
    }

    const { isTracking, initialMins, intervalHours, cleanMessage } = parseNoticeArgs(text);

    if (!cleanMessage) {
      await sock.sendMessage(groupJid, {
        text: '❌ Escribe el aviso a notificar.\n\nEjemplos:\n• Aviso simple: *.n Mañana abrimos temprano*\n• Con seguimiento: *.n 5 min 4h Por favor confirmen de enterados*'
      }, { quoted: msg });
      return { success: false, handled: true };
    }

    try {
      const meta = await sock.groupMetadata(groupJid);
      const allParticipants = meta.participants.map(p => p.id);

      if (isTracking) {
        const tiempoTexto = formatFriendlyTime(initialMins);
        const noticeBody = `╭┈┈⊰ 📢 *AVISO DE ADMINISTRACIÓN* 📢
┊
┊ ${cleanMessage}
┊
╰┈┈┈┈┈┈┈┈┈⊰

📌 *CONFIRMACIÓN DE LECTURA OBLIGATORIA*
👉 Para confirmar, *reacciona con cualquier emoji* a este mensaje.
⏳ *Plazo para confirmar:* Tienes *${tiempoTexto}*.
⚠️ *Aviso del sistema:* Quienes no confirmen recibirán recordatorios automáticos por mensaje privado cada ${intervalHours} horas.`;

        const sentMsg = await sock.sendMessage(groupJid, { text: noticeBody, mentions: allParticipants });

        const deadlineDate = new Date(Date.now() + (initialMins * 60 * 1000));
        const deadlineISO = deadlineDate.toISOString().replace('T', ' ').substring(0, 19);

        db.createNotice({
          username: user.username,
          group_jid: groupJid,
          group_name: meta.subject || 'Grupo',
          message_id: sentMsg.key.id,
          sender_jid: senderJid,
          text: cleanMessage,
          deadline_at: deadlineISO,
          reminder_interval_hours: intervalHours
        });
      } else {
        const quickNotice = `╭┈┈⊰ 📢 *AVISO DE ADMINISTRACIÓN* 📢
┊
┊ ${cleanMessage}
┊
╰┈┈┈┈┈┈┈┈┈⊰`;
        await sock.sendMessage(groupJid, { text: quickNotice, mentions: allParticipants });
      }

      return { success: true, handled: true };
    } catch (e) {
      await sock.sendMessage(groupJid, { text: `❌ Error al enviar comunicado: ${e.message}` }, { quoted: msg });
      return { success: false, handled: true };
    }
  }

  // ================= 3. TAGALL (.todos) ================= //
  if (cmd === '.todos') {
    if (!senderIsAdmin) {
      await sock.sendMessage(groupJid, { text: '❌ Solo administradores pueden usar .todos' }, { quoted: msg });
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

  // ================= 5. HORARIO ================= //
  if (cmd === '.horario') {
    if (!settings.schedule_text) {
      await sock.sendMessage(groupJid, { text: 'ℹ️ No hay horario configurado. Configura uno con: *.sethorario <texto>*' }, { quoted: msg });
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
    await sock.sendMessage(groupJid, { text: '✅ *Horario guardado con éxito.*' }, { quoted: msg });
    return { success: true, handled: true };
  }

  // ================= 6. ACTIVAR / DESACTIVAR (.on / .off) ================= //
  if (cmd === '.on' || cmd === '.off') {
    if (!senderIsAdmin) {
      await sock.sendMessage(groupJid, { text: '❌ Solo administradores pueden cambiar los ajustes.' }, { quoted: msg });
      return { success: false, handled: true };
    }
    const enable = (cmd === '.on') ? 1 : 0;
    const estadoStr = enable ? 'ACTIVADO 🟢' : 'DESACTIVADO 🔴';

    if (subCmd === 'antilink') {
      db.setGroupSetting(groupJid, user.username, 'antilink', enable);
      await sock.sendMessage(groupJid, { text: `🛡️ *Anti-Link ${estadoStr}* (Expulsión automática activa)` }, { quoted: msg });
      return { success: true, handled: true };
    }

    if (subCmd === 'welcome')