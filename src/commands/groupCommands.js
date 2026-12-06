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
