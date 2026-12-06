const os = require('os');
const db = require('../database');
const { handleBroadcastCommand } = require('./broadcastCommands');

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
   *.iniciar 1* (enciende la difusión automática 24/7)`;
    await sock.sendMessage(remoteJid, { text: guiaTxt }, { quoted: msg });
    return { success: true };
  }

  // Si no es un comando base, pasarlo a broadcastCommands
  return await handleBroadcastCommand(sock, msg, cleanText, sessionData);
}

module.exports = { handleCommand, formatUptime };
