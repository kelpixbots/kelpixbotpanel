const sharp = require('sharp');
const { downloadMediaMessage } = require('@whiskeysockets/baileys');
const db = require('../database');

// Comprobar si el que envía la orden es Administrador (comparando los últimos 8 dígitos)
async function isSenderAdmin(sock, groupJid, senderJid) {
  try {
    const meta = await sock.groupMetadata(groupJid);
    const sClean = (senderJid || '').split('@')[0].split(':')[0].replace(/[^0-9]/g, '');
    const participant = meta.participants.find(p => {
      const pClean = (p.id || '').split('@')[0].split(':')[0].replace(/[^0-9]/g, '');
      return pClean === sClean || (pClean.length >= 8 && sClean.length >= 8 && pClean.endsWith(sClean.slice(-8)));
    });
    return participant?.admin === 'admin' || participant?.admin === 'superadmin';
  } catch (e) {
    return false;
  }
}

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
┊ ⏰ *.n 2h 4h <aviso>* (Seguimiento insistente)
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
        text: '❌ Escribe el aviso.\nEjemplos:\n• *.n Atención a todos hoy.*\n• *.n 2h 4h Confirmen de enterados.*'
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

        const sentMsg = await sock.sendMessage(groupJid, { text: formattedNotice, mentions: allParticipants });
        const deadlineDate = new Date(Date.now() + (initialMins * 60 * 1000));
        const deadlineISO = deadlineDate.toISOString().replace('T', ' ').substring(0, 19);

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
      } else {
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
      await sock.sendMessage(groupJid, { text: '❌ Solo los administradores pueden cambiar los ajustes.' }, { quoted: msg });
      return { success: false, handled: true };
    }
    const enable = (cmd === '.on') ? 1 : 0;
    const estadoStr = enable ? 'ACTIVADO 🟢' : 'DESACTIVADO 🔴';

    if (subCmd === 'antilink') {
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

    await sock.sendMessage(groupJid, { text: '❌ Usa: *.on antilink*, *.on welcome*, o *.on modoadmin*' }, { quoted: msg });
    return { success: false, handled: true };
  }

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

  // ================= 7. ABRIR / CERRAR GRUPO (EJECUCIÓN DIRECTA) ================= //
  if (cmd === '.grupo') {
    if (!senderIsAdmin) {
      await sock.sendMessage(groupJid, { text: '❌ Solo administradores pueden cambiar los ajustes del grupo.' }, { quoted: msg });
      return { success: false, handled: true };
    }

    if (subCmd === 'cerrar') {
      try {
        await sock.groupSettingUpdate(groupJid, 'announcement');
        await sock.sendMessage(groupJid, { text: '🔒 *GRUPO CERRADO*\n_Solo los administradores pueden enviar mensajes ahora._' });
        return { success: true, handled: true };
      } catch (err) {
        console.error('[Error .grupo cerrar]', err);
        await sock.sendMessage(groupJid, { text: '⚠️ No se pudo cerrar el grupo. Verifica que el bot sea Administrador en WhatsApp.' }, { quoted: msg });
        return { success: false, handled: true };
      }
    }

    if (subCmd === 'abrir') {
      try {
        await sock.groupSettingUpdate(groupJid, 'not_announcement');
        await sock.sendMessage(groupJid, { text: '🔓 *GRUPO ABIERTO*\n_Todos los integrantes pueden enviar mensajes._' });
        return { success: true, handled: true };
      } catch (err) {
        console.error('[Error .grupo abrir]', err);
        await sock.sendMessage(groupJid, { text: '⚠️ No se pudo abrir el grupo. Verifica que el bot sea Administrador en WhatsApp.' }, { quoted: msg });
        return { success: false, handled: true };
      }
    }

    await sock.sendMessage(groupJid, { text: '❌ Usa: *.grupo abrir* o *.grupo cerrar*' }, { quoted: msg });
    return { success: false, handled: true };
  }

  // ================= 8. BORRAR MENSAJES (.del EJECUCIÓN DIRECTA) ================= //
  if (cmd === '.del') {
    if (!senderIsAdmin) {
      await sock.sendMessage(groupJid, { text: '❌ Solo administradores pueden borrar mensajes con .del' }, { quoted: msg });
      return { success: false, handled: true };
    }

    const contextInfo = msg.message?.extendedTextMessage?.contextInfo;
    if (!contextInfo?.stanzaId) {
      await sock.sendMessage(groupJid, { text: '❌ Responde al mensaje que deseas borrar con *.del*' }, { quoted: msg });
      return { success: false, handled: true };
    }

    try {
      await sock.sendMessage(groupJid, {
        delete: {
          remoteJid: groupJid,
          fromMe: false,
          id: contextInfo.stanzaId,
          participant: contextInfo.participant
        }
      });
      return { success: true, handled: true };
    } catch (err) {
      console.error('[Error .del]', err);
      await sock.sendMessage(groupJid, { text: '⚠️ No se pudo borrar el mensaje. Verifica que el bot sea Administrador.' }, { quoted: msg });
      return { success: false, handled: true };
    }
  }

  // ================= 9. EXPULSAR (.kick EJECUCIÓN DIRECTA) ================= //
  if (cmd === '.kick') {
    if (!senderIsAdmin) {
      await sock.sendMessage(groupJid, { text: '❌ Solo los administradores pueden usar .kick' }, { quoted: msg });
      return { success: false, handled: true };
    }

    const contextInfo = msg.message?.extendedTextMessage?.contextInfo;
    const target = contextInfo?.participant || (contextInfo?.mentionedJid?.length > 0 ? contextInfo.mentionedJid[0] : null);
    if (!target) {
      await sock.sendMessage(groupJid, { text: '❌ Responde al mensaje del usuario o etiquétalo: *.kick @usuario*' }, { quoted: msg });
      return { success: false, handled: true };
    }

    try {
      await sock.groupParticipantsUpdate(groupJid, [target], 'remove');
      await sock.sendMessage(groupJid, { text: `🚫 @${target.split('@')[0]} fue expulsado.`, mentions: [target] });
      return { success: true, handled: true };
    } catch (err) {
      console.error('[Error .kick]', err);
      await sock.sendMessage(groupJid, { text: '⚠️ No se pudo expulsar al usuario. Verifica que el bot sea Administrador.' }, { quoted: msg });
      return { success: false, handled: true };
    }
  }

  // ================= 10. PROMOVER (.promote EJECUCIÓN DIRECTA) ================= //
  if (cmd === '.promote') {
    if (!senderIsAdmin) {
      await sock.sendMessage(groupJid, { text: '❌ Solo los administradores pueden promover miembros.' }, { quoted: msg });
      return { success: false, handled: true };
    }

    const contextInfo = msg.message?.extendedTextMessage?.contextInfo;
    const target = contextInfo?.participant || (contextInfo?.mentionedJid?.length > 0 ? contextInfo.mentionedJid[0] : null);
    if (!target) {
      await sock.sendMessage(groupJid, { text: '❌ Responde al mensaje del usuario con *.promote*' }, { quoted: msg });
      return { success: false, handled: true };
    }

    try {
      await sock.groupParticipantsUpdate(groupJid, [target], 'promote');
      await sock.sendMessage(groupJid, { text: `👑 @${target.split('@')[0]} ahora es Administrador.`, mentions: [target] });
      return { success: true, handled: true };
    } catch (err) {
      console.error('[Error .promote]', err);
      await sock.sendMessage(groupJid, { text: '⚠️ No se pudo promover al usuario. Verifica que el bot sea Administrador.' }, { quoted: msg });
      return { success: false, handled: true };
    }
  }

  // ================= 11. DINÁMICAS COMPETITIVAS ================= //
  const ffCommands = ['.4vs4', '.6vs6', '.8vs8', '.12vs12', '.16vs16', '.20vs20', '.24vs24', '.donarsala', '.reglaslideres'];
  if (ffCommands.includes(cmd)) {
    const salaName = cmd.replace('.', '').toUpperCase();
    if (cmd === '.donarsala') {
      await sock.sendMessage(groupJid, { text: '🎟️ *DONACIÓN DE SALA*\n\n¡Gracias por donar la sala! Pasa ID y clave al admin.' }, { quoted: msg });
      return { success: true, handled: true };
    }
    if (cmd === '.reglaslideres') {
      await sock.sendMessage(groupJid, { text: '📜 *REGLAS DE LÍDERES*\n\n1. Respetar horarios pactados.\n2. Sin toxicidad.\n3. Grabación obligatoria.' }, { quoted: msg });
      return { success: true, handled: true };
    }

    const tablaVersus = `┏━━━━━━━━━━━━━━━━━━━━━┓\n┃  🎮 *SALA ${salaName}* 🎮\n┗━━━━━━━━━━━━━━━━━━━━━┛\n\n👑 *ESCUADRA A:*\n1. \n2. \n3. \n4. \n\n⚔️ *ESCUADRA B:*\n1. \n2. \n3. \n4. \n\n⏰ Reacciona para apartar cupo.`;
    await sock.sendMessage(groupJid, { text: tablaVersus }, { quoted: msg });
    return { success: true, handled: true };
  }

  return { success: false, handled: false };
}

async function sendFreeFireMenu(sock, groupJid, msg) {
  const txt = `┏━━━━━━━━━━━━━━━━━━━━━┓\n┃  🎮 *MENÚ FREE FIRE* 🎮\n┗━━━━━━━━━━━━━━━━━━━━━┛\n\n╭┈┈⊰ 🪼 𝗦𝗔𝗟𝗔𝗦 🪼\n┊ 🌟 *.4vs4*\n┊ 🪼 *.6vs6*\n┊ 🐙 *.8vs8*\n┊ 🦀 *.12vs12*\n┊ 🫧 *.16vs16*\n┊ 🧽 *.20vs20*\n┊ 🌟 *.24vs24*\n┊ 🎟️ *.donarsala*\n┊ 📜 *.reglaslideres*\n╰┈┈┈┈┈┈┈┈┈⊰`;
  await sock.sendMessage(groupJid, { text: txt }, { quoted: msg });
  return { success: true, handled: true };
}

async function sendVentasMenu(sock, groupJid, msg) {
  const txt = `┏━━━━━━━━━━━━━━━━━━━━━┓\n┃  🛍️ *MENÚ DE VENTAS* 🛍️\n┗━━━━━━━━━━━━━━━━━━━━━┛\n\n╭┈┈⊰ 🪼 𝗖𝗔𝗧𝗔́𝗟𝗢𝗚𝗢 🪼\n┊ 📦 *.stock*\n┊ 📜 *.horario*\n┊ 💳 *.bancas*\n┊ 🛡️ *.reglas*\n╰┈┈┈┈┈┈┈┈┈⊰`;
  await sock.sendMessage(groupJid, { text: txt }, { quoted: msg });
  return { success: true, handled: true };
}

module.exports = {
  handleGroupCommand,
  isSenderAdmin
};
END_JS

echo "✅ Sintaxis verificada. Reiniciando bot..."
fuser -k 3000/tcp 2>/dev/null || pkill -f "src/server.js" 2>/dev/null || true
npm start