// Escudo protector contra caídas inesperadas de red en Node.js
process.on('uncaughtException', (err) => {
  console.error('🛡️ [Error protegido - Servidor sigue vivo]:', err.message);
});
process.on('unhandledRejection', (reason) => {
  console.error('🛡️ [Reintento de WhatsApp protegido - Servidor sigue vivo]:', reason?.message || reason);
});

// Escudo protector contra caídas inesperadas de red en Node.js
process.on('uncaughtException', (err) => {
  console.error('🛡️ [Error protegido - Servidor sigue vivo]:', err.message);
});
process.on('unhandledRejection', (reason) => {
  console.error('🛡️ [Reintento de WhatsApp protegido - Servidor sigue vivo]:', reason?.message || reason);
});

require('dotenv').config();
const express = require('express');
const http = require('http');
const { Server } = require('socket.io');
const path = require('path');
const db = require('./database');
const botManager = require('./botManager');
const scheduler = require('./scheduler');\nconst masterOrchestrator = require('./masterOrchestrator');

const app = express();
const server = http.createServer(app);
const io = new Server(server, { cors: { origin: '*' } });

botManager.setIO(io);

const PORT = process.env.PORT || 3000;
const ADMIN_PASSWORD = process.env.ADMIN_PASSWORD || 'admin123';

app.use(express.json());
app.use(express.urlencoded({ extended: true }));
app.use(express.static(path.join(__dirname, '..', 'public')));
app.use('/uploads', express.static(path.join(__dirname, '..', 'uploads')));

const adminAuth = (req, res, next) => {
  const authHeader = req.headers['authorization'];
  const token = authHeader && authHeader.startsWith('Bearer ') ? authHeader.slice(7) : null;
  const pass = req.headers['x-admin-password'] || token || req.query.admin_pass;
  
  if (pass === ADMIN_PASSWORD) return next();
  return res.status(401).json({ error: 'Acceso denegado: Contraseña incorrecta' });
};

app.post('/api/admin/login', (req, res) => {
  const { password } = req.body;
  if (password === ADMIN_PASSWORD) {
    return res.json({ success: true, token: password });
  }
  return res.status(401).json({ error: 'Contraseña incorrecta' });
});

app.get('/api/admin/users', adminAuth, (req, res) => {
  const users = db.getAllUsers().map(user => {
    const liveSession = botManager.getSessionStatus(user.username);
    return {
      ...user,
      live_status: liveSession.status,
      uptime: liveSession.uptime
    };
  });
  res.json({ users });
});

app.post('/api/admin/users', adminAuth, (req, res) => {
  const { username, phone, max_slots } = req.body;
  if (!username || !phone) {
    return res.status(400).json({ error: 'Usuario y teléfono obligatorios' });
  }

  const cleanPhone = phone.replace(/[^0-9]/g, '');
  if (cleanPhone.length < 10 || cleanPhone.length > 15) {
    return res.status(400).json({ error: 'Teléfono con lada (10 a 15 dígitos)' });
  }

  try {
    const existing = db.getUser(username.toLowerCase().trim());
    if (existing) {
      return res.status(400).json({ error: 'Usuario ya registrado' });
    }
    const newUser = db.createUser(username, cleanPhone, max_slots ? parseInt(max_slots, 10) : 100);
    return res.json({ success: true, user: newUser });
  } catch (err) {
    return res.status(500).json({ error: err.message });
  }
});

app.patch('/api/admin/users/:username/status', adminAuth, async (req, res) => {
  const { username } = req.params;
  const { status } = req.body;

  if (!['active', 'suspended'].includes(status)) {
    return res.status(400).json({ error: 'Estatus inválido' });
  }

  db.updateUserStatus(username, status);
  if (status === 'suspended') {
    await botManager.logoutSession(username);
  }
  res.json({ success: true, username, status });
});

// Endpoint para activar/desactivar paquetes por usuario
app.patch('/api/admin/users/:username/modules', adminAuth, (req, res) => {
  const { username } = req.params;
  const { mod_diffusion, mod_ai_sales, mod_group_admin } = req.body;

  db.updateUserModules(username, { mod_diffusion, mod_ai_sales, mod_group_admin });
  botManager.emitUserMetrics(username);
  res.json({ success: true, username, modules: { mod_diffusion, mod_ai_sales, mod_group_admin } });
});

app.delete('/api/admin/users/:username', adminAuth, async (req, res) => {
  const { username } = req.params;
  await botManager.logoutSession(username);
  db.deleteUser(username);
  res.json({ success: true, message: `Usuario ${username} eliminado` });
});

app.post('/api/client/login', (req, res) => {
  const { username, phone } = req.body;
  if (!username || !phone) {
    return res.status(400).json({ error: 'Ingrese usuario y teléfono' });
  }

  const cleanUser = username.trim().toLowerCase();
  const cleanPhone = phone.replace(/[^0-9]/g, '');

  const user = db.getUser(cleanUser);
  if (!user) {
    return res.status(404).json({ error: 'Usuario no registrado' });
  }

  if (user.phone !== cleanPhone) {
    return res.status(401).json({ error: 'El número no coincide con el registrado' });
  }

  if (user.status !== 'active') {
    return res.status(403).json({ error: 'Cuenta suspendida' });
  }

  const live = botManager.getSessionStatus(cleanUser);

  res.json({
    success: true,
    user: {
      username: user.username,
      phone: user.phone,
      max_slots: user.max_slots
    },
    sessionStatus: live.status
  });
});

app.post('/api/client/request-pairing', async (req, res) => {
  const { username, phone } = req.body;
  const cleanUser = username.trim().toLowerCase();
  const cleanPhone = phone.replace(/[^0-9]/g, '');

  const user = db.getUser(cleanUser);
  if (!user || user.phone !== cleanPhone || user.status !== 'active') {
    return res.status(403).json({ error: 'Acceso no autorizado' });
  }

  try {
    const result = await botManager.startSession(cleanUser, true);
    return res.json(result);
  } catch (err) {
    return res.status(500).json({ error: err.message });
  }
});

app.post('/api/client/logout', async (req, res) => {
  const { username } = req.body;
  if (!username) return res.status(400).json({ error: 'Falta username' });
  await botManager.logoutSession(username);
  res.json({ success: true });
});

app.get('/api/client/metrics/:username', (req, res) => {
  const { username } = req.params;
  const user = db.getUser(username);
  if (!user) return res.status(404).json({ error: 'Usuario no encontrado' });

  const metrics = db.getMetrics(username) || { total_sent: 0, total_failed: 0 };
  const slots = db.getUserSlots(username);
  const activeSlots = slots.filter(s => s.active === 1).length;
  const liveSession = botManager.getSessionStatus(username);

  res.json({
    username: user.username,
    status: liveSession.status,
    uptime: liveSession.uptime,
    total_sent: metrics.total_sent,
    total_failed: metrics.total_failed,
    active_slots: activeSlots,
    max_slots: user.max_slots
  });
});

io.on('connection', (socket) => {
  socket.on('join_user', (username) => {
    if (username) {
      socket.join(`user_${username.toLowerCase()}`);
      botManager.emitUserMetrics(username.toLowerCase());
    }
  });
});

server.listen(PORT, () => {
  console.log(`===============================================`);
  console.log(`🚀 BOT MAESTRO iniciado en http://localhost:${PORT}`);
  console.log(`🛡️ Panel de Admin: http://localhost:${PORT}/admin.html`);
  console.log(`===============================================`);
  botManager.initAllActiveSessions();
  scheduler.init(botManager);\n  masterOrchestrator.init(botManager);
});
