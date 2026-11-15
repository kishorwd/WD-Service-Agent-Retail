// WD Retail voice gateway: Sarvam AI speech (STT + TTS) in front of the Agentforce voice concierge, plus the
// customer care portal it serves.
//   GET  /            the WD Retail customer care portal (public/index.html)
//   GET  /config      persona, brand and demo hints for the portal
//   GET  /health      status
//   WS   /ws          one voice session per connection (binary PCM audio + JSON events)
import http from 'node:http';
import fs from 'node:fs';
import path from 'node:path';
import { WebSocketServer } from 'ws';
import { config, GATEWAY_ROOT } from './config.mjs';
import { SalesforceAgent } from './salesforce.mjs';
import { VoiceSession } from './session.mjs';
import { synthesizeClip } from './sarvam.mjs';
import { FillerBank } from './fillers.mjs';

const log = {
    info: (m) => console.log(`${new Date().toISOString()} ${m}`),
    warn: (m) => console.warn(`${new Date().toISOString()} WARN ${m}`),
};

// ---------------------------------------------------------------- startup

const agent = await new SalesforceAgent({ ...config.salesforce, log }).connect();
const clips = await synthesizeClips();
const sessions = new Set();

async function synthesizeClips() {
    const { sarvam, voice } = config;
    const make = (key, text) => synthesizeClip({
        apiKey: sarvam.apiKey, model: sarvam.voices[key].model, sampleRate: 24000, pace: sarvam.ttsPace,
        voice: { language_code: sarvam.voices[key].language_code, speaker: sarvam.voices[key].speaker }, text,
    });
    const started = Date.now();
    const fillerBank = new FillerBank({ sarvam, log });
    const [greetingEn, greetingEnhi, loaded] = await Promise.all([
        make('en', voice.greeting.en),
        make('enhi', voice.greeting.enhi),
        voice.fillers ? fillerBank.preload(['en', 'hi']) : null,
    ]);
    log.info(`[clips] greetings${voice.fillers ? ` and ${fillerBank.clips.size} fillers (${loaded.cached} cached, ${loaded.synthesized} new)` : ''} ready in ${Date.now() - started}ms`);
    return { greeting: { en: greetingEn, enhi: greetingEnhi }, fillerBank };
}

async function openSession(transport) {
    if (sessions.size >= config.maxSessions) return null;
    const session = new VoiceSession({
        transport, agent, config, clips, channel: 'Web voice', inputRate: 16000, outputRate: config.voice.webOutputRate, log,
    });
    sessions.add(session);
    await session.start();
    log.info(`[${session.id}] session opened (${sessions.size} active)`);
    return session;
}

function closeSession(session) {
    if (!session) return;
    sessions.delete(session);
    session.close().catch(() => {});
}

// ---------------------------------------------------------------- HTTP

const publicDir = path.join(GATEWAY_ROOT, 'public');
const types = {
    '.html': 'text/html; charset=utf-8', '.js': 'text/javascript; charset=utf-8', '.css': 'text/css; charset=utf-8',
    '.svg': 'image/svg+xml', '.png': 'image/png', '.jpg': 'image/jpeg', '.webp': 'image/webp', '.ico': 'image/x-icon',
};
const portalConfig = () => ({
    assistant: config.voice.assistantName,
    brand: config.voice.brandName,
    smsSender: config.voice.smsSender,
    greetingLanguage: config.voice.greetingLanguage,
    // shown on the portal as "try it" hints; set DEMO_MOBILES in .env (comma-separated, "label=number")
    demoMobiles: (process.env.DEMO_MOBILES ?? '').split(',').map((s) => s.trim()).filter(Boolean).map((entry) => {
        const [label, number] = entry.includes('=') ? entry.split('=') : ['', entry];
        return { label: label.trim(), number: number.trim() };
    }),
});

const server = http.createServer((req, res) => {
    const url = new URL(req.url, 'http://localhost');
    if (url.pathname === '/health') {
        res.writeHead(200, { 'Content-Type': 'application/json' });
        res.end(JSON.stringify({ ok: true, agent: config.salesforce.agentName, mode: config.salesforce.mode, sessions: sessions.size }));
        return;
    }
    if (url.pathname === '/config') {
        res.writeHead(200, { 'Content-Type': 'application/json', 'Cache-Control': 'no-store' });
        res.end(JSON.stringify(portalConfig()));
        return;
    }
    const file = path.normalize(path.join(publicDir, url.pathname === '/' ? 'index.html' : decodeURIComponent(url.pathname)));
    if (!file.startsWith(publicDir) || !fs.existsSync(file) || fs.statSync(file).isDirectory()) {
        res.writeHead(404).end('Not found');
        return;
    }
    res.writeHead(200, { 'Content-Type': types[path.extname(file)] ?? 'application/octet-stream', 'Cache-Control': 'no-cache' });
    fs.createReadStream(file).pipe(res);
});

// ---------------------------------------------------------------- WebSocket

// photos arrive as base64 JSON (the portal shrinks them to ~1280 px first), so allow a few MB per frame
const wss = new WebSocketServer({ noServer: true, maxPayload: 6 * 1024 * 1024 });

function originAllowed(origin) {
    if (!origin || origin === 'null') return true;
    try {
        const host = new URL(origin).hostname;
        return config.allowedOrigins.some((allowed) => host === allowed.replace(/^\./, '') || (allowed.startsWith('.') && host.endsWith(allowed)));
    } catch {
        return false;
    }
}

server.on('upgrade', (req, socket, head) => {
    const { pathname } = new URL(req.url, 'http://localhost');
    if (pathname !== '/ws' || !originAllowed(req.headers.origin)) {
        if (pathname === '/ws') log.warn(`refused origin ${req.headers.origin}`);
        socket.destroy();
        return;
    }
    wss.handleUpgrade(req, socket, head, (ws) => wss.emit('connection', ws, req));
});

// Protocol: binary up = PCM16 LE mono 16 kHz; binary down = [uint32 LE turnId][PCM16 LE mono 24 kHz];
// JSON both ways. Up: {type:'text', text} | {type:'photo', caseNumber, fileName, base64} | {type:'hangup'}.
wss.on('connection', async (ws) => {
    const transport = {
        sendJson: (obj) => ws.readyState === 1 && ws.send(JSON.stringify(obj)),
        sendAudio: (pcm, turnId) => {
            if (ws.readyState !== 1) return;
            const frame = Buffer.alloc(4 + pcm.length);
            frame.writeUInt32LE(turnId >>> 0, 0);
            pcm.copy(frame, 4);
            ws.send(frame);
        },
        clearAudio: () => ws.readyState === 1 && ws.send(JSON.stringify({ type: 'clear' })),
    };
    let session = null;
    const early = [];
    ws.on('message', (data, isBinary) => {
        if (isBinary) {
            if (session) session.onCallerAudio(Buffer.from(data));
            else if (early.length < 50) early.push(Buffer.from(data));
            return;
        }
        let message;
        try { message = JSON.parse(data.toString()); } catch { return; }
        if (message.type === 'text') session?.onCallerText(message.text);
        else if (message.type === 'photo') session?.onPhoto(message).catch((err) => log.warn(`photo: ${err.message}`));
        else if (message.type === 'hangup') ws.close();
    });
    ws.on('close', () => closeSession(session));
    transport.sendJson({ type: 'hello', outputRate: config.voice.webOutputRate, inputRate: 16000, mode: config.salesforce.mode });
    session = await openSession(transport);
    if (!session) {
        transport.sendJson({ type: 'error', message: 'All our assistants are busy right now. Please try again in a minute.' });
        ws.close();
        return;
    }
    if (ws.readyState !== 1) { closeSession(session); return; }
    for (const frame of early.splice(0)) session.onCallerAudio(frame);
});

server.listen(config.port, () => {
    log.info(`${config.voice.brandName} voice gateway on http://localhost:${config.port}  (agent ${config.salesforce.agentName}, mode ${config.salesforce.mode})`);
});

for (const signal of ['SIGINT', 'SIGTERM']) {
    process.on(signal, async () => {
        log.info('shutting down');
        await Promise.all([...sessions].map((s) => s.close().catch(() => {})));
        process.exit(0);
    });
}
