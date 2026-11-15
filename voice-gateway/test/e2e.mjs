// End-to-end voice test: a synthetic caller talks to the gateway like a browser microphone.
// Caller lines are synthesized with a different Sarvam voice and streamed in real time (16 kHz PCM16, 100 ms frames,
// silence between lines). The OTP is read from the demo-SMS event. Agent audio is saved as WAV files per turn.
// Usage: node test/e2e.mjs [ws://localhost:8787/ws] [--no-case]
// Note: the cancellation step logs a real case in the org unless --no-case is given.
import fs from 'node:fs';
import path from 'node:path';
import WebSocket from 'ws';
import { config, GATEWAY_ROOT } from '../src/config.mjs';
import { synthesizeClip } from '../src/sarvam.mjs';

const url = process.argv.find((a) => a.startsWith('ws')) ?? `ws://localhost:${config.port}/ws`;
const noCase = process.argv.includes('--no-case');
const outDir = path.join(GATEWAY_ROOT, 'test', 'out');
fs.mkdirSync(outDir, { recursive: true });

const callerVoices = {
    en: { language_code: 'en-IN', speaker: 'dev_en_conversational' },
    hi: { language_code: 'hi-IN', speaker: 'aditya_hi_conversational' },
};
const spaced = (digits) => digits.split('').join(' ');

let otp = null;
// One synthetic WD Retail caller journey. E2E_MOBILE must be the registered mobile of a demo customer.
const MOBILE = process.env.E2E_MOBILE ?? '9812345678';
const ORDER = process.env.E2E_ORDER ?? '205';
const script = [
    { lang: 'en', text: 'Hi. What is your return policy for items bought in a clearance sale?' },          // help article, unverified
    { lang: 'en', text: 'Okay. Can you tell me where my order is?' },                                      // triggers verification
    { lang: 'en', text: `My registered mobile number is ${spaced(MOBILE)}.` },
    { lang: 'en', text: () => `The OTP is ${spaced(otp ?? '000000')}.`, needsOtp: true },
    { lang: 'en', text: `Order number ${ORDER}.` },
    { lang: 'hi', text: 'मेरी कितनी complaints open हैं?' },                                                // Hindi + case list
    ...(noCase ? [] : [
        { lang: 'en', text: `I want to cancel order ${ORDER}.` },                                         // eligibility check
        { lang: 'en', text: 'Yes, please go ahead.' },                                                     // logs the request
    ]),
    { lang: 'en', text: 'That is all, thank you.' },
    { lang: 'en', text: 'Five.' },                                                                         // CSAT
];

const log = (...a) => console.log(new Date().toISOString().slice(11, 23), ...a);
const events = [];
const metrics = [];
let speakingUntil = 0;
let state = 'idle';
let audioByTurn = new Map();

const ws = new WebSocket(url, { headers: { Origin: 'http://localhost' } });
ws.on('message', (data, isBinary) => {
    if (isBinary) {
        const buf = Buffer.from(data);
        const turnId = buf.readUInt32LE(0);
        const pcm = buf.subarray(4);
        audioByTurn.set(turnId, [...(audioByTurn.get(turnId) ?? []), pcm]);
        speakingUntil = Math.max(Date.now(), speakingUntil) + (pcm.length / 2 / 24000) * 1000;
        return;
    }
    const e = JSON.parse(data.toString());
    events.push(e);
    if (e.type === 'state') state = e.state;
    if (e.type === 'user_final') log('CALLER (heard):', e.text, `[${e.language}]`);
    if (e.type === 'agent_text') log(`AGENT${e.stale ? ' (stale, not spoken)' : ''}:`, e.text);
    if (e.type === 'sms') { log('DEMO SMS:', e.text); otp = e.otp ?? (e.text.match(/\b(\d{6})\b/) ?? [])[1] ?? otp; }
    if (e.type === 'card') log('CARD', e.card.type, JSON.stringify(e.card.data ?? {}).slice(0, 160));
    if (e.type === 'metrics') { metrics.push(e); log('METRICS', JSON.stringify(e)); }
    if (e.type === 'error') log('ERROR', e.message);
    if (e.type === 'clear') { log('(barge-in: playback cleared)'); speakingUntil = 0; }
});

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const frameBytes = 3200; // 100 ms at 16 kHz
let micBusy = false;
// live microphone: silence whenever the caller is not talking
const silenceTimer = setInterval(() => { if (!micBusy && ws.readyState === 1) ws.send(Buffer.alloc(frameBytes)); }, 100);

async function say(pcm) {
    micBusy = true;
    for (let i = 0; i < pcm.length; i += frameBytes) {
        const frame = pcm.subarray(i, i + frameBytes);
        ws.send(frame.length === frameBytes ? frame : Buffer.concat([frame, Buffer.alloc(frameBytes - frame.length)]));
        await sleep(100);
    }
    micBusy = false;
}

async function waitForAgentToFinish(turnsBefore, timeoutMs = 45000) {
    const start = Date.now();
    const eventsBefore = events.length;
    while (Date.now() - start < timeoutMs) {
        const recent = events.slice(eventsBefore);
        const answered = events.filter((e) => e.type === 'metrics').length > turnsBefore
            || recent.some((e) => e.type === 'error' || (e.type === 'agent_text' && e.stale));
        if (answered && Date.now() > speakingUntil + 600) return true;
        await sleep(200);
    }
    return false;
}

function writeWav(file, pcm, rate) {
    const header = Buffer.alloc(44);
    header.write('RIFF', 0); header.writeUInt32LE(36 + pcm.length, 4); header.write('WAVE', 8); header.write('fmt ', 12);
    header.writeUInt32LE(16, 16); header.writeUInt16LE(1, 20); header.writeUInt16LE(1, 22); header.writeUInt32LE(rate, 24);
    header.writeUInt32LE(rate * 2, 28); header.writeUInt16LE(2, 32); header.writeUInt16LE(16, 34); header.write('data', 36);
    header.writeUInt32LE(pcm.length, 40);
    fs.writeFileSync(file, Buffer.concat([header, pcm]));
}

await new Promise((resolve, reject) => { ws.once('open', resolve); ws.once('error', reject); });
log('connected', url);
// greeting
await sleep(500);
while (Date.now() < speakingUntil + 400) await sleep(200);

const synth = (lang, text) => synthesizeClip({ apiKey: config.sarvam.apiKey, model: config.sarvam.ttsModel, sampleRate: 16000, pace: 1.0, voice: callerVoices[lang], text });
for (const [index, step] of script.entries()) {
    if (step.needsOtp) {
        for (let i = 0; i < 30 && !otp; i++) await sleep(300);
    }
    const text = typeof step.text === 'function' ? step.text() : step.text;
    const pcm = await synth(step.lang, text);
    const before = events.filter((e) => e.type === 'metrics').length;
    log(`CALLER (says ${index + 1}/${script.length}):`, text);
    await say(pcm);
    const ok = await waitForAgentToFinish(before);
    if (!ok) log('TIMEOUT waiting for the agent');
    await sleep(800);
}

for (const [turnId, chunks] of audioByTurn) writeWav(path.join(outDir, `agent-turn-${String(turnId).padStart(2, '0')}.wav`), Buffer.concat(chunks), 24000);
clearInterval(silenceTimer);
ws.send(JSON.stringify({ type: 'hangup' }));
ws.close();

const median = (values) => { const v = values.filter((x) => x != null).sort((a, b) => a - b); return v.length ? v[Math.floor(v.length / 2)] : null; };
console.log('\nSUMMARY');
console.log(`turns with metrics: ${metrics.length}`);
for (const key of ['sttMs', 'agentMs', 'ttsMs', 'responseMs', 'fillerMs']) {
    console.log(`  median ${key}: ${median(metrics.map((m) => m[key]))} ms  (all: ${metrics.map((m) => m[key]).join(', ')})`);
}
console.log(`agent audio saved in ${outDir}`);
process.exit(0);
