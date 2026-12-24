// Offline tests: Exotel message format and pacing, dialler safety, yes/no check. No network, no Salesforce, no Sarvam.
import test from 'node:test';
import assert from 'node:assert/strict';
import { EventEmitter } from 'node:events';
import { FILLER_TEXTS, classifyTurn } from '../src/fillers.mjs';
import { ExotelCall, frameSize } from '../src/exotel.mjs';
import { Dialer, insideCallingHours } from '../src/dialer.mjs';
import { saidYes, withoutEcho } from '../src/text.mjs';
import { PhoneSession } from '../src/session.mjs';

const quiet = { info() {}, warn() {} };
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

class FakeSocket extends EventEmitter {
    readyState = 1;
    sent = [];
    send(text) { this.sent.push(JSON.parse(text)); }
    close() { this.readyState = 3; this.emit('close'); }
}

function startedCall(options = {}) {
    const ws = new FakeSocket();
    const call = new ExotelCall({ ws, log: quiet, ...options });
    let info;
    call.on('start', (i) => { info = i; });
    ws.emit('message', JSON.stringify({ event: 'connected' }));
    ws.emit('message', JSON.stringify({ event: 'start', stream_sid: 'S1', start: { call_sid: 'C1', from: '09812345678', to: '080', custom_parameters: { call: 'x' }, media_format: { sample_rate: '8000' } } }));
    return { ws, call, info };
}

test('start message is read, and nothing is sent before it', () => {
    const ws = new FakeSocket();
    const call = new ExotelCall({ ws, log: quiet });
    call.sendAudio(Buffer.alloc(3200));
    assert.equal(ws.sent.length, 0);
    call.hangUp();
    const { info, call: second } = startedCall();
    assert.deepEqual(info, { callSid: 'C1', streamSid: 'S1', from: '09812345678', to: '080', params: { call: 'x' } });
    second.hangUp();
});

test('media frames: strings only, 3200 bytes, last piece padded', async () => {
    const { ws, call } = startedCall();
    call.sendAudio(Buffer.alloc(4000, 1));
    await sleep(250);
    const media = ws.sent.filter((m) => m.event === 'media');
    assert.equal(media.length, 2);
    for (const m of media) {
        assert.equal(m.stream_sid, 'S1');
        assert.equal(typeof m.sequence_number, 'string');
        assert.equal(typeof m.media.chunk, 'string');
        assert.equal(typeof m.media.timestamp, 'string');
        assert.equal(Buffer.from(m.media.payload, 'base64').length, 3200);
    }
    call.hangUp();
});

test('audio is paced, and an interruption drops the rest', async () => {
    const { ws, call } = startedCall({ aheadMs: 800 });
    call.sendAudio(Buffer.alloc(16000 * 10, 1)); // 10 seconds
    await sleep(100);
    const before = ws.sent.filter((m) => m.event === 'media').length;
    assert.ok(before >= 4 && before <= 8, `sent ${before} frames at once`);
    assert.ok(call.pendingMs() > 9000);
    call.clearAudio();
    assert.equal(call.pendingMs(), 0);
    assert.equal(ws.sent.at(-1).event, 'clear');
    const after = ws.sent.length;
    await sleep(200);
    assert.equal(ws.sent.length, after);
    call.hangUp();
});

test('caller audio, keypad and stop are passed on; stop fires once', () => {
    const { ws, call } = startedCall();
    const seen = [];
    call.on('audio', (pcm) => seen.push(pcm.length));
    call.on('digit', (d) => seen.push(d));
    call.on('stop', (reason) => seen.push(reason));
    ws.emit('message', JSON.stringify({ event: 'media', media: { payload: Buffer.alloc(320).toString('base64') } }));
    ws.emit('message', JSON.stringify({ event: 'dtmf', dtmf: { digit: 5 } }));
    ws.emit('message', 'not json');
    ws.emit('message', JSON.stringify({ event: 'stop', stop: { reason: 'callended' } }));
    ws.close();
    assert.deepEqual(seen, [320, '5', 'callended']);
});

test('frame sizes are multiples of 320', () => {
    assert.equal(frameSize(3200), 3200);
    assert.equal(frameSize(1000), 1280);
    assert.equal(frameSize(1), 320);
});

test('calling hours use India time', () => {
    assert.equal(insideCallingHours(new Date('2026-12-23T04:29:00Z'), 10, 19), false); // 09:59 IST
    assert.equal(insideCallingHours(new Date('2026-12-23T04:30:00Z'), 10, 19), true); // 10:00 IST
    assert.equal(insideCallingHours(new Date('2026-12-23T13:30:00Z'), 10, 19), false); // 19:00 IST
});

function dialer({ allowedNumbers = ['98123 45678'], dial = async () => 'SID', status = async () => 'no-answer', startHour = 0, endHour = 24 } = {}) {
    const log = [];
    const phone = {
        next: async () => { log.push('next'); return { id: 'P1', name: 'PC-1', phone: '9812345678', firstName: 'Asha' }; },
        dialed: async (id, sid) => log.push(`dialed ${sid}`),
        missed: async (id, s) => log.push(`missed ${s}`),
    };
    const exotel = { dial: async (o) => { log.push(`dial ${o.to}`); return dial(o); }, status };
    const d = new Dialer({ exotel, phone, prepare: async () => log.push('prepare'), streamUrl: () => 'wss://x', log: quiet,
        config: { allowedNumbers, startHour, endHour, maxCalls: 1, maxCallSeconds: 60, statusSeconds: 0.05, pollSeconds: 10 } });
    return { d, log };
}

test('a number that is not approved is never dialled', async () => {
    for (const allowedNumbers of [[], ['9000000000'], ['5678']]) {
        const { d, log } = dialer({ allowedNumbers });
        await d.tick();
        assert.deepEqual(log, ['next', 'missed blocked']);
        d.stop();
    }
});

test('outside calling hours nothing is even fetched', async () => {
    const { d, log } = dialer({ startHour: 0, endHour: 0 });
    await d.tick();
    assert.deepEqual(log, []);
});

test('an approved number is dialled once and an unanswered call is reported', async () => {
    const { d, log } = dialer();
    await d.tick();
    await d.tick(); // one line only: the second call waits
    assert.deepEqual(log, ['next', 'prepare', 'dial +919812345678', 'dialed SID']);
    await sleep(150);
    assert.equal(log.at(-1), 'missed no-answer');
    d.stop();
});

test('an Exotel refusal is reported, not lost', async () => {
    const { d, log } = dialer({ dial: async () => { throw new Error('Exotel 403'); } });
    await d.tick();
    assert.equal(log.at(-1), 'missed failed');
    d.stop();
});

test('yes and no', () => {
    for (const yes of ['Yes.', 'yeah go ahead', 'हाँ, कर दीजिए', 'जी हाँ', 'சரி']) assert.equal(saidYes(yes), true, yes);
    for (const no of ['no', 'nahi', "don't", 'my shoes broke', 'yes but wait', '']) assert.equal(saidYes(no), false, no);
});

test('English and Hindi fillers are neutral: no praise, no claim about the question or the work', () => {
    const claims = /question|great|good|sure|got it|\bright\b|check|look|pull|detail|\blog|rais|creat|request|done|सवाल|देख|बता|हो गया/i;
    for (const lang of ['en', 'hi']) {
        for (const [kind, lines] of Object.entries(FILLER_TEXTS[lang])) {
            for (const line of lines) assert.doesNotMatch(line, claims, `${lang} ${kind}`);
        }
    }
});

test('a plain hello gets at most a short sound', () => {
    assert.equal(classifyTurn('Hi').kind, 'micro');
    assert.equal(classifyTurn('Hello, good morning').kind, 'micro');
});

// what a phone on loudspeaker really sent back on 24 Dec 2026
const GREETING = { text: 'Hello, this is Aanya, an AI assistant calling from WD Retail. Am I speaking with Kishor?' };
const QUESTION = [
    { text: 'This call is about your request for the backpack order that has not been delivered yet, and you have not received a delivery date or tracking info.' },
    { text: 'Could you please tell me the order number for this backpack order?' },
    { text: 'If you do not have it, just let me know.' },
];
const filler = (text) => ({ text, filler: true });

test('the assistant\'s own voice from a loudspeaker is not taken for the caller', () => {
    assert.equal(withoutEcho('Hello, this is Anya, an AI assistant calling from WD Retail. Am I speaking with Kishore?', [GREETING]), '');
    assert.equal(withoutEcho('All right, one sec.', [GREETING, filler('Alright, one second.')]), '');
    assert.equal(withoutEcho('All right, give me a second. This call is about your request for the backpack order that has not been delivered yet, and you have not received a delivery date or tracking information. Could you please tell me the order number for this backpack order? If you do not have it, just let me know.',
        [filler('Alright, give me a second.'), ...QUESTION]), '');
    assert.equal(withoutEcho('One moment please. This call is about your request for the backpack order that has not been delivered yet.', [filler('One moment, please.'), ...QUESTION]), '');
    assert.equal(withoutEcho('Okay. This call is about your request for the backpack order that has not been delivered yet.', [filler('Okay.'), ...QUESTION]), '');
    assert.equal(withoutEcho('बस थोड़ा सा और', [filler('बस थोड़ा सा और।')]), '');
});

test('the caller\'s answer is kept, also when it arrives together with the echo', () => {
    assert.equal(withoutEcho('Am I speaking with Kishore? Yes.', [GREETING]), 'Yes');
    assert.equal(withoutEcho('Could you please tell me the order number for this backpack order? 284.', QUESTION), '284');
    assert.equal(withoutEcho('Just let me know. It is 284', QUESTION), 'It is 284');
    for (const said of ['Yes', 'Okay.', 'No.', '284', 'The order number is 284.', 'I do not have the order number', 'the backpack order', 'Yes, this is Kishor speaking', 'It has not been delivered yet']) {
        assert.equal(withoutEcho(said, [GREETING, ...QUESTION]), said);
    }
    assert.equal(withoutEcho('Okay', [filler('Okay.'), ...QUESTION]), 'Okay');
});

test('in a call, a late echo does not become a turn and does not confirm the name', () => {
    const heard = [];
    const session = Object.assign(Object.create(PhoneSession.prototype), {
        config: { voice: { bargeInMinWords: 2 } }, log: { info() {}, warn() {} }, recentSpeech: [], speakingText: '', clearedAt: 0, busy: false,
        line: { playedUntil: Date.now() - 1500, pendingMs: () => 0 }, enqueue: (text) => heard.push(text),
    });
    session.noteSpoken(GREETING.text);
    session.onFinal('Hello, this is Anya, an AI assistant calling from WD Retail. Am I speaking with Kishore?', 'en-IN');
    assert.deepEqual(heard, []);
    session.onFinal('Yes.', 'en-IN');
    assert.deepEqual(heard, ['Yes.']);
    session.line.playedUntil = Date.now() - 10000;
    session.onFinal('Am I speaking with Kishore?', 'en-IN');
    assert.equal(heard.length, 2, 'long after the assistant stopped, everything counts as the caller');
});
