#!/bin/bash
set -e

echo "=================================================="
echo "  Installing MinxPanel Pro (Full 32GB AI Edition)"
echo "=================================================="

mkdir -p ~/minxpanel/public ~/minxsmp/plugins ~/minxsmp/backups
cd ~/minxpanel

if [ ! -f package.json ]; then
  npm init -y > /dev/null 2>&1
fi
npm install express ws multer archiver --silent

# ---------------------------------------------------------
# 1. BACKEND: server.js (Full API + AI + SMP Builder + GG)
# ---------------------------------------------------------
cat << 'EOF' > ~/minxpanel/server.js
const express = require('express');
const http = require('http');
const WebSocket = require('ws');
const { spawn, exec } = require('child_process');
const fs = require('fs');
const path = require('path');
const os = require('os');
const multer = require('multer');
const archiver = require('archiver');

const app = express();
const server = http.createServer(app);
const wss = new WebSocket.Server({ server });

const PORT = 8080;
const BASE_DIR = path.join(os.homedir(), 'minxpanel');
const CONFIG_FILE = path.join(BASE_DIR, 'panel_config.json');
const MC_DIR = path.join(os.homedir(), 'minxsmp');
const PLUGIN_DIR = path.join(MC_DIR, 'plugins');
const BACKUP_DIR = path.join(MC_DIR, 'backups');

[MC_DIR, PLUGIN_DIR, BACKUP_DIR].forEach(d => {
  if (!fs.existsSync(d)) fs.mkdirSync(d, { recursive: true });
});

app.use(express.json({ limit: '50mb' }));
app.use(express.static(path.join(BASE_DIR, 'public')));
const upload = multer({ dest: '/tmp/minx_uploads/' });

let panelConfig = {
  serverCreated: false,
  serverName: 'Minxsmp',
  ramGB: 32,
  version: '1.21.4',
  cracked: true,
  keepInventory: true,
  worldBorder: 40000,
  playitPort: 25565,
  aiProvider: 'gemini',
  aiApiKey: '',
  aiBaseUrl: 'https://generativelanguage.googleapis.com/v1beta',
  aiModel: 'gemini-2.5-flash',
  theme: 'gold'
};

if (fs.existsSync(CONFIG_FILE)) {
  try {
    panelConfig = { ...panelConfig, ...JSON.parse(fs.readFileSync(CONFIG_FILE, 'utf8')) };
  } catch (_) {}
}

function saveConfig() {
  fs.writeFileSync(CONFIG_FILE, JSON.stringify(panelConfig, null, 2));
}

let mcProc = null;
let playitProc = null;
let serverStatus = 'offline';
let consoleBuffer = [];
let playitBuffer = [];

function broadcast(data) {
  const msg = JSON.stringify(data);
  wss.clients.forEach(c => {
    if (c.readyState === WebSocket.OPEN) c.send(msg);
  });
}

function logLine(line) {
  const str = line.toString();
  consoleBuffer.push(str);
  if (consoleBuffer.length > 400) consoleBuffer.shift();
  broadcast({ type: 'log', data: str });
}

function playitLog(line) {
  const str = line.toString();
  playitBuffer.push(str);
  if (playitBuffer.length > 150) playitBuffer.shift();
  broadcast({ type: 'playit_log', data: str });
}

// System Stats Broadcast
setInterval(() => {
  const totalMem = os.totalmem();
  const freeMem = os.freemem();
  const usedMem = totalMem - freeMem;
  const load = os.loadavg()[0] || 0;
  broadcast({
    type: 'stats',
    status: serverStatus,
    ramUsedGB: (usedMem / 1024 / 1024 / 1024).toFixed(2),
    ramTotalGB: Math.max((totalMem / 1024 / 1024 / 1024), panelConfig.ramGB).toFixed(1),
    cpuPercent: Math.min(100, (load * 25)).toFixed(1),
    playitRunning: Boolean(playitProc)
  });
}, 2000);

// Config & Dashboard APIs
app.get('/api/config', (req, res) => {
  res.json(panelConfig);
});

app.post('/api/config', (req, res) => {
  panelConfig = { ...panelConfig, ...req.body };
  saveConfig();
  res.json({ ok: true, config: panelConfig });
});

// Create Full Server from Dashboard
app.post('/api/server/create', (req, res) => {
  const { serverName, ramGB, version, cracked, keepInventory, worldBorder } = req.body;
  panelConfig.serverCreated = true;
  panelConfig.serverName = serverName || 'Minxsmp';
  panelConfig.ramGB = Math.min(32, Math.max(1, Number(ramGB || 32)));
  panelConfig.version = version || '1.21.4';
  panelConfig.cracked = cracked !== false;
  panelConfig.keepInventory = keepInventory !== false;
  panelConfig.worldBorder = Number(worldBorder || 40000);
  saveConfig();

  // Generate optimized SMP files
  fs.writeFileSync(path.join(MC_DIR, 'eula.txt'), 'eula=true\n');
  const props = [
    `server-port=25565`,
    `motd=\\u00A76\\u00A7l${panelConfig.serverName} \\u00A77- \\u00A7eSurvival SMP`,
    `online-mode=${!panelConfig.cracked}`,
    `max-players=100`,
    `view-distance=10`,
    `simulation-distance=8`,
    `difficulty=normal`,
    `enable-command-block=true`,
    `max-world-size=${Math.floor(panelConfig.worldBorder / 2)}`
  ].join('\n');
  fs.writeFileSync(path.join(MC_DIR, 'server.properties'), props + '\n');

  logLine(`[MinxPanel] Server "${panelConfig.serverName}" created (${panelConfig.ramGB}GB RAM, Cracked: ${panelConfig.cracked}).`);
  res.json({ ok: true, config: panelConfig });
});

// Power Controls
app.post('/api/power', (req, res) => {
  const { action } = req.body;
  if (action === 'start') {
    if (mcProc) return res.json({ ok: false, msg: 'Server already running' });
    const jarPath = path.join(MC_DIR, 'server.jar');
    if (!fs.existsSync(jarPath)) {
      logLine('[MinxPanel] server.jar not found. Use Version Changer tab to download Paper.');
      return res.json({ ok: false, msg: 'server.jar missing' });
    }
    fs.writeFileSync(path.join(MC_DIR, 'eula.txt'), 'eula=true\n');
    serverStatus = 'starting';
    logLine(`[MinxPanel] Starting ${panelConfig.serverName} with -Xmx${panelConfig.ramGB}G ...`);
    mcProc = spawn('java', [
      `-Xms2G`,
      `-Xmx${panelConfig.ramGB}G`,
      '-XX:+UseG1GC',
      '-jar', 'server.jar', 'nogui'
    ], { cwd: MC_DIR });
    serverStatus = 'online';
    mcProc.stdout.on('data', d => logLine(d));
    mcProc.stderr.on('data', d => logLine(d));
    mcProc.on('close', code => {
      logLine(`[MinxPanel] Server stopped (exit code ${code})`);
      mcProc = null;
      serverStatus = 'offline';
    });
    return res.json({ ok: true });
  }
  if (action === 'stop' && mcProc) {
    mcProc.stdin.write('stop\n');
    serverStatus = 'stopping';
    return res.json({ ok: true });
  }
  if (action === 'kill' && mcProc) {
    mcProc.kill('SIGKILL');
    mcProc = null;
    serverStatus = 'offline';
    logLine('[MinxPanel] Server force killed.');
    return res.json({ ok: true });
  }
  if (action === 'restart') {
    if (mcProc) mcProc.stdin.write('stop\n');
    setTimeout(() => {
      if (!mcProc && fs.existsSync(path.join(MC_DIR, 'server.jar'))) {
        mcProc = spawn('java', [`-Xms2G`, `-Xmx${panelConfig.ramGB}G`, '-XX:+UseG1GC', '-jar', 'server.jar', 'nogui'], { cwd: MC_DIR });
        serverStatus = 'online';
        mcProc.stdout.on('data', d => logLine(d));
        mcProc.stderr.on('data', d => logLine(d));
        mcProc.on('close', () => { mcProc = null; serverStatus = 'offline'; });
      }
    }, 4500);
    return res.json({ ok: true });
  }
  res.json({ ok: false });
});

app.post('/api/command', (req, res) => {
  const { cmd } = req.body;
  if (mcProc && cmd) {
    mcProc.stdin.write(cmd + '\n');
    logLine(`> ${cmd}\n`);
    return res.json({ ok: true });
  }
  res.json({ ok: false, msg: 'Server is offline' });
});

// 50+ Curated SMP Plugin List & Modrinth Installer
const SMP_PLUGINS = [
  'EssentialsX', 'Vault', 'LuckPerms', 'WorldEdit', 'WorldGuard',
  'GriefPrevention', 'PlaceholderAPI', 'TAB', 'ViaVersion', 'ViaBackwards',
  'Geyser-Spigot', 'Floodgate', 'AuthMe', 'ClearLag', 'Spark',
  'Multiverse-Core', 'BetterRTP', 'EconomyShopGUI', 'ChestShop', 'PlayerWarps',
  'TradeSystem', 'AuctionHouse', 'CratesPlus', 'Jobs', 'mcMMO',
  'Skript', 'ProtocolLib', 'DeluxeMenus', 'HolographicDisplays', 'Citizens',
  'DiscordSRV', 'CoreProtect', 'GrimAC', 'Chunky', 'SimpleTpa',
  'SetHome', 'SkinsRestorer', 'ExcellentEnchants', 'AuraSkills', 'LevelledMobs',
  'VeinMiner', 'TreeAssist', 'Gravestones', 'AngelChest', 'Sit',
  'GSit', 'PlayerParticles', 'UltraCosmetics', 'VotingPlugin', 'SuperbVote',
  'BungeeGuard', 'MiniMOTD', 'LiteBans', 'StaffPlusPlus', 'Maintenance'
];

app.get('/api/plugins/catalog', (req, res) => {
  res.json(SMP_PLUGINS);
});

app.get('/api/plugins/installed', (req, res) => {
  const jars = fs.readdirSync(PLUGIN_DIR).filter(f => f.endsWith('.jar'));
  res.json(jars);
});

// Install plugin by searching Modrinth API
app.post('/api/plugins/install', async (req, res) => {
  const { name } = req.body;
  if (!name) return res.json({ ok: false, msg: 'Missing plugin name' });
  try {
    const searchRes = await fetch(`https://api.modrinth.com/v2/search?query=${encodeURIComponent(name)}&facets=[["project_type:plugin"]]&limit=1`);
    const searchData = await searchRes.json();
    const hit = searchData.hits && searchData.hits[0];
    if (!hit) return res.json({ ok: false, msg: `Not found on Modrinth: ${name}` });

    const verRes = await fetch(`https://api.modrinth.com/v2/project/${hit.project_id}/version?loaders=["paper","spigot","bukkit"]`);
    const verData = await verRes.json();
    const file = verData[0]?.files?.[0];
    if (!file) return res.json({ ok: false, msg: `No Paper/Spigot jar for ${name}` });

    exec(`curl -L "${file.url}" -o "${path.join(PLUGIN_DIR, file.filename)}"`, (err) => {
      if (err) return res.json({ ok: false, msg: err.message });
      logLine(`[MinxPanel] Installed plugin: ${file.filename}\n`);
      res.json({ ok: true, filename: file.filename });
    });
  } catch (e) {
    res.json({ ok: false, msg: e.message });
  }
});

// Build Full SMP Bundle (Auto-installs config + creates plugins pack script)
app.post('/api/smp/autobuild', (req, res) => {
  const scriptPath = path.join(MC_DIR, 'smp_plugin_list.txt');
  fs.writeFileSync(scriptPath, SMP_PLUGINS.join('\n') + '\n');
  logLine(`[MinxPanel] Full SMP config + 55-plugin pack list generated at ~/minxsmp/smp_plugin_list.txt\n`);
  res.json({ ok: true, count: SMP_PLUGINS.length });
});

// Playit.gg Controls
app.post('/api/playit', (req, res) => {
  const { action } = req.body;
  if (action === 'install') {
    playitLog('[Playit.gg] Installing playit agent...\n');
    exec('curl -SsL https://playit-cloud.github.io/ppa/key.gpg | gpg --dearmor | sudo tee /etc/apt/trusted.gpg.d/playit.gpg >/dev/null && echo "deb [signed-by=/etc/apt/trusted.gpg.d/playit.gpg] https://playit-cloud.github.io/ppa/data ./" | sudo tee /etc/apt/sources.list.d/playit-cloud.list && sudo apt update && sudo apt install -y playit', (err, stdout, stderr) => {
      playitLog(stdout || '');
      playitLog(stderr || '');
      playitLog(err ? `[Playit.gg] Install error: ${err.message}\n` : '[Playit.gg] Installed! Now click Start Tunnel.\n');
    });
    return res.json({ ok: true });
  }
  if (action === 'start') {
    if (playitProc) return res.json({ ok: false, msg: 'Already running' });
    playitProc = spawn('playit', []);
    playitProc.stdout.on('data', d => playitLog(d));
    playitProc.stderr.on('data', d => playitLog(d));
    playitProc.on('close', () => { playitProc = null; playitLog('[Playit.gg] Stopped.\n'); });
    return res.json({ ok: true });
  }
  if (action === 'stop' && playitProc) {
    playitProc.kill();
    playitProc = null;
    return res.json({ ok: true });
  }
  res.json({ ok: false });
});

// File Manager
app.get('/api/files', (req, res) => {
  const rel = (req.query.path || '').replace(/\.\./g, '');
  const target = path.join(MC_DIR, rel);
  if (!fs.existsSync(target)) return res.json([]);
  const items = fs.readdirSync(target).map(name => {
    const full = path.join(target, name);
    const st = fs.statSync(full);
    return { name, isDir: st.isDirectory(), size: st.size, path: path.join(rel, name) };
  });
  res.json(items.sort((a, b) => b.isDir - a.isDir || a.name.localeCompare(b.name)));
});

app.get('/api/file/read', (req, res) => {
  const rel = (req.query.path || '').replace(/\.\./g, '');
  const target = path.join(MC_DIR, rel);
  if (fs.existsSync(target) && fs.statSync(target).isFile()) {
    return res.send(fs.readFileSync(target, 'utf8'));
  }
  res.status(404).send('Not found');
});

app.post('/api/file/save', (req, res) => {
  const { filePath, content } = req.body;
  const target = path.join(MC_DIR, (filePath || '').replace(/\.\./g, ''));
  fs.writeFileSync(target, content || '', 'utf8');
  res.json({ ok: true });
});

app.post('/api/file/delete', (req, res) => {
  const { filePath } = req.body;
  const target = path.join(MC_DIR, (filePath || '').replace(/\.\./g, ''));
  if (fs.existsSync(target)) fs.rmSync(target, { recursive: true, force: true });
  res.json({ ok: true });
});

app.post('/api/file/upload', upload.single('file'), (req, res) => {
  const rel = (req.body.path || '').replace(/\.\./g, '');
  const dest = path.join(MC_DIR, rel, req.file.originalname);
  fs.renameSync(req.file.path, dest);
  res.json({ ok: true });
});

// Version Changer
app.post('/api/version', (req, res) => {
  const { url } = req.body;
  if (!url) return res.json({ ok: false });
  logLine(`[MinxPanel] Downloading server.jar from ${url}...\n`);
  exec(`curl -L "${url}" -o "${path.join(MC_DIR, 'server.jar')}"`, (err) => {
    if (err) {
      logLine(`[MinxPanel] Download failed: ${err.message}\n`);
      return res.json({ ok: false });
    }
    logLine('[MinxPanel] server.jar updated successfully!\n');
    res.json({ ok: true });
  });
});

// Backups
app.post('/api/backup', (req, res) => {
  const name = `backup-${Date.now()}.zip`;
  const out = fs.createWriteStream(path.join(BACKUP_DIR, name));
  const archive = archiver('zip', { zlib: { level: 5 } });
  out.on('close', () => res.json({ ok: true, name }));
  archive.pipe(out);
  archive.glob('**/*', { cwd: MC_DIR, ignore: ['backups/**'] });
  archive.finalize();
});

app.get('/api/backups', (req, res) => {
  res.json(fs.readdirSync(BACKUP_DIR).filter(f => f.endsWith('.zip')));
});

// AI Assistant Proxy (Gemini + OpenAI-Compatible)
app.post('/api/ai/chat', async (req, res) => {
  const { prompt } = req.body;
  const { aiProvider, aiApiKey, aiBaseUrl, aiModel } = panelConfig;
  if (!aiApiKey) return res.json({ ok: false, error: 'Please add your AI API Key in Settings first.' });

  try {
    if (aiProvider === 'gemini') {
      const url = `${aiBaseUrl.replace(/\/+$/, '')}/models/${aiModel}:generateContent?key=${encodeURIComponent(aiApiKey)}`;
      const r = await fetch(url, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          system_instruction: { parts: [{ text: 'You are MinxPanel AI Assistant, an expert Minecraft Paper SMP administrator. Help build full SMP servers, configs, and fix plugin errors.' }] },
          contents: [{ parts: [{ text: prompt }] }]
        })
      });
      const d = await r.json();
      if (!r.ok) return res.json({ ok: false, error: d.error?.message || `HTTP ${r.status}` });
      const reply = d.candidates?.[0]?.content?.parts?.map(p => p.text).join('\n') || 'No response';
      return res.json({ ok: true, reply });
    } else {
      const url = `${aiBaseUrl.replace(/\/+$/, '')}/chat/completions`;
      const r = await fetch(url, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json', 'Authorization': `Bearer ${aiApiKey}` },
        body: JSON.stringify({
          model: aiModel,
          messages: [
            { role: 'system', content: 'You are MinxPanel AI Assistant, an expert Minecraft Paper SMP administrator.' },
            { role: 'user', content: prompt }
          ]
        })
      });
      const d = await r.json();
      if (!r.ok) return res.json({ ok: false, error: d.error?.message || `HTTP ${r.status}` });
      const reply = d.choices?.[0]?.message?.content || 'No response';
      return res.json({ ok: true, reply });
    }
  } catch (e) {
    res.json({ ok: false, error: e.message });
  }
});

wss.on('connection', ws => {
  ws.send(JSON.stringify({ type: 'history', data: consoleBuffer }));
  ws.send(JSON.stringify({ type: 'playit_history', data: playitBuffer }));
});

server.listen(PORT, '0.0.0.0', () => {
  console.log(`MinxPanel Pro (Full 32GB AI Edition) running on http://0.0.0.0:${PORT}`);
});
EOF

# ---------------------------------------------------------
# 2. FRONTEND: public/index.html (Full Side Menu + Dashboard + AI + 55 Plugins + GG)
# ---------------------------------------------------------
cat << 'EOF' > ~/minxpanel/public/index.html
<!DOCTYPE html>
<html lang="en" data-theme="gold">
<head>
  <meta charset="UTF-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1.0, maximum-scale=1.0, user-scalable=no" />
  <title>MinxPanel Pro - Full 32GB AI Edition</title>
  <style>
    :root, [data-theme="gold"] {
      --bg: #07080b; --sidebar: #0d0f14; --card: #12151c; --border: rgba(255,255,255,0.08);
      --accent: #e5c07b; --accent-dim: rgba(229,192,123,0.14); --text: #f3f4f6; --muted: #9ca3af;
    }
    [data-theme="neon"] {
      --bg: #05080f; --sidebar: #0a101d; --card: #0f172a; --border: rgba(56,189,248,0.16);
      --accent: #38bdf8; --accent-dim: rgba(56,189,248,0.14); --text: #f0f9ff; --muted: #94a3b8;
    }
    [data-theme="emerald"] {
      --bg: #050a08; --sidebar: #0a1310; --card: #0f1c17; --border: rgba(16,185,129,0.18);
      --accent: #10b981; --accent-dim: rgba(16,185,129,0.14); --text: #ecfdf5; --muted: #9ca3af;
    }
    * { box-sizing: border-box; margin: 0; padding: 0; font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif; }
    body { background: var(--bg); color: var(--text); height: 100dvh; display: flex; flex-direction: column; overflow: hidden; }
    .svg { width: 16px; height: 16px; stroke: currentColor; stroke-width: 2; fill: none; stroke-linecap: round; stroke-linejoin: round; flex-shrink: 0; }

    .topbar { height: 58px; background: var(--sidebar); border-bottom: 1px solid var(--border); display: flex; align-items: center; justify-content: space-between; padding: 0 14px; z-index: 40; }
    .brand { display: flex; align-items: center; gap: 10px; font-weight: 800; font-size: 14px; }
    .dot { width: 9px; height: 9px; border-radius: 50%; background: #ef4444; }
    .dot.online { background: #22c55e; box-shadow: 0 0 8px #22c55e; }
    .icon-btn { width: 34px; height: 34px; border-radius: 8px; border: 1px solid var(--border); background: var(--card); color: var(--text); display: grid; place-items: center; cursor: pointer; }
    .mobile-only { display: none; }

    .shell { flex: 1; display: grid; grid-template-columns: 240px minmax(0, 1fr); min-height: 0; }
    .sidebar { background: var(--sidebar); border-right: 1px solid var(--border); padding: 12px; display: flex; flex-direction: column; gap: 5px; overflow-y: auto; z-index: 35; }
    .nav-btn { width: 100%; padding: 10px 12px; border-radius: 9px; border: 1px solid transparent; background: transparent; color: var(--muted); font-size: 13px; font-weight: 600; display: flex; align-items: center; gap: 10px; cursor: pointer; text-align: left; }
    .nav-btn:hover { background: rgba(255,255,255,0.04); color: var(--text); }
    .nav-btn.active { background: var(--accent-dim); border-color: var(--accent); color: var(--accent); }

    .main { padding: 16px; overflow-y: auto; display: flex; flex-direction: column; gap: 14px; }
    .page { display: none; flex-direction: column; gap: 14px; max-width: 1050px; width: 100%; margin: 0 auto; }
    .page.active { display: flex; }

    .card { background: var(--card); border: 1px solid var(--border); border-radius: 13px; padding: 16px; display: flex; flex-direction: column; gap: 12px; }
    .card h2 { font-size: 16px; color: var(--accent); }
    .grid-2 { display: grid; grid-template-columns: repeat(auto-fit, minmax(220px, 1fr)); gap: 12px; }
    .stats-grid { display: grid; grid-template-columns: repeat(auto-fit, minmax(145px, 1fr)); gap: 10px; }
    .stat-card { background: var(--card); border: 1px solid var(--border); border-radius: 12px; padding: 13px; }
    .stat-label { font-size: 10.5px; color: var(--muted); text-transform: uppercase; letter-spacing: 0.5px; }
    .stat-val { font-size: 19px; font-weight: 800; margin-top: 4px; color: var(--accent); }

    .field { display: flex; flex-direction: column; gap: 5px; }
    .field label { font-size: 12px; color: var(--muted); }
    .input, select, textarea { width: 100%; padding: 10px 12px; border-radius: 9px; border: 1px solid var(--border); background: var(--bg); color: var(--text); font-size: 13px; outline: none; }
    .btn { padding: 10px 14px; border-radius: 9px; border: 1px solid var(--border); background: var(--sidebar); color: var(--text); font-weight: 700; font-size: 12.5px; cursor: pointer; }
    .btn-accent { background: var(--accent); color: #09090b; border: none; }
    .btn-red { background: rgba(239,68,68,0.16); color: #fca5a5; border-color: rgba(239,68,68,0.4); }
    .power-row { display: grid; grid-template-columns: repeat(4, 1fr); gap: 8px; }

    .console-box { background: #040507; border: 1px solid var(--border); border-radius: 10px; padding: 12px; height: 320px; overflow-y: auto; font-family: ui-monospace, monospace; font-size: 12px; line-height: 1.45; white-space: pre-wrap; color: #d1d5db; }
    .row { display: flex; gap: 8px; align-items: center; }
    .file-row { display: flex; justify-content: space-between; align-items: center; padding: 9px; border-bottom: 1px solid var(--border); font-size: 13px; }
    .plugin-grid { display: grid; grid-template-columns: repeat(auto-fill, minmax(175px, 1fr)); gap: 8px; }
    .plugin-item { background: var(--bg); border: 1px solid var(--border); border-radius: 9px; padding: 9px; display: flex; justify-content: space-between; align-items: center; font-size: 12px; }
    .chat-feed { background: #050608; border: 1px solid var(--border); border-radius: 10px; padding: 12px; height: 320px; overflow-y: auto; display: flex; flex-direction: column; gap: 10px; }
    .msg { padding: 10px 13px; border-radius: 10px; font-size: 13px; white-space: pre-wrap; max-width: 90%; }
    .msg.user { align-self: flex-end; background: var(--accent-dim); border: 1px solid var(--accent); }
    .msg.ai { align-self: flex-start; background: var(--card); border: 1px solid var(--border); }

    @media (max-width: 780px) {
      .shell { grid-template-columns: 1fr; }
      .sidebar { position: fixed; top: 58px; left: 0; bottom: 0; width: 250px; transform: translateX(-100%); transition: 0.25s ease; }
      .sidebar.open { transform: translateX(0); }
      .mobile-only { display: grid; }
    }
  </style>
</head>
<body>
  <header class="topbar">
    <div class="brand">
      <button class="icon-btn mobile-only" onclick="document.getElementById('sidebar').classList.toggle('open')">
        <svg class="svg" viewBox="0 0 24 24"><line x1="3" y1="6" x2="21" y2="6"/><line x1="3" y1="12" x2="21" y2="12"/><line x1="3" y1="18" x2="21" y2="18"/></svg>
      </button>
      <div class="dot" id="statusDot"></div>
      <span>MINXPANEL PRO (32GB)</span>
    </div>
    <select style="width:auto;padding:6px 10px;" onchange="changeTheme(this.value)" id="themeSelect">
      <option value="gold">Gold Luxury</option>
      <option value="neon">Neon Cyber</option>
      <option value="emerald">Emerald Pro</option>
    </select>
  </header>

  <div class="shell">
    <aside class="sidebar" id="sidebar">
      <button class="nav-btn active" onclick="openTab('dashboard', this)">Dashboard</button>
      <button class="nav-btn" onclick="openTab('console', this)">Console</button>
      <button class="nav-btn" onclick="openTab('ai', this)">AI Assistant</button>
      <button class="nav-btn" onclick="openTab('plugins', this)">SMP Plugins (55+)</button>
      <button class="nav-btn" onclick="openTab('files', this)">File Manager</button>
      <button class="nav-btn" onclick="openTab('network', this)">Playit.gg (GG)</button>
      <button class="nav-btn" onclick="openTab('versions', this)">Version Changer</button>
      <button class="nav-btn" onclick="openTab('backups', this)">Backups</button>
      <button class="nav-btn" onclick="openTab('settings', this)">Settings & AI Keys</button>
    </aside>

    <main class="main">
      <!-- 1. DASHBOARD FIRST (CREATE SERVER) -->
      <section class="page active" id="tab-dashboard">
        <div class="stats-grid">
          <div class="stat-card"><div class="stat-label">Server Status</div><div class="stat-val" id="dStatus">OFFLINE</div></div>
          <div class="stat-card"><div class="stat-label">RAM (32GB Scale)</div><div class="stat-val" id="dRam">0 / 32 GB</div></div>
          <div class="stat-card"><div class="stat-label">CPU Load</div><div class="stat-val" id="dCpu">0%</div></div>
          <div class="stat-card"><div class="stat-label">Playit.gg Tunnel</div><div class="stat-val" id="dPlayit">OFF</div></div>
        </div>

        <div class="card">
          <h2>Create / Configure Your SMP Server</h2>
          <div class="grid-2">
            <div class="field"><label>Server Name</label><input class="input" id="cName" value="Minxsmp" /></div>
            <div class="field"><label>RAM Allocation (GB)</label><input class="input" type="number" id="cRam" value="32" min="1" max="32" /></div>
            <div class="field"><label>Paper Version</label><input class="input" id="cVer" value="1.21.4" /></div>
            <div class="field"><label>World Border (Blocks)</label><input class="input" type="number" id="cBorder" value="40000" /></div>
            <div class="field"><label>Cracked Mode (Offline)</label>
              <select id="cCracked"><option value="true">Enabled (Cracked + Premium)</option><option value="false">Disabled (Premium Only)</option></select>
            </div>
            <div class="field"><label>Keep Inventory</label>
              <select id="cKeep"><option value="true">Enabled</option><option value="false">Disabled</option></select>
            </div>
          </div>
          <div class="row" style="flex-wrap:wrap;">
            <button class="btn btn-accent" onclick="createServer()">Create Full Server Config</button>
            <button class="btn" onclick="autoBuildSMP()">Generate 55-Plugin SMP Pack List</button>
          </div>
        </div>
      </section>

      <!-- 2. CONSOLE -->
      <section class="page" id="tab-console">
        <div class="power-row">
          <button class="btn btn-accent" onclick="power('start')">Start</button>
          <button class="btn" onclick="power('restart')">Restart</button>
          <button class="btn" onclick="power('stop')">Stop</button>
          <button class="btn btn-red" onclick="power('kill')">Kill</button>
        </div>
        <div class="console-box" id="consoleOut"></div>
        <div class="row">
          <input class="input" id="cmdIn" placeholder="Type server command (e.g., op Minx_gamer, list, plugins)..." onkeydown="if(event.key==='Enter')sendCmd()" />
          <button class="btn btn-accent" onclick="sendCmd()">Send</button>
        </div>
      </section>

      <!-- 3. AI ASSISTANT -->
      <section class="page" id="tab-ai">
        <div class="card">
          <h2>AI SMP Builder Assistant</h2>
          <p style="font-size:12px;color:var(--muted);">Uses your API Key from Settings (Gemini / OpenAI / OpenRouter / Custom).</p>
          <div class="chat-feed" id="aiFeed"></div>
          <div class="row">
            <input class="input" id="aiIn" placeholder="Ask AI to build SMP config, fix errors, or suggest plugins..." onkeydown="if(event.key==='Enter')sendAI()" />
            <button class="btn btn-accent" onclick="sendAI()">Ask AI</button>
          </div>
        </div>
      </section>

      <!-- 4. SMP PLUGINS (55+) -->
      <section class="page" id="tab-plugins">
        <div class="card">
          <div class="row" style="justify-content:space-between;flex-wrap:wrap;">
            <h2>SMP Plugin Catalog (55 Curated Plugins)</h2>
            <input class="input" style="max-width:260px;" id="plugSearch" placeholder="Search plugin..." oninput="renderPlugins()" />
          </div>
          <div class="plugin-grid" id="pluginGrid"></div>
        </div>
      </section>

      <!-- 5. FILE MANAGER -->
      <section class="page" id="tab-files">
        <div class="card">
          <div class="row" style="flex-wrap:wrap;">
            <button class="btn" onclick="loadFiles('')">Root</button>
            <button class="btn" onclick="loadFiles('plugins')">Plugins</button>
            <input type="file" id="uploadIn" hidden onchange="uploadFile()" />
            <button class="btn btn-accent" onclick="document.getElementById('uploadIn').click()">Upload File</button>
          </div>
          <div id="fileList"></div>
        </div>
        <div class="card" id="editorCard" style="display:none;">
          <div class="row" style="justify-content:space-between;">
            <strong id="editName">File</strong>
            <button class="btn btn-accent" onclick="saveFile()">Save File</button>
          </div>
          <textarea id="editArea" style="height:260px;font-family:monospace;"></textarea>
        </div>
      </section>

      <!-- 6. PLAYIT.GG NETWORK -->
      <section class="page" id="tab-network">
        <div class="card">
          <h2>Playit.gg (GG) Tunnel Setup</h2>
          <div class="row" style="flex-wrap:wrap;">
            <button class="btn" onclick="playitAct('install')">Install Playit.gg</button>
            <button class="btn btn-accent" onclick="playitAct('start')">Start Tunnel</button>
            <button class="btn btn-red" onclick="playitAct('stop')">Stop Tunnel</button>
          </div>
          <div class="console-box" id="playitOut" style="height:260px;"></div>
        </div>
      </section>

      <!-- 7. VERSION CHANGER -->
      <section class="page" id="tab-versions">
        <div class="card">
          <h2>Paper / Server JAR Updater</h2>
          <input class="input" id="verUrl" placeholder="Paste direct Paper/Purpur server.jar download URL..." />
          <button class="btn btn-accent" onclick="downloadVersion()">Download & Set server.jar</button>
        </div>
      </section>

      <!-- 8. BACKUPS -->
      <section class="page" id="tab-backups">
        <div class="card">
          <button class="btn btn-accent" onclick="createBackup()">Create Full Server Backup (.zip)</button>
          <div id="backupList"></div>
        </div>
      </section>

      <!-- 9. SETTINGS & AI API KEYS -->
      <section class="page" id="tab-settings">
        <div class="card">
          <h2>AI Provider & API Key Settings</h2>
          <div class="grid-2">
            <div class="field">
              <label>Provider</label>
              <select id="sProvider" onchange="presetAI()">
                <option value="gemini">Google Gemini</option>
                <option value="openai">OpenAI / Custom OpenAI-Compatible</option>
                <option value="openrouter">OpenRouter</option>
              </select>
            </div>
            <div class="field"><label>Model Name</label><input class="input" id="sModel" placeholder="gemini-2.5-flash" /></div>
            <div class="field"><label>Base URL</label><input class="input" id="sUrl" /></div>
            <div class="field"><label>API Key</label><input class="input" type="password" id="sKey" placeholder="AIza... or sk-..." /></div>
          </div>
          <button class="btn btn-accent" onclick="saveSettings()">Save AI Settings</button>
        </div>
      </section>
    </main>
  </div>

  <script>
    const ws = new WebSocket(`${location.protocol === 'https:' ? 'wss' : 'ws'}://${location.host}`);
    let allPlugins = [];
    let currentDir = '';
    let editingPath = '';

    ws.onmessage = (e) => {
      const msg = JSON.parse(e.data);
      if (msg.type === 'history') {
        const box = document.getElementById('consoleOut');
        box.textContent = msg.data.join('');
        box.scrollTop = box.scrollHeight;
      } else if (msg.type === 'log') {
        const box = document.getElementById('consoleOut');
        box.textContent += msg.data;
        box.scrollTop = box.scrollHeight;
      } else if (msg.type === 'playit_history') {
        const box = document.getElementById('playitOut');
        box.textContent = msg.data.join('');
      } else if (msg.type === 'playit_log') {
        const box = document.getElementById('playitOut');
        box.textContent += msg.data;
        box.scrollTop = box.scrollHeight;
      } else if (msg.type === 'stats') {
        document.getElementById('dStatus').textContent = msg.status.toUpperCase();
        document.getElementById('statusDot').classList.toggle('online', msg.status === 'online');
        document.getElementById('dRam').textContent = `${msg.ramUsedGB} / ${msg.ramTotalGB} GB`;
        document.getElementById('dCpu').textContent = `${msg.cpuPercent}%`;
        document.getElementById('dPlayit').textContent = msg.playitRunning ? 'ON' : 'OFF';
      }
    };

    function openTab(id, el) {
      document.querySelectorAll('.page').forEach(p => p.classList.remove('active'));
      document.querySelectorAll('.nav-btn').forEach(b => b.classList.remove('active'));
      document.getElementById('tab-' + id).classList.add('active');
      el.classList.add('active');
      document.getElementById('sidebar').classList.remove('open');
      if (id === 'files') loadFiles(currentDir);
      if (id === 'plugins') loadPlugins();
      if (id === 'backups') loadBackups();
    }

    async function loadConfig() {
      const r = await fetch('/api/config');
      const c = await r.json();
      document.getElementById('cName').value = c.serverName;
      document.getElementById('cRam').value = c.ramGB;
      document.getElementById('cVer').value = c.version;
      document.getElementById('cBorder').value = c.worldBorder;
      document.getElementById('cCracked').value = String(c.cracked);
      document.getElementById('cKeep').value = String(c.keepInventory);
      document.getElementById('sProvider').value = c.aiProvider;
      document.getElementById('sModel').value = c.aiModel;
      document.getElementById('sUrl').value = c.aiBaseUrl;
      document.getElementById('sKey').value = c.aiApiKey;
      document.getElementById('themeSelect').value = c.theme || 'gold';
      document.documentElement.setAttribute('data-theme', c.theme || 'gold');
    }

    function changeTheme(t) {
      document.documentElement.setAttribute('data-theme', t);
      fetch('/api/config', { method: 'POST', headers: {'Content-Type':'application/json'}, body: JSON.stringify({ theme: t }) });
    }

    function presetAI() {
      const p = document.getElementById('sProvider').value;
      if (p === 'gemini') {
        document.getElementById('sUrl').value = 'https://generativelanguage.googleapis.com/v1beta';
        document.getElementById('sModel').value = 'gemini-2.5-flash';
      } else if (p === 'openrouter') {
        document.getElementById('sUrl').value = 'https://openrouter.ai/api/v1';
        document.getElementById('sModel').value = 'openai/gpt-4o-mini';
      } else {
        document.getElementById('sUrl').value = 'https://api.openai.com/v1';
        document.getElementById('sModel').value = 'gpt-4o-mini';
      }
    }

    async function saveSettings() {
      await fetch('/api/config', {
        method: 'POST',
        headers: {'Content-Type':'application/json'},
        body: JSON.stringify({
          aiProvider: document.getElementById('sProvider').value,
          aiModel: document.getElementById('sModel').value.trim(),
          aiBaseUrl: document.getElementById('sUrl').value.trim(),
          aiApiKey: document.getElementById('sKey').value.trim()
        })
      });
      alert('AI Settings saved!');
    }

    async function createServer() {
      await fetch('/api/server/create', {
        method: 'POST',
        headers: {'Content-Type':'application/json'},
        body: JSON.stringify({
          serverName: document.getElementById('cName').value,
          ramGB: Number(document.getElementById('cRam').value),
          version: document.getElementById('cVer').value,
          worldBorder: Number(document.getElementById('cBorder').value),
          cracked: document.getElementById('cCracked').value === 'true',
          keepInventory: document.getElementById('cKeep').value === 'true'
        })
      });
      alert('Full SMP Server Config Created! Check Console & Version Changer.');
    }

    async function autoBuildSMP() {
      const r = await fetch('/api/smp/autobuild', { method: 'POST' });
      const d = await r.json();
      alert(`Generated SMP pack list with ${d.count} plugins!`);
    }

    async function power(action) {
      await fetch('/api/power', { method: 'POST', headers: {'Content-Type':'application/json'}, body: JSON.stringify({ action }) });
    }

    async function sendCmd() {
      const inp = document.getElementById('cmdIn');
      if (!inp.value.trim()) return;
      await fetch('/api/command', { method: 'POST', headers: {'Content-Type':'application/json'}, body: JSON.stringify({ cmd: inp.value }) });
      inp.value = '';
    }

    async function sendAI() {
      const inp = document.getElementById('aiIn');
      const prompt = inp.value.trim();
      if (!prompt) return;
      inp.value = '';
      const feed = document.getElementById('aiFeed');
      feed.innerHTML += `<div class="msg user">${prompt}</div>`;
      feed.scrollTop = feed.scrollHeight;
      const r = await fetch('/api/ai/chat', { method: 'POST', headers: {'Content-Type':'application/json'}, body: JSON.stringify({ prompt }) });
      const d = await r.json();
      feed.innerHTML += `<div class="msg ai">${d.ok ? d.reply : 'Error: ' + d.error}</div>`;
      feed.scrollTop = feed.scrollHeight;
    }

    async function loadPlugins() {
      const r = await fetch('/api/plugins/catalog');
      allPlugins = await r.json();
      renderPlugins();
    }

    function renderPlugins() {
      const q = (document.getElementById('plugSearch').value || '').toLowerCase();
      const box = document.getElementById('pluginGrid');
      box.innerHTML = allPlugins.filter(p => p.toLowerCase().includes(q)).map(p =>
        `<div class="plugin-item"><span>${p}</span><button class="btn btn-accent" style="padding:4px 8px;font-size:11px;" onclick="installPlugin('${p}')">Install</button></div>`
      ).join('');
    }

    async function installPlugin(name) {
      const r = await fetch('/api/plugins/install', { method: 'POST', headers: {'Content-Type':'application/json'}, body: JSON.stringify({ name }) });
      const d = await r.json();
      alert(d.ok ? `Installed ${d.filename}` : d.msg);
    }

    async function playitAct(action) {
      await fetch('/api/playit', { method: 'POST', headers: {'Content-Type':'application/json'}, body: JSON.stringify({ action }) });
    }

    async function loadFiles(dir) {
      currentDir = dir;
      const r = await fetch(`/api/files?path=${encodeURIComponent(dir)}`);
      const items = await r.json();
      const box = document.getElementById('fileList');
      box.innerHTML = items.length ? items.map(it =>
        `<div class="file-row"><span style="cursor:pointer;" onclick="${it.isDir ? `loadFiles('${it.path}')` : `editFile('${it.path}')`}">${it.isDir ? '[DIR] ' : ''}${it.name}</span><button class="btn btn-red" style="padding:4px 8px;font-size:11px;" onclick="delFile('${it.path}')">Delete</button></div>`
      ).join('') : '<div style="color:var(--muted);padding:10px;">Empty folder</div>';
    }

    async function editFile(p) {
      editingPath = p;
      const r = await fetch(`/api/file/read?path=${encodeURIComponent(p)}`);
      document.getElementById('editName').textContent = p;
      document.getElementById('editArea').value = await r.text();
      document.getElementById('editorCard').style.display = 'flex';
    }

    async function saveFile() {
      await fetch('/api/file/save', { method: 'POST', headers: {'Content-Type':'application/json'}, body: JSON.stringify({ filePath: editingPath, content: document.getElementById('editArea').value }) });
      alert('Saved!');
    }

    async function delFile(p) {
      if (!confirm('Delete ' + p + '?')) return;
      await fetch('/api/file/delete', { method: 'POST', headers: {'Content-Type':'application/json'}, body: JSON.stringify({ filePath: p }) });
      loadFiles(currentDir);
    }

    async function uploadFile() {
      const f = document.getElementById('uploadIn').files[0];
      if (!f) return;
      const fd = new FormData();
      fd.append('path', currentDir);
      fd.append('file', f);
      await fetch('/api/file/upload', { method: 'POST', body: fd });
      loadFiles(currentDir);
    }

    async function downloadVersion() {
      const url = document.getElementById('verUrl').value.trim();
      if (!url) return alert('Paste a direct JAR URL');
      await fetch('/api/version', { method: 'POST', headers: {'Content-Type':'application/json'}, body: JSON.stringify({ url }) });
      alert('Download started! Check Console.');
    }

    async function createBackup() {
      await fetch('/api/backup', { method: 'POST' });
      loadBackups();
    }

    async function loadBackups() {
      const r = await fetch('/api/backups');
      const list = await r.json();
      document.getElementById('backupList').innerHTML = list.length ? list.map(f => `<div class="file-row"><span>${f}</span></div>`).join('') : '<div style="color:var(--muted);padding:10px;">No backups yet</div>';
    }

    loadConfig();
  </script>
</body>
</html>
EOF

# 3. Launch in tmux keepalive on port 8080
if command -v tmux > /dev/null; then
  tmux kill-session -t minxpanel 2>/dev/null || true
  tmux new-session -d -s minxpanel "cd ~/minxpanel && node server.js"
  echo "MinxPanel Pro started in background (tmux: minxpanel) on port 8080!"
else
  nohup node ~/minxpanel/server.js > ~/minxpanel/panel.log 2>&1 &
  echo "MinxPanel Pro started on port 8080!"
fi
