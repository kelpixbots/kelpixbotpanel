const os = require('os');
const db = require('./database');

function formatDuration(sec) {
  const d = Math.floor(sec / 86400);
  const h = Math.floor((sec % 86400) / 3600);
  const m = Math.floor((sec % 3600) / 60);
  return `${d > 0 ? d + 'd ' : ''}${h}h ${m}m`;
}

class MasterOrchestrator {
  constructor() {
    this.botManager = null;
    this.watchdogTimer = null;
  }

  init(botManagerInstance) {
    this.botManager = botManagerInstance;
    console.log('👑 [Bot Maestro] Orquestador Ejecutivo y Watchdog iniciado.');
    
    // Auto-Healing Watchdog cada 3 minutos
    this.watchdogTimer = setInterval(() => this.runAutoHealing(), 180000);
  }

  // 1. Auto-Healing: Rescata sesiones congeladas o caídas silenciosas
  async runAutoHealing() {
    try {
      const users = db.getAllUsers();
      for (const u of users) {
        if (u.status === 'active') {
          const session = this.botManager.sessions.get(u.username);
          // Si el usuario debería estar conectado pero no lo está
          if (!session || session.status !== 'connected') {
            console.log(`🩺 [Watchdog Auto-Healing] Inspeccionando sesión de: ${u.username}...`);
            this.botManager.startSession(u.username, false).catch(() => {});
          }
        }
      }
    } catch (err) {
      console.error('[Watchdog Error]', err.message);
    }
  }

  // 2. Manejador de Comandos Ejecutivos (#)
  async handleMasterCommand(sock, msg, text, botManager) {
    const remoteJid = msg.key.remoteJid;
    const parts = text.trim().split(/\s+/);
    const cmd = parts[0].toLowerCase();
    const arg1 = parts[1] ? parts[1].toLowerCase().trim() : '';
    const arg2 = parts[2] ? parts[2].trim() : '';

    const reply = async (t) => {
      await sock.sendMessage(remoteJid, { text: t }, { quoted: msg });
      try {
        await sock.sendMessage(remoteJid, { react: { text: '✅', key: msg.key } });
      } catch (e) {}
    };

    const replyError = async (reason, sugg) => {
      await sock.sendMessage(remoteJid, {
        text: `❌ *ERROR DE COMANDO MAESTRO*\n\n⚠️ *Razón:* ${reason}\n💡 *Sugerencia:* ${sugg}`
      }, { quoted: msg });
      try {
        await sock.sendMessage(remoteJid, { react: { text: '❌', key: msg.key } });
      } catch (e) {}
    };

    // #status / #sistema
    if (cmd === '#status' || cmd === '#sistema') {
      const users = db.getAllUsers();
      const connectedCount = botManager.getConnectedSessionsCount();
      const totalUsers = users.length;
      const suspendedCount = users.filter(u => u.status === 'suspended').length;
      const offlineCount = Math.max(0, totalUsers - connectedCount - suspendedCount);

      const mem = process.memoryUsage();
      const ramUsedMB = Math.round(mem.rss / 1048576);
      const ramTotalGB = (os.totalmem() / 1073741824).toFixed(1);
      const ramPercent = ((mem.rss / os.totalmem()) * 100).toFixed(1);

      let totalSent = 0;
      let totalFailed = 0;
      users.forEach(u => {
        totalSent += (u.total_sent || 0);
        totalFailed += (u.total_failed || 0);
      });

      const slots = db.getDueSlots();
      const uptimeStr = formatDuration(process.uptime());

      const statusMsg = `👑 *PANEL EJECUTIVO · BOT MAESTRO*
━━━━━━━━━━━━━━━━━━━━━
🤖 *Estado de Clientes:*
• Total registrados: *${totalUsers}*
• 🟢 Conectados: *${connectedCount}*
• 🔴 Desconectados: *${offlineCount}*
• ⛔ Suspendidos: *${suspendedCount}*

💾 *Salud del Servidor (VPS):*
• RAM en uso: *${ramUsedMB} MB* / ${ramTotalGB} GB (${ramPercent}%)
• Uptime del sistema: *${uptimeStr}*
• Plataforma: *${os.platform()} (${os.arch()})*

📊 *Métricas Globales Acumuladas:*
• 📨 Mensajes enviados: *${totalSent}*
• ❌ Mensajes fallidos: *${totalFailed}*
• 🎯 Slots programados: *${slots.length}*

━━━━━━━━━━━━━━━━━━━━━
› *#bots* (Ver lista de clientes)
› *#reiniciar <usuario>*
› *#crear <usuario> <teléfono>*
› *#suspender <usuario>*
› *#avisar <mensaje a todos>*`;

      return await reply(statusMsg);
    }

    // #bots / #lista
    if (cmd === '#bots' || cmd === '#lista') {
      const users = db.getAllUsers();
      if (users.length === 0) return reply('ℹ️ No hay clientes registrados en la plataforma.');

      let listMsg = `👑 *LISTADO GENERAL DE BOTS (${users.length})*\n━━━━━━━━━━━━━━━━━━━━━\n`;
      users.forEach((u, i) => {
        const live = botManager.getSessionStatus(u.username);
        const icon = u.status === 'suspended' ? '⛔' : (live.status === 'connected' ? '🟢' : '🔴');
        const stStr = u.status === 'suspended' ? 'SUSPENDIDO' : (live.status === 'connected' ? 'EN LÍNEA' : 'OFFLINE');
        listMsg += `\n*${i + 1}. ${u.username}* (${icon} ${stStr})\n`;
        listMsg += `   📱 +${u.phone} | Slots: ${u.max_slots}\n`;
        listMsg += `   📦 Difusión: ${u.mod_diffusion ? '✓' : '✗'} | IA: ${u.mod_ai_sales ? '✓' : '✗'} | Grupos: ${u.mod_group_admin ? '✓' : '✗'}\n`;
      });
      listMsg += `\n━━━━━━━━━━━━━━━━━━━━━\n› Usa *#reiniciar <usuario>* para forzar reconexión.`;
      return await reply(listMsg);
    }

    // #reiniciar <usuario>
    if (cmd === '#reiniciar' || cmd === '#reboot') {
      if (!arg1) return replyError('Falta especificar el usuario.', 'Ejemplo: *#reiniciar clandestino*');
      const u = db.getUser(arg1);
      if (!u) return replyError(`El usuario "${arg1}" no existe.`, 'Revisa la lista con *#bots*');

      await reply(`⏳ *Reiniciando sesión de ${arg1}...*`);
      await botManager.logoutSession(arg1).catch(() => {});
      setTimeout(async () => {
        await botManager.startSession(arg1, false).catch(() => {});
        const status = botManager.getSessionStatus(arg1);
        await reply(`✅ *Sesión de ${arg1} reiniciada.* Estado actual: *${status.status.toUpperCase()}*`);
      }, 3000);
      return;
    }

    // #crear <usuario> <telefono> [slots]
    if (cmd === '#crear') {
      if (!arg1 || !arg2) {
        return replyError('Faltan datos de registro.', 'Usa: *#crear <usuario> <teléfono_con_lada>*\nEjemplo: *#crear maria 5218184718269*');
      }
      const cleanPhone = arg2.replace(/[^0-9]/g, '');
      if (cleanPhone.length < 10) return replyError('Número de teléfono inválido.', 'Debe incluir código de país (ej. 521...).');

      const existing = db.getUser(arg1);
      if (existing) return replyError(`El usuario "${arg1}" ya existe.`, 'Elige otro nombre único.');

      const maxSlots = parts[3] ? parseInt(parts[3], 10) : 100;
      db.createUser(arg1, cleanPhone, maxSlots);
      return await reply(`✅ *Cliente creado exitosamente:*\n\n👤 *Usuario:* ${arg1}\n📱 *Teléfono:* +${cleanPhone}\n🎯 *Slots:* ${maxSlots}\n\nEl cliente ya puede entrar al link a vincular.`);
    }

    // #suspender <usuario>
    if (cmd === '#suspender') {
      if (!arg1) return replyError('Falta el usuario.', 'Ejemplo: *#suspender juan*');
      const u = db.getUser(arg1);
      if (!u) return replyError(`El usuario "${arg1}" no existe.`, 'Revisa la lista con *#bots*');

      db.updateUserStatus(arg1, 'suspended');
      await botManager.logoutSession(arg1).catch(() => {});
      return await reply(`⛔ *Cliente "${arg1}" SUSPENDIDO.*\nSu sesión de WhatsApp ha sido cerrada y no podrá operar.`);
    }

    // #activar <usuario>
    if (cmd === '#activar') {
      if (!arg1) return replyError('Falta el usuario.', 'Ejemplo: *#activar juan*');
      const u = db.getUser(arg1);
      if (!u) return replyError(`El usuario "${arg1}" no existe.`, 'Revisa la lista con *#bots*');

      db.updateUserStatus(arg1, 'active');
      botManager.startSession(arg1, false).catch(() => {});
      return await reply(`🟢 *Cliente "${arg1}" REACTIVADO.*\nSus módulos y sesión están habilitados.`);
    }

    // #avisar <mensaje> (Broadcast a todos los clientes registrados)
    if (cmd === '#avisar' || cmd === '#comunicado') {
      const broadcastMsg = parts.slice(1).join(' ').trim();
      if (!broadcastMsg) return replyError('Falta el texto del aviso.', 'Ejemplo: *#avisar Mantenimiento en 1 hora.*');

      const users = db.getAllUsers().filter(u => u.status === 'active');
      await reply(`📢 *Enviando aviso ejecutivo a ${users.length} clientes...*`);

      let sentCount = 0;
      for (const u of users) {
        const clientJid = u.phone.replace(/[^0-9]/g, '') + '@s.whatsapp.net';
        const formattedNotice = `👑 *AVISO OFICIAL DE ADMINISTRACIÓN*\n\n${broadcastMsg}\n\n_Equipo de soporte Bot Maestro_`;
        try {
          await sock.sendMessage(clientJid, { text: formattedNotice });
          sentCount++;
        } catch (e) {}
      }
      return await reply(`✅ *Aviso entregado exitosamente a ${sentCount}/${users.length} clientes.*`);
    }

    return replyError(`El comando maestro "${cmd}" no existe.`, 'Escribe *#status* para ver las opciones disponibles.');
  }
}

module.exports = new MasterOrchestrator();
