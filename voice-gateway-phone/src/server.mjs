// WD Retail phone gateway: connects Exotel phone calls to the Agentforce phone agent, in both directions.
//   GET /health                      status
//   WS  /exotel/<STREAM_SECRET>      one phone call (Exotel Voicebot applet, or an outgoing call's StreamUrl)
// Nothing else is served, so the tunnel exposes only the phone connection.
import http from 'node:http';
import { timingSafeEqual } from 'node:crypto';
import { WebSocketServer } from 'ws';
import { config } from './config.mjs';
import { SalesforceAgent } from './salesforce.mjs';
import { PhoneService } from './phone.mjs';
import { ExotelCall } from './exotel.mjs';
import { PhoneSession } from './session.mjs';
import { FillerBank } from './fillers.mjs';
import { Speaker, lines } from './greetings.mjs';
import { Dialer, ExotelApi } from './dialer.mjs';

const log = {
    info: (m) => console.log(`${new Date().toISOString()} ${m}`),
    warn: (m) => console.warn(`${new Date().toISOString()} WARN ${m}`),
};

if (config.engine !== 'agentforce') throw new Error(`CALL_ENGINE=${config.engine} is not built yet; use agentforce`);

const agent = await new SalesforceAgent({ ...config.salesforce, log }).connect();
const phone = new PhoneService({ agent, restBase: config.salesforce.restBase });
const speech = { speaker: new Speaker({ sarvam: config.sarvam, log }), fillerBank: new FillerBank({ sarvam: config.sarvam, log }), lines: lines(config.voice) };
const own = speech.lines[config.voice.greetingLanguage];
await Promise.all([
    agent.prepareSpare(),
    ...[own.intro, own.unknown, own.family, own.idle, own.bye, own.trouble].map((text) => speech.speaker.clip(text, config.voice.greetingLanguage)),
    config.voice.fillers ? speech.fillerBank.preload(['en', 'hi']) : null,
]);

const sessions = new Set();
// outgoing calls being set up: their record id by Exotel call Sid
const outgoing = new Map();
const streamPath = `/exotel/${config.streamSecret}`;

function secretMatches(pathname) {
    const given = Buffer.from(pathname);
    const wanted = Buffer.from(streamPath);
    return given.length === wanted.length && timingSafeEqual(given, wanted);
}

const server = http.createServer((req, res) => {
    if (new URL(req.url, 'http://localhost').pathname === '/health') {
        res.writeHead(200, { 'Content-Type': 'application/json' });
        res.end(JSON.stringify({ ok: true, engine: config.engine, calls: sessions.size, dialer: config.dialer.enabled }));
        return;
    }
    res.writeHead(404).end();
});

const wss = new WebSocketServer({ noServer: true, maxPayload: 1024 * 1024 });
server.on('upgrade', (req, socket, head) => {
    const { pathname } = new URL(req.url, 'http://localhost');
    if (!secretMatches(pathname)) {
        log.warn('refused a connection with the wrong address');
        socket.destroy();
        return;
    }
    if (sessions.size >= config.maxSessions) {
        log.warn('refused a call: all lines are busy');
        socket.destroy();
        return;
    }
    wss.handleUpgrade(req, socket, head, (ws) => wss.emit('connection', ws, req));
});

wss.on('connection', (ws, req) => {
    const query = new URL(req.url, 'http://localhost').searchParams;
    const rate = Number(query.get('sample-rate') ?? config.exotel.sampleRate);
    if (rate !== config.exotel.sampleRate) {
        log.warn(`refused a ${rate} Hz stream; EXOTEL_SAMPLE_RATE is ${config.exotel.sampleRate}`);
        ws.close(1003);
        return;
    }
    const line = new ExotelCall({ ws, sampleRate: rate, frameBytes: config.exotel.frameBytes, log });
    const noStart = setTimeout(() => { log.warn('no start message from Exotel; closing'); ws.close(); }, 10000);
    let session = null;
    line.on('start', (info) => {
        if (session) return;
        clearTimeout(noStart);
        // query parameters can be dropped on the way, so the call Sid is the fallback
        const callId = query.get('call') ?? info.params.call ?? outgoing.get(info.callSid) ?? null;
        outgoing.delete(info.callSid);
        session = new PhoneSession({ line, agent, phone, speech, config, log, call: { callSid: info.callSid, from: info.from, callId } });
        sessions.add(session);
        log.info(`[${session.id}] ${callId ? 'outgoing' : 'incoming'} call connected (${sessions.size} active)`);
        session.start().catch((err) => session.fail(err.message));
    });
    line.on('audio', (pcm) => session?.onCallerAudio(pcm));
    line.on('digit', (digit) => session?.onDigit(digit));
    line.on('stop', (reason) => {
        clearTimeout(noStart);
        if (!session) return;
        const ended = session;
        ended.close(reason).catch((err) => log.warn(err.message)).finally(() => sessions.delete(ended));
    });
});

// ---------------------------------------------------------------- outgoing calls

let dialer = null;
if (config.dialer.enabled) {
    const missing = [
        ['EXOTEL_ACCOUNT_SID', config.exotel.accountSid], ['EXOTEL_API_KEY', config.exotel.apiKey], ['EXOTEL_API_TOKEN', config.exotel.apiToken],
        ['EXOTEL_CALLER_ID', config.exotel.callerId], ['PUBLIC_HOST', config.publicHost], ['ALLOWED_NUMBERS', config.dialer.allowedNumbers.length],
    ].filter(([, value]) => !value).map(([name]) => name);
    if (missing.length) throw new Error(`DIALER=on also needs: ${missing.join(', ')}`);
    // PUBLIC_SCHEME=ws is for the local simulator only
    const scheme = process.env.PUBLIC_SCHEME === 'ws' ? 'ws' : 'wss';
    const exotel = new ExotelApi(config.exotel);
    const tracked = { dial: async (options) => {
        const sid = await exotel.dial(options);
        outgoing.set(sid, new URL(options.streamUrl).searchParams.get('call'));
        return sid;
    }, status: (sid) => exotel.status(sid) };
    dialer = new Dialer({
        exotel: tracked, phone, config: config.dialer, log,
        prepare: (call) => speech.speaker.clip(own.outgoing(call.firstName), config.voice.greetingLanguage),
        streamUrl: (call) => `${scheme}://${config.publicHost}${streamPath}?sample-rate=${config.exotel.sampleRate}&call=${call.id}`,
    });
}

server.listen(config.port, '127.0.0.1', () => {
    log.info(`${config.voice.brandName} phone gateway on http://127.0.0.1:${config.port} (${config.engine}, agent ${config.salesforce.agentName}, ${config.salesforce.mode})`);
    if (config.streamSecretIsTemporary) log.warn('STREAM_SECRET is not set: using a temporary one for this run');
    if (dialer) dialer.start();
    else log.info('[dialer] off: incoming calls only');
});

for (const signal of ['SIGINT', 'SIGTERM']) {
    process.on(signal, async () => {
        log.info('shutting down');
        dialer?.stop();
        await Promise.all([...sessions].map((s) => s.close('gateway stopped').catch(() => {})));
        process.exit(0);
    });
}
