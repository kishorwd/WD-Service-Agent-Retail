// Text-mode journey test: types the caller's lines into the gateway (no speech synthesis), waits for each answer,
// reads the demo OTP from the SMS event, uploads a test photo to the case it logs, and prints the portal cards.
// Usage: node test/journey.mjs            (gateway must be running; logs a real case in the org)
//   E2E_MOBILE=9812345678 E2E_ORDER=206 node test/journey.mjs
import WebSocket from 'ws';
import { config } from '../src/config.mjs';

const MOBILE = process.env.E2E_MOBILE ?? '9812345678';
const ORDER = process.env.E2E_ORDER ?? '206';
// 1x1 white JPEG
const PHOTO = '/9j/4AAQSkZJRgABAQEASABIAAD/2wBDAP//////////////////////////////////////////////////////////////////////////////////////wgALCAABAAEBAREA/8QAFBABAAAAAAAAAAAAAAAAAAAAAP/aAAgBAQABPxA=';
let otp = null;
let lastCase = null;
const lines = [
    'Hi, my running shoes from my last order arrived with the sole coming off.',
    `My mobile is ${MOBILE}.`,
    () => `OTP ${otp}`,
    `It is order ${ORDER}. The sole of the shoe came off on the first run.`,
    'Yes, please log it.',
    { photo: true },
    'Can you escalate it? I need this sorted quickly.',
    'Yes.',
    'That is all.',
    'Four.',
];

const log = (...a) => console.log(new Date().toISOString().slice(11, 19), ...a);
const ws = new WebSocket(`ws://localhost:${config.port}/ws`, { headers: { Origin: 'http://localhost' } });
let waiting = null;
ws.on('message', (data, isBinary) => {
    if (isBinary) return;
    const e = JSON.parse(data.toString());
    if (e.type === 'agent_text' && !e.stale) { log('AANYA:', e.text); waiting?.(); }
    if (e.type === 'sms') { otp = e.otp; log('SMS:', e.text); }
    if (e.type === 'card') {
        log('CARD', e.card.type, JSON.stringify(e.card.data ?? {}).slice(0, 200));
        if (e.card.type === 'case_created') lastCase = e.card.data.number;
    }
    if (e.type === 'photo_status') log('PHOTO', e.state, e.caseNumber ?? e.message ?? '');
    if (e.type === 'error') log('ERROR', e.message);
});
await new Promise((resolve, reject) => { ws.once('open', resolve); ws.once('error', reject); });
const answered = (ms = 60000) => new Promise((resolve) => { const t = setTimeout(resolve, ms); waiting = () => { clearTimeout(t); waiting = null; setTimeout(resolve, 300); }; });
await answered(15000); // greeting
for (const line of lines) {
    if (line.photo) {
        log('YOU: (uploads a photo)');
        ws.send(JSON.stringify({ type: 'photo', caseNumber: lastCase, fileName: 'sole.jpg', base64: PHOTO }));
        await answered();
        continue;
    }
    if (typeof line === 'function') for (let i = 0; i < 40 && !otp; i++) await new Promise((r) => setTimeout(r, 250));
    const text = typeof line === 'function' ? line() : line;
    log('YOU:', text);
    ws.send(JSON.stringify({ type: 'text', text }));
    await answered();
}
await new Promise((r) => setTimeout(r, 3500)); // last cards
ws.send(JSON.stringify({ type: 'hangup' }));
ws.close();
log('done; case', lastCase ?? '(none)');
setTimeout(() => process.exit(0), 500);
