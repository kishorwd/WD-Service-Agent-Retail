// Sarvam AI speech layer: realtime speech-to-text and streaming text-to-speech over WebSockets.
// The API key stays on the gateway; browsers never see it.
import { EventEmitter } from 'node:events';
import WebSocket from 'ws';

const STT_URL = 'wss://api.sarvam.ai/speech-to-text-realtime/ws';
const TTS_URL = 'wss://api.sarvam.ai/text-to-speech/ws';

/**
 * One realtime STT stream per caller. Emits speech_start, speech_end, partial(text, language),
 * final(text, language), error(err), close.
 */
export class SttStream extends EventEmitter {
    constructor({ apiKey, model, mode, language, sampleRate, encoding = 'linear16', silenceMs, log }) {
        super();
        this.options = { apiKey, model, mode, language, sampleRate, encoding, silenceMs };
        this.log = log;
        this.ws = null;
        this.queue = [];
        this.closed = false;
        this.retries = 0;
    }

    connect() {
        const { apiKey, model, mode, language, sampleRate, encoding, silenceMs } = this.options;
        const query = new URLSearchParams({
            model, mode, language_code: language, stream_type: 'fast', endpointing: 'vad',
            encoding, sample_rate: String(sampleRate), silence_duration_ms: String(silenceMs),
        });
        const ws = new WebSocket(`${STT_URL}?${query}`, { headers: { 'Api-Subscription-Key': apiKey } });
        this.ws = ws;
        ws.on('open', () => {
            this.retries = 0;
            for (const frame of this.queue.splice(0)) ws.send(frame);
        });
        ws.on('message', (raw) => {
            let message;
            try { message = JSON.parse(raw.toString()); } catch { return; }
            switch (message.event) {
                case 'vad.speech_start': this.emit('speech_start'); break;
                case 'vad.speech_end': this.emit('speech_end'); break;
                case 'transcript.partial': this.emit('partial', message.text ?? '', message.language); break;
                case 'transcript.final': this.emit('final', message.text ?? '', message.language); break;
                case 'error':
                    this.log?.warn?.(`[stt] ${message.code}: ${message.message}`);
                    if (message.is_fatal) this.emit('error', new Error(message.message));
                    break;
                default: break;
            }
        });
        ws.on('unexpected-response', (req, res) => {
            let body = '';
            res.on('data', (d) => { body += d; });
            res.on('end', () => this.emit('error', new Error(`STT HTTP ${res.statusCode} ${body.slice(0, 200)}`)));
        });
        ws.on('error', (err) => this.log?.warn?.(`[stt] socket error ${err.message}`));
        ws.on('close', () => {
            if (this.closed) return this.emit('close');
            // reconnect: Sarvam closes idle or long sessions
            if (this.retries++ < 5) setTimeout(() => !this.closed && this.connect(), 200 * this.retries);
            else this.emit('error', new Error('STT connection lost'));
        });
        return this;
    }

    /** @param {Buffer} pcm raw audio at the configured rate and encoding */
    sendAudio(pcm) {
        const frame = JSON.stringify({ event: 'audio_input', audio: pcm.toString('base64') });
        if (this.ws?.readyState === WebSocket.OPEN) this.ws.send(frame);
        else if (this.queue.length < 40) this.queue.push(frame);
    }

    close() {
        this.closed = true;
        try {
            if (this.ws?.readyState === WebSocket.OPEN) this.ws.send(JSON.stringify({ event: 'end' }));
            this.ws?.close();
        } catch { /* already closed */ }
    }
}

/**
 * Streaming TTS. speak() streams sentences of one turn; audio(pcm, turnId) events carry raw PCM16 at sampleRate;
 * done(turnId) fires when the turn's audio is complete. cancel() drops the current turn (Sarvam has no cancel
 * message, so the socket is replaced).
 */
export class TtsStream extends EventEmitter {
    constructor({ apiKey, model, sampleRate, pace, voices, log }) {
        super();
        this.options = { apiKey, model, sampleRate, pace, voices };
        this.log = log;
        this.ws = null;
        this.ready = null;
        this.turnId = null;
        this.voiceKey = null;
        this.pendingFinals = 0;
        this.turnOpen = false;
        this.closed = false;
        this.pinger = null;
    }

    connect() {
        const { apiKey, model } = this.options;
        const ws = new WebSocket(`${TTS_URL}?model=${encodeURIComponent(model)}&send_completion_event=true`, {
            headers: { 'Api-Subscription-Key': apiKey },
        });
        this.ws = ws;
        this.voiceKey = null;
        this.ready = new Promise((resolve, reject) => {
            ws.once('open', resolve);
            ws.once('error', reject);
        }).catch((err) => this.log?.warn?.(`[tts] connect failed ${err.message}`));
        ws.on('message', (raw) => {
            if (ws !== this.ws) return;
            let message;
            try { message = JSON.parse(raw.toString()); } catch { return; }
            if (message.type === 'audio') {
                this.emit('audio', Buffer.from(message.data.audio, 'base64'), this.turnId);
            } else if (message.type === 'event' && message.data?.event_type === 'final') {
                this.pendingFinals = Math.max(0, this.pendingFinals - 1);
                if (this.pendingFinals === 0 && !this.turnOpen && this.turnId != null) {
                    this.emit('done', this.turnId);
                }
            } else if (message.type === 'error') {
                this.log?.warn?.(`[tts] ${JSON.stringify(message.data).slice(0, 200)}`);
                this.emit('tts_error', message.data, this.turnId);
            }
        });
        ws.on('close', () => {
            if (ws === this.ws && !this.closed) {
                // idle timeout or server close: reconnect quietly so the next turn starts warm
                setTimeout(() => !this.closed && ws === this.ws && this.connect(), 100);
            }
        });
        ws.on('error', (err) => this.log?.warn?.(`[tts] socket error ${err.message}`));
        clearInterval(this.pinger);
        this.pinger = setInterval(() => {
            if (this.ws?.readyState === WebSocket.OPEN) this.ws.send(JSON.stringify({ type: 'ping' }));
        }, 20000);
        return this;
    }

    /** Starts a turn; text follows with say() and the turn ends with end(). */
    begin(turnId) {
        this.turnId = turnId;
        this.turnOpen = true;
        this.pendingFinals = 0;
    }

    /**
     * @param {string} text one or more sentences
     * @param {'en'|'enhi'|'hi'} voiceKey
     * @param {boolean} flush synthesize now instead of waiting for more text
     */
    async say(text, voiceKey, flush = true) {
        // count the pending flush before any await, so end() called right after say() waits for this audio
        if (flush) this.pendingFinals++;
        await this.ready;
        const ws = this.ws;
        if (ws?.readyState !== WebSocket.OPEN) {
            this.log?.warn?.('[tts] socket not open; reconnecting');
            this.connect();
            await this.ready;
        }
        const voice = this.options.voices[voiceKey] ?? this.options.voices.en;
        if (voice.model && voice.model !== this.options.model) {
            // Malayalam, Odia and Tamil voices are on another model: the socket is opened for one model
            const old = this.ws;
            this.options.model = voice.model;
            this.connect();
            try { old?.close(); } catch { /* ignore */ }
            await this.ready;
        }
        if (voiceKey !== this.voiceKey) {
            this.ws.send(JSON.stringify({
                type: 'config',
                data: {
                    speaker: voice.speaker,
                    language_code: voice.language_code,
                    pace: this.options.pace,
                    speech_sample_rate: this.options.sampleRate,
                    output_audio_codec: 'linear16',
                    enable_preprocessing: true,
                    min_buffer_size: 30,
                    max_chunk_length: 200,
                },
            }));
            this.voiceKey = voiceKey;
        }
        this.ws.send(JSON.stringify({ type: 'text', data: { text } }));
        if (flush) this.ws.send(JSON.stringify({ type: 'flush' }));
    }

    /** No more text in this turn. */
    end() {
        this.turnOpen = false;
        if (this.pendingFinals === 0 && this.turnId != null) this.emit('done', this.turnId);
    }

    /** Drops the current turn's remaining audio. */
    cancel() {
        const old = this.ws;
        this.turnOpen = false;
        this.pendingFinals = 0;
        this.turnId = null;
        this.connect();
        try { old?.close(); } catch { /* ignore */ }
    }

    close() {
        this.closed = true;
        clearInterval(this.pinger);
        try { this.ws?.close(); } catch { /* ignore */ }
    }
}

/**
 * Synthesizes one short clip (greeting, fillers) and returns the raw PCM16.
 * @returns {Promise<Buffer>}
 */
export function synthesizeClip({ apiKey, model, sampleRate, pace, voice, text }) {
    return new Promise((resolve, reject) => {
        const ws = new WebSocket(`${TTS_URL}?model=${encodeURIComponent(model)}&send_completion_event=true`, {
            headers: { 'Api-Subscription-Key': apiKey },
        });
        const chunks = [];
        const timer = setTimeout(() => { ws.close(); reject(new Error('clip timeout')); }, 20000);
        ws.on('open', () => {
            ws.send(JSON.stringify({ type: 'config', data: { language_code: voice.language_code, speaker: voice.speaker, pace, speech_sample_rate: sampleRate, output_audio_codec: 'linear16', enable_preprocessing: true } }));
            ws.send(JSON.stringify({ type: 'text', data: { text } }));
            ws.send(JSON.stringify({ type: 'flush' }));
        });
        ws.on('message', (raw) => {
            const message = JSON.parse(raw.toString());
            if (message.type === 'audio') chunks.push(Buffer.from(message.data.audio, 'base64'));
            else if (message.type === 'event') { clearTimeout(timer); ws.close(); resolve(Buffer.concat(chunks)); }
            else if (message.type === 'error') { clearTimeout(timer); ws.close(); reject(new Error(JSON.stringify(message.data))); }
        });
        ws.on('error', (err) => { clearTimeout(timer); reject(err); });
    });
}

/** Downsamples PCM16 by an integer factor (24 kHz to 8 kHz for phone lines) with simple averaging. */
export function downsample(pcm, factor) {
    if (factor === 1) return pcm;
    const input = new Int16Array(pcm.buffer, pcm.byteOffset, Math.floor(pcm.length / 2));
    const output = new Int16Array(Math.floor(input.length / factor));
    for (let i = 0; i < output.length; i++) {
        let sum = 0;
        for (let j = 0; j < factor; j++) sum += input[i * factor + j];
        output[i] = Math.round(sum / factor);
    }
    return Buffer.from(output.buffer);
}
