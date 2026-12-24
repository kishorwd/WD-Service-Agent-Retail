// Fake Exotel: drives the real gateway, Salesforce agent and Sarvam speech without a phone. No real number is ever called.
//   node test/simulate.mjs in  <callerNumber> "line 1" "line 2" ...     a customer calls in
//   node test/simulate.mjs out "line 1" "line 2" ...                    answers the next call the gateway dials
// For "out", start the gateway with EXOTEL_API_BASE_URL=http://127.0.0.1:8799 PUBLIC_SCHEME=ws PUBLIC_HOST=127.0.0.1:8789.
// The caller's lines are synthesised once with Sarvam and cached; each is spoken when the agent has finished talking.
import http from 'node:http';
import fs from 'node:fs';
import path from 'node:path';
import { createHash } from 'node:crypto';
import WebSocket from 'ws';
import { config, GATEWAY_ROOT } from '../src/config.mjs';
import { synthesizeClip } from '../src/sarvam.mjs';

const [mode, ...rest] = process.argv.slice(2);
const caller = mode === 'in' ? rest.shift() : null;
const script = rest;
const RATE = 8000;
const FRAME = 1600; // 100 ms, as Exotel sends
const QUIET_MS = Number(process.env.QUIET_MS ?? 2600);
const t0 = Date.now();
const log = (m) => console.log(`${((Date.now() - t0) / 1000).toFixed(1).padStart(6)}s ${m}`);

/** 8 kHz speech for one line of the caller. */
async function speech(text) {
    const dir = path.join(GATEWAY_ROOT, '.cache', 'simulator');
    const file = path.join(dir, `${createHash('sha1').update(text).digest('hex').slice(0, 16)}.pcm`);
    if (fs.existsSync(file)) return fs.readFileSync(file);
    const voice = { language_code: /[ऀ-ॿ]/.test(text) ? 'hi-IN' : 'en-IN', speaker: 'rahul' };
    const pcm = await synthesizeClip({ apiKey: config.sarvam.apiKey, model: 'bulbul:v3', sampleRate: RATE, pace: 1, voice, text });
    fs.mkdirSync(dir, { recursive: true });
    fs.writeFileSync(file, pcm);
    return pcm;
}

/** Plays the caller's side of one call over the gateway's WebSocket. Resolves when the gateway hangs up. */
async function talk(url, { from, callSid }) {
    const clips = await Promise.all(script.map(speech));
    const ws = new WebSocket(url);
    await new Promise((resolve, reject) => { ws.once('open', resolve); ws.once('error', reject); });
    const streamSid = `sim-${callSid}`;
    let sequence = 0;
    const send = (event, body) => ws.readyState === 1 && ws.send(JSON.stringify({ event, stream_sid: streamSid, sequence_number: String(++sequence), ...body }));
    send('connected', {});
    send('start', { start: { stream_sid: streamSid, call_sid: callSid, account_sid: 'SIM', from, to: '08000000000', custom_parameters: {}, media_format: { encoding: 'base64', sample_rate: String(RATE), bit_rate: '128kbps' } } });
    log('connected');

    let playingUntil = 0; // when the caller has heard everything the agent sent
    let heardSince = 0;
    let lineIndex = 0;
    let speaking = null;
    let spokeAt = 0;
    const gaps = [];
    ws.on('message', (raw) => {
        const m = JSON.parse(raw.toString());
        for (const [name, value] of [['sequence_number', m.sequence_number], ['chunk', m.media?.chunk], ['timestamp', m.media?.timestamp]]) {
            if (value !== undefined && typeof value !== 'string') log(`PROTOCOL ERROR: ${name} is not a string`);
        }
        if (m.event === 'media') {
            const bytes = Buffer.from(m.media.payload, 'base64').length;
            if (bytes % 320 || bytes < 1600) log(`PROTOCOL ERROR: frame of ${bytes} bytes`);
            const now = Date.now();
            if (spokeAt && now > playingUntil) { gaps.push(now - spokeAt); log(`first sound ${now - spokeAt}ms after the caller stopped`); spokeAt = 0; }
            playingUntil = Math.max(now, playingUntil) + (bytes / 2 / RATE) * 1000;
            heardSince = now;
        } else if (m.event === 'clear') { playingUntil = 0; log('agent audio cleared (interruption)'); }
    });
    const silence = Buffer.alloc(FRAME);
    const timer = setInterval(() => {
        const now = Date.now();
        if (!speaking && lineIndex < clips.length && heardSince && now > playingUntil + QUIET_MS && !spokeAt) {
            log(`CALLER: ${script[lineIndex]}`);
            speaking = clips[lineIndex++];
        }
        let frame = silence;
        if (speaking) {
            frame = speaking.subarray(0, FRAME);
            speaking = speaking.length > FRAME ? speaking.subarray(FRAME) : null;
            if (frame.length < FRAME) frame = Buffer.concat([frame, Buffer.alloc(FRAME - frame.length)]);
            if (!speaking) { spokeAt = now; playingUntil = 0; }
        }
        send('media', { media: { chunk: String(sequence), timestamp: String(now - t0), payload: frame.toString('base64') } });
    }, 100);
    const limit = setTimeout(() => { log('time limit: hanging up'); send('stop', { stop: { reason: 'callended' } }); ws.close(); }, Number(process.env.LIMIT_SECONDS ?? 150) * 1000);
    await new Promise((resolve) => ws.once('close', resolve));
    clearInterval(timer);
    clearTimeout(limit);
    log(`call ended; ${lineIndex}/${clips.length} lines spoken; first sound after ${gaps.join(', ')} ms`);
}

if (mode === 'in' && caller) {
    // SIM_BASE=wss://<tunnel host> tests the public address
    await talk(`${process.env.SIM_BASE ?? `ws://127.0.0.1:${config.port}`}/exotel/${config.streamSecret}?sample-rate=${RATE}`, { from: caller, callSid: `in-${Date.now()}` });
} else if (mode === 'out') {
    // stands in for the Exotel voice API
    const calls = new Map();
    const api = http.createServer((req, res) => {
        let body = '';
        req.on('data', (d) => { body += d; });
        req.on('end', () => {
            const reply = (o) => { res.writeHead(200, { 'Content-Type': 'application/json' }); res.end(JSON.stringify(o)); };
            if (req.method === 'POST' && req.url.endsWith('/Calls/connect.json')) {
                const form = new URLSearchParams(body);
                const sid = `out-${Date.now()}`;
                calls.set(sid, 'in-progress');
                log(`gateway dials the number ending ${form.get('From').slice(-4)}, stream type ${form.get('StreamType')}, address ${form.get('StreamUrl').length} characters`);
                reply({ Call: { Sid: sid, Status: 'in-progress' } });
                if (process.env.NO_ANSWER) { calls.set(sid, 'no-answer'); setTimeout(() => process.exit(0), 25000); return; }
                setTimeout(() => talk(form.get('StreamUrl'), { from: form.get('From'), callSid: sid })
                    .catch((err) => log(`FAILED: ${err.message}`)).finally(() => { calls.set(sid, 'completed'); setTimeout(() => process.exit(0), 12000); }), 1500);
                return;
            }
            const sid = /Calls\/([^/]+)\.json$/.exec(req.url)?.[1];
            reply({ Call: { Sid: sid, Status: calls.get(sid) ?? 'failed' } });
        });
    });
    api.listen(8799, '127.0.0.1', () => log('fake Exotel is ready, waiting for the gateway to dial'));
    setTimeout(() => { if (!calls.size) { log('nothing was dialled'); process.exit(1); } }, 60000);
} else {
    console.log('usage: node test/simulate.mjs in <number> "line" ...   |   node test/simulate.mjs out "line" ...');
    process.exit(1);
}
