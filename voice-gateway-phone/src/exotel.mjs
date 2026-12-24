// Exotel AgentStream edge: one phone call's WebSocket.
//   Exotel → us : connected, start, media, dtmf, mark, stop
//   us → Exotel : media, mark, clear
// Audio is 16-bit little-endian mono PCM, base64, at the ?sample-rate= of the stream URL (8 kHz by default).
// Exotel ends the stream when sequence_number, chunk or timestamp are sent as numbers, so every field is a string.
import { EventEmitter } from 'node:events';

const FRAME_UNIT = 320;
const TICK_MS = 50;

/**
 * Frame size in bytes. Exotel's pages disagree on the minimum (3,200 bytes, or 100 ms = 1,600 at 8 kHz); 3,200 meets both.
 * @param {number} bytes wanted size
 * @returns {number} the size rounded up to a multiple of 320, at least 320
 */
export function frameSize(bytes) {
    return Math.max(FRAME_UNIT, Math.ceil(bytes / FRAME_UNIT) * FRAME_UNIT);
}

/**
 * Emits: start({callSid, streamSid, from, to, params}), audio(pcm), digit(d), mark(name), stop(reason), close().
 */
export class ExotelCall extends EventEmitter {
    /**
     * @param {object} options
     * @param {import('ws').WebSocket} options.ws the accepted socket
     * @param {number} options.sampleRate audio rate both ways
     * @param {number} [options.frameBytes] bytes per media message
     * @param {number} [options.aheadMs] how much audio may be queued at Exotel ahead of playback
     */
    constructor({ ws, sampleRate = 8000, frameBytes = 3200, aheadMs = 800, log = console }) {
        super();
        this.ws = ws;
        this.sampleRate = sampleRate;
        this.frameBytes = frameSize(frameBytes);
        this.aheadMs = aheadMs;
        this.log = log;
        this.streamSid = null;
        this.sequence = 0;
        this.chunk = 0;
        this.startedAt = Date.now();
        this.queue = Buffer.alloc(0);
        this.lastQueuedAt = 0;
        this.playedUntil = 0;
        this.stopped = false;
        this.timer = setInterval(() => this.pump(), TICK_MS);
        ws.on('message', (data) => this.onMessage(data));
        ws.on('close', () => this.finish('socket closed'));
        ws.on('error', (err) => this.log.warn(`[exotel] socket ${err.message}`));
    }

    onMessage(data) {
        let message;
        try { message = JSON.parse(data.toString()); } catch { return; }
        switch (message.event) {
            case 'start': {
                const s = message.start ?? {};
                this.streamSid = message.stream_sid ?? s.stream_sid ?? s.streamSid;
                this.startedAt = Date.now();
                const rate = Number(s.media_format?.sample_rate);
                if (rate && rate !== this.sampleRate) this.log.warn(`[exotel] stream is ${rate} Hz but ${this.sampleRate} Hz was asked for`);
                this.emit('start', {
                    callSid: s.call_sid ?? s.callSid ?? null, streamSid: this.streamSid,
                    from: s.from ?? null, to: s.to ?? null, params: s.custom_parameters ?? {},
                });
                break;
            }
            case 'media':
                if (message.media?.payload) this.emit('audio', Buffer.from(message.media.payload, 'base64'));
                break;
            case 'dtmf':
                if (message.dtmf?.digit != null) this.emit('digit', String(message.dtmf.digit));
                break;
            case 'mark':
                this.emit('mark', message.mark?.name);
                break;
            case 'stop':
                this.finish(message.stop?.reason ?? 'stop');
                break;
            default:
                break;
        }
    }

    send(event, body) {
        if (this.ws.readyState !== 1 || !this.streamSid) return false;
        this.ws.send(JSON.stringify({ event, stream_sid: this.streamSid, sequence_number: String(++this.sequence), ...body }));
        return true;
    }

    /** Queues agent audio; pump() sends it in even frames, a little ahead of playback. */
    sendAudio(pcm) {
        if (this.stopped || !pcm?.length) return;
        this.queue = this.queue.length ? Buffer.concat([this.queue, pcm]) : pcm;
        this.lastQueuedAt = Date.now();
        this.pump();
    }

    pump() {
        if (!this.streamSid || this.stopped) return;
        const now = Date.now();
        while (this.queue.length) {
            if (Math.max(0, this.playedUntil - now) > this.aheadMs) return;
            let frame;
            if (this.queue.length >= this.frameBytes) {
                frame = this.queue.subarray(0, this.frameBytes);
                this.queue = this.queue.subarray(this.frameBytes);
            } else if (now - this.lastQueuedAt >= 120) {
                // the end of an utterance: pad with silence, because short frames cause gaps
                frame = Buffer.concat([this.queue, Buffer.alloc(this.frameBytes - this.queue.length)]);
                this.queue = Buffer.alloc(0);
            } else {
                return;
            }
            this.send('media', {
                media: { chunk: String(++this.chunk), timestamp: String(now - this.startedAt), payload: Buffer.from(frame).toString('base64') },
            });
            this.playedUntil = Math.max(now, this.playedUntil) + (this.frameBytes / 2 / this.sampleRate) * 1000;
        }
    }

    /** Drops everything not yet heard (the caller interrupted). */
    clearAudio() {
        this.queue = Buffer.alloc(0);
        this.playedUntil = 0;
        this.send('clear', {});
    }

    /** Milliseconds of agent audio the caller has not heard yet. */
    pendingMs() {
        return Math.max(0, this.playedUntil - Date.now()) + (this.queue.length / 2 / this.sampleRate) * 1000;
    }

    /** Ends our side: Exotel then moves to the next step of the flow, or ends the call when there is none. */
    hangUp() {
        if (this.ws.readyState === 1) this.ws.close(1000);
        this.finish('agent ended the call');
    }

    finish(reason) {
        if (this.stopped) return;
        this.stopped = true;
        clearInterval(this.timer);
        this.emit('stop', reason);
    }
}
