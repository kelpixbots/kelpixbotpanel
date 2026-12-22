const sharp = require('sharp');
const { downloadMediaMessage } = require('@whiskeysockets/baileys');
const db = require('../database');

function getCleanPhone(jid) {
  if (!jid) return '';
  let clean = jid.split('@')[0].split(':')[0].replace(/[^0-9]/g, '');
  if (clean.startsWith('521') && clean.length === 13) clean = '52' + clean.slice(3);
  return clean;
}

function getTarget(m) {
  const c = m.message?.extendedTextMessage?.contextInfo;
  return c?.participant || (c?.mentionedJid?.length ? c.mentionedJid[0] : null);
}

async function isSenderAdmin(sock, gId, sId) {
  try {
    const meta = await sock.groupMetadata(gId);
    const sPhone = getCleanPhone(sId);
    return meta.participants.some(p => {
      const isAdmin = p.admin === 'admin' || p.admin === 'superadmin';
      if (!isAdmin) return false;
      const pPhone = getCleanPhone(p.id);
      return p.id === sId || (pPhone && sPhone && (pPhone === sPhone || pPhone.endsWith(sPhone.slice(-8)) || sPhone.endsWith(pPhone.slice(-8))));
    });
  } catch { return false; }
}

function parseNotice(text) {
  let raw = text.replace(/^\.n\s+/i, '').trim();
  const rx = /^(\d+)\s*(m|min|mins|minutos?|h|hrs?|horas?)\b\s*/i;
  let m1 = raw.match(rx), t1 = null, t2 = 4;
  if (m1) {
    t1 = m1[2].toLowerCase().startsWith('h') ? parseInt(m1[1], 10) * 60 : parseInt(m1[1], 10);
    raw = raw.slice(m1[0].length).trim();
    let m2 = raw.match(rx);
    if (m2) {
      const v2 = m2[2].toLowerCase().startsWith('h') ? parseInt(m2[1], 10) * 60 : parseInt(m2[1], 10);
      t2 = Math.max(1, Math.round(v2 / 60));
      raw = raw.slice(m2[0].length).trim();
    }
  }
  return { isTracking: Boolean(t1), initialMins: t1 || 0, intervalHours: t2, msg: raw };
}

async function handleGroupCommand(sock, msg, text, groupJid, senderJid, user, isOwner) {
  const parts = text.trim().split(/\s+/), cmd = parts[0].toLowerCase(), sub = (parts[1] || '').toLowerCase();
  if (user.mod_group_admin !== 1) return { success: false, handled: true };

  const admin = (await isSenderAdmin(sock, groupJid, senderJid)) || isOwner;
  const cfg = db.getGroupSettings(groupJid) || {};
  const reply = async (t, mentions = [], success = true) => {
    await sock.sendMessage(groupJid, { text: t, mentions }, { quoted: msg });
    return { success, handled: true };
  };

  // 1. Activar / Desactivar el bot en el grupo (.onbot iniciar / apagar)
  if (cmd === '.onbot' || cmd === '.bot') {
    if (!admin) return reply('❌ Solo administradores pueden activar o apagar el bot en este grupo.', [], false);
    if (sub === 'iniciar' || sub === 'on') {
      db.setGroupSetting(groupJid, user.username, 'bot_enabled', 1);
      return reply('🤖 *BOT MAESTRO ACTIVADO EN ESTE GRUPO 🟢*\n\nAhora responderá a los comandos y avisos. Escribe *.menu* para comenzar.');
    }
    if (sub === 'apagar' || sub === 'off') {
      db.setGroupSetting(groupJid, user.username, 'bot_enabled', 0);
      return reply('⏸️ *BOT MAESTRO DESACTIVADO EN ESTE GRUPO 🔴*\n\nEl bot permanecerá en silencio hasta que un admin use *.onbot iniciar*.');
    }
    return reply('❌ Usa: *.onbot iniciar* o *.onbot apagar*.', [], false);
  }

  // Si no está activado con .onbot iniciar, permanecer en silencio
  if (cfg.bot_enabled !== 1) return { success: false, handled: false };
  if (cfg.admin_only_bot === 1 && !admin) return { success: false, handled: true };

  // 2. Cancelar recordatorios activos (.cancelarn / .n parar)
  if (cmd === '.cancelarn' || cmd === '.detenern' || cmd === '.pararn' || (cmd === '.n' && ['parar', 'cancelar', 'detener'].includes(sub))) {
    if (!admin) return reply('❌ Solo administradores pueden detener los recordatorios.', [], false);
    const qId = msg.message?.extendedTextMessage?.contextInfo?.stanzaId;
    let res = qId ? db.cancelNoticeByMessageId(qId) : null;
    if (!res || res.changes === 0) res = db.cancelActiveNotices(groupJid);
    if (res && res.changes > 0) {
      return reply('🛑 *RECORDATORIOS DETENIDOS*\n\nSe cancelaron los recordatorios para este comunicado. El bot ya no insistirá ni volverá a etiquetar a nadie.');
    } else {
      return reply('ℹ️ No hay ningún comunicado activo con recordatorios pendientes en este grupo.', [], false);
    }
  }

  // 3. Dinámica .top
  if (cmd === '.top') {
    try {
      const meta = await sock.groupMetadata(groupJid);
      const botClean = sock.user.id.split('@')[0].split(':')[0];
      const valid = meta.participants.filter(p => !p.id.includes(botClean));
      if (valid.length < 5) return reply('❌ El grupo debe tener al menos 5 integrantes para armar un top.', [], false);

      const shuffled = [...valid].sort(() => 0.5 - Math.random());
      const selected = shuffled.slice(0, 5);
      const medals = ['🥇', '🥈', '🥉', '🎖️', '🎖️'];
      const customTitle = parts.slice(1).join(' ').trim() || 'TOP 5 DEL GRUPO';

      let topMsg = '╭┈┈⊰ 🏆 *' + customTitle.toUpperCase() + '* 🏆\n';
      selected.forEach((p, i) => { topMsg += '┊ ' + medals[i] + ' @' + p.id.split('@')[0] + '\n'; });
      topMsg += '╰┈┈┈┈┈┈┈┈┈⊰';
      return await reply(topMsg, selected.map(p => p.id));
    } catch (e) {
      return reply('❌ Error al generar top: ' + e.message, [], false);
    }
  }

  // 4. Menús
  if (cmd === '.menu' || cmd === '.menuadmins') {
    const mode = cfg.group_mode || 'general';
    if (mode === 'freefire' && cmd === '.menu') return reply('┏━━━━━━━━━━━━━━━━━━━━━┓\n┃  🎮 *MENÚ FREE FIRE* 🎮\n┗━━━━━━━━━━━━━━━━━━━━━┛\n\n╭┈┈⊰ 🪼 𝗦𝗔𝗟𝗔𝗦 🪼\n┊ 🌟 *.4vs4* · 🪼 *.6vs6* · 🐙 *.8vs8* · 🦀 *.12vs12*\n┊ 🫧 *.16vs16* · 🧽 *.20vs20* · 🌟 *.24vs24*\n┊ 🎟️ *.donarsala* · 📜 *.reglaslideres*\n╰┈┈┈┈┈┈┈┈┈⊰');
    if (mode === 'ventas' && cmd === '.menu') return reply('┏━━━━━━━━━━━━━━━━━━━━━┓\n┃  🛍️ *MENÚ DE VENTAS* 🛍️\n┗━━━━━━━━━━━━━━━━━━━━━┛\n\n╭┈┈⊰ 🪼 𝗖𝗔𝗧𝗔́𝗟𝗢𝗚𝗢 🪼\n┊ 📦 *.stock* · 📜 *.horario* · 💳 *.bancas*\n╰┈┈┈┈┈┈┈┈┈⊰');
    return reply('» 👋🏻 𝖻𝗂𝖾𝗇𝗏𝖾𝗇𝗂𝖽𝗈 𝖺𝗅 menu principal 𝖽𝖾 🫧🧽Admins 𝐤𝐞𝐥pix 𝐬𝐭𝐨𝐫𝐞🧽🫧\n\n╭┈┈⊰ 🪼 𝗣𝗥𝗜𝗡𝗖𝗜𝗣𝗔𝗟 🪼\n┊ 🪼 *.menu* · 🐙 *.menuadmins* · 🦀 *.menuventas* · 🫧 *.menufreefire*\n┊ 🧽 *.horario* · 🏆 *.top* · 🌟 *.s* (Sticker)\n╰┈┈┈┈┈┈┈┈┈⊰\n╭┈┈⊰ 📢 𝗖𝗢𝗠𝗨𝗡𝗜𝗖𝗔𝗗𝗢𝗦 📢\n┊ 📌 *.n <aviso>*\n┊ ⏰ *.n 5 min 4h <aviso>* (Con seguimiento)\n┊ 🛑 *.cancelarn* (Frenar recordatorios)\n┊ 👥 *.todos* (Mención general)\n╰┈┈┈┈┈┈┈┈┈⊰\n╭┈┈⊰ ⚙️ 𝗠𝗢𝗗𝗘𝗥𝗔𝗖𝗜𝗢́𝗡 ⚙️\n┊ 🛡️ *.on/.off antilink* · 👋🏻 *.on/.off welcome* · 🔒 *.on/.off modoadmin*\n┊ 🚫 *.kick* · 👑 *.promote* · 🗑️ *.del* · 🚪 *.grupo abrir/cerrar*\n┊ ⏰ *.sethorario <texto>* · 💬 *.setwelcome <texto>* · 🏷️ *.setmodo <general|ventas|freefire>*\n┊ ⏸️ *.onbot apagar* (Silenciar bot en este grupo)\n╰┈┈┈┈┈┈┈┈┈⊰');
  }
  if (cmd === '.menufreefire') return reply('🎮 Salas: *.4vs4*, *.6vs6*, *.8vs8*, *.12vs12*, *.16vs16*, *.20vs20*, *.24vs24*, *.donarsala*, *.reglaslideres*');
  if (cmd === '.menuventas') return reply('🛍️ Ventas: *.stock*, *.horario*, *.bancas*, *.reglas*');

  if (cmd === '.setmodo') {
    if (!admin) return reply('❌ Solo administradores.', [], false);
    if (!['general', 'ventas', 'freefire'].includes(sub)) return reply('❌ Modos válidos: general, ventas, freefire.', [], false);
    db.setGroupSetting(groupJid, user.username, 'group_mode', sub);
    return reply('✅ Modo cambiado a [' + sub.toUpperCase() + '].');
  }

  // 5. Comunicador .n con formato limpio y pie neutro
  if (cmd === '.n') {
    if (!admin) return reply('❌ Solo administradores.', [], false);
    const { isTracking, initialMins, intervalHours, msg: cMsg } = parseNotice(text);
    if (!cMsg) return reply('❌ Escribe el aviso. Ej: *.n Mañana abrimos* o *.n 5 min 4h Confirmen de enterados*', [], false);
    const meta = await sock.groupMetadata(groupJid);
    const all = meta.participants.map(p => p.id);

    if (isTracking) {
      const tTxt = initialMins < 60 ? (initialMins + ' minutos') : (Math.floor(initialMins/60) + ' hora(s)');
      const body = '╭┈┈⊰ 📢 *AVISO DE ADMINISTRACIÓN* 📢\n┊\n┊ ' + cMsg + '\n┊\n╰┈┈┈┈┈┈┈┈┈⊰\n\n📌 *CONFIRMACIÓN DE LECTURA OBLIGATORIA*\n👉 Para confirmar, *reacciona con cualquier emoji* a este mensaje.\n⏳ *Plazo para confirmar:* Tienes *' + tTxt + '*.\n⚠️ *Aviso:* Quienes no confirmen recibirán recordatorios automáticos hasta registrar su confirmación.';
      const sent = await sock.sendMessage(groupJid, { text: body, mentions: all });
      const dead = new Date(Date.now() + (initialMins * 60000)).toISOString().replace('T', ' ').substring(0, 19);
      db.createNotice({ username: user.username, group_jid: groupJid, group_name: meta.subject || 'Grupo', message_id: sent.key.id, sender_jid: senderJid, text: cMsg, deadline_at: dead, reminder_interval_hours: intervalHours });
    } else {
      await sock.sendMessage(groupJid, { text: '╭┈┈⊰ 📢 *AVISO DE ADMINISTRACIÓN* 📢\n┊\n┊ ' + cMsg + '\n┊\n╰┈┈┈┈┈┈┈┈┈⊰', mentions: all });
    }
    return { success: true, handled: true };
  }

  // Tagall .todos
  if (cmd === '.todos') {
    if (!admin) return reply('❌ Solo administradores.', [], false);
    const meta = await sock.groupMetadata(groupJid);
    const all = meta.participants.map(p => p.id);
    let list = '╭┈┈⊰ 📢 *CONVOCATORIA GENERAL (' + all.length + ')* 📢\n';
    meta.participants.forEach(p => { list += '┊ 👤 @' + p.id.split('@')[0] + '\n'; });
    list += '╰┈┈┈┈┈┈┈┈┈⊰';
    await sock.sendMessage(groupJid, { text: list, mentions: all });
    return { success: true, handled: true };
  }

  // Stickers .s
  if (cmd === '.s' || cmd === '.sticker') {
    let tMsg = msg.message?.imageMessage ? msg : null;
    const q = msg.message?.extendedTextMessage?.contextInfo?.quotedMessage?.imageMessage;
    if (q) tMsg = { message: { imageMessage: q } };
    if (!tMsg) return reply('❌ Envía o responde a una foto con *.s*', [], false);
    try {
      const buf = await downloadMediaMessage(tMsg, 'buffer', {}, { reuploadRequest: sock.updateMediaMessage });
      const st = await sharp(buf).resize(512, 512, { fit: 'contain', background: { r: 0, g: 0, b: 0, alpha: 0 } }).webp({ quality: 80 }).toBuffer();
      await sock.sendMessage(groupJid, { sticker: st }, { quoted: msg });
      return { success: true, handled: true };
    } catch (e) { return reply('❌ Error sticker: ' + e.message, [], false); }
  }

  // Horario
  if (cmd === '.horario') {
    if (!cfg.schedule_text) return reply('ℹ️ No hay horario configurado. Usa: *.sethorario <texto>*', [], false);
    return reply('┏━━━━━━━━━━━━━━━━━━━━━┓\n┃  ⏰ *HORARIO DEL GRUPO* ⏰\n┗━━━━━━━━━━━━━━━━━━━━━┛\n\n' + cfg.schedule_text);
  }
  if (cmd === '.sethorario') {
    if (!admin) return reply('❌ Solo administradores.', [], false);
    const c = parts.slice(1).join(' ').trim();
    if (!c) return reply('❌ Escribe el horario. Ej: *.sethorario Abierto 9 AM a 10 PM*', [], false);
    db.setGroupSetting(groupJid, user.username, 'schedule_text', c);
    return reply('✅ Horario guardado con éxito.');
  }

  // On / Off
  if (cmd === '.on' || cmd === '.off') {
    if (!admin) return reply('❌ Solo administradores.', [], false);
    const val = cmd === '.on' ? 1 : 0;
    const tag = val ? 'ACTIVADO 🟢' : 'DESACTIVADO 🔴';
    if (sub === 'antilink') { db.setGroupSetting(groupJid, user.username, 'antilink', val); return reply('🛡️ Anti-Link ' + tag); }
    if (sub === 'welcome') { db.setGroupSetting(groupJid, user.username, 'welcome', val); return reply('👋🏻 Bienvenida ' + tag); }
    if (sub === 'modoadmin') { db.setGroupSetting(groupJid, user.username, 'admin_only_bot', val); return reply('🔒 Modo Solo Admins ' + tag); }
    return reply('❌ Usa: *.on antilink*, *.on welcome*, o *.on modoadmin*', [], false);
  }

  if (cmd === '.setwelcome') {
    if (!admin) return reply('❌ Solo administradores.', [], false);
    const w = parts.slice(1).join(' ').trim();
    if (!w) return reply('❌ Ej: *.setwelcome ¡Hola @user, bienvenido!*', [], false);
    db.setGroupSetting(groupJid, user.username, 'welcome_text', w);
    return reply('✅ Bienvenida guardada.');
  }

  // Moderación Directa
  if (cmd === '.grupo') {
    if (!admin) return reply('❌ Solo administradores.', [], false);
    try {
      if (sub === 'cerrar') { await sock.groupSettingUpdate(groupJid, 'announcement'); return reply('🔒 *GRUPO CERRADO*'); }
      if (sub === 'abrir') { await sock.groupSettingUpdate(groupJid, 'not_announcement'); return reply('🔓 *GRUPO ABIERTO*'); }
      return reply('❌ Usa: *.grupo abrir* o *.grupo cerrar*', [], false);
    } catch (e) { return reply('⚠️ Error WhatsApp: ' + e.message, [], false); }
  }

  if (cmd === '.del') {
    if (!admin) return reply('❌ Solo administradores.', [], false);
    const ctx = msg.message?.extendedTextMessage?.contextInfo;
    if (!ctx?.stanzaId) return reply('❌ Responde al mensaje a borrar con *.del*', [], false);
    try {
      await sock.sendMessage(groupJid, { delete: { remoteJid: groupJid, fromMe: false, id: ctx.stanzaId, participant: ctx.participant } });
      return { success: true, handled: true };
    } catch (e) { return reply('⚠️ Error al borrar: ' + e.message, [], false); }
  }

  if (cmd === '.kick') {
    if (!admin) return reply('❌ Solo administradores.', [], false);
    const target = getTarget(msg);
    if (!target) return reply('❌ Responde al mensaje o etiqueta con: *.kick @usuario*', [], false);
    try {
      await sock.groupParticipantsUpdate(groupJid, [target], 'remove');
      await sock.sendMessage(groupJid, { text: '🚫 @' + target.split('@')[0] + ' fue expulsado.', mentions: [target] });
      return { success: true, handled: true };
    } catch (e) { return reply('⚠️ Error al expulsar: ' + e.message, [], false); }
  }

  if (cmd === '.promote') {
    if (!admin) return reply('❌ Solo administradores.', [], false);
    const target = getTarget(msg);
    if (!target) return reply('❌ Responde al mensaje o etiqueta con: *.promote @usuario*', [], false);
    try {
      await sock.groupParticipantsUpdate(groupJid, [target], 'promote');
      await sock.sendMessage(groupJid, { text: '👑 @' + target.split('@')[0] + ' promovido a Admin.', mentions: [target] });
      return { success: true, handled: true };
    } catch (e) { return reply('⚠️ Error al promover: ' + e.message, [], false); }
  }

  // Free Fire
  const ff = ['.4vs4', '.6vs6', '.8vs8', '.12vs12', '.16vs16', '.20vs20', '.24vs24', '.donarsala', '.reglaslideres'];
  if (ff.includes(cmd)) {
    if (cmd === '.donarsala') return reply('🎟️ ¡Gracias por donar la sala! Pasa ID y clave al admin.');
    if (cmd === '.reglaslideres') return reply('📜 *REGLAS:* Puntualidad, sin toxicidad, grabación si se pide.');
    const s = cmd.slice(1).toUpperCase();
    return reply('┏━━━━━━━━━━━━━━━━━━━━━┓\n┃  🎮 *SALA ' + s + '* 🎮\n┗━━━━━━━━━━━━━━━━━━━━━┛\n\n👑 *ESCUADRA A:*\n1. \n2. \n3. \n4. \n\n⚔️ *ESCUADRA B:*\n1. \n2. \n3. \n4. \n\n⏰ Reacciona para cupo.');
  }

  return { success: false, handled: false };
}

module.exports = { handleGroupCommand, isSenderAdmin };
