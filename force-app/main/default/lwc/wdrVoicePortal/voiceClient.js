/**
 * Browser side of the voice assistant: microphone → gateway (16 kHz PCM16) and gateway audio → speaker.
 * Plain ES module with no Salesforce dependency, so the LWC and the gateway's local test page share it.
 *
 * Gateway protocol: binary up = PCM16 LE mono 16 kHz; binary down = [uint32 LE turnId][PCM16 LE mono at outputRate];
 * JSON events both ways (see the gateway's src/server.mjs).
 */
const CAPTURE_RATE = 16000;

export class VoiceClient {
    /**
     * @param {object} options
     * @param {string} options.url wss:// gateway URL
     * @param {(event: object) => void} options.onEvent gateway events (state, transcripts, sms, metrics, errors)
     * @param {(level: number) => void} [options.onLevel] microphone level 0..1, about 8 times a second
     * @param {(open: boolean) => void} [options.onConnection]
     */
    constructor({ url, onEvent, onLevel, onConnection }) {
        this.url = url;
        this.onEvent = onEvent;
        this.onLevel = onLevel;
        this.onConnection = onConnection;
        this.outputRate = 24000;
        this.sources = new Set();
        this.nextTime = 0;
        this.muted = false;
    }

    /** Opens the microphone and the gateway connection. Call from a click (browsers need a user gesture). */
    async start() {
        // the microphone is optional: without it the caller can still type and hear the answers
        try {
            this.stream = await navigator.mediaDevices.getUserMedia({
                audio: { echoCancellation: true, noiseSuppression: true, autoGainControl: true, channelCount: 1 }
            });
        } catch (error) {
            this.micError = error;
        }
        const Ctx = window.AudioContext || window.webkitAudioContext;
        this.playContext = new Ctx();
        try {
            this.captureContext = new Ctx({ sampleRate: CAPTURE_RATE });
        } catch (e) {
            this.captureContext = new Ctx();
        }
        await Promise.all([this.playContext.resume(), this.captureContext.resume()]);

        this.ws = new WebSocket(this.url);
        this.ws.binaryType = 'arraybuffer';
        this.ws.onopen = () => this.onConnection && this.onConnection(true);
        this.ws.onclose = () => {
            this.onConnection && this.onConnection(false);
            this.stopPlayback();
        };
        this.ws.onerror = () => this.onEvent({ type: 'error', message: 'Could not reach the voice service.' });
        this.ws.onmessage = (message) => this.handleMessage(message.data);

        if (!this.stream) return;
        const source = this.captureContext.createMediaStreamSource(this.stream);
        // ScriptProcessor (not AudioWorklet) because worklet modules cannot load under the site's script policy
        this.processor = this.captureContext.createScriptProcessor(2048, 1, 1);
        const silent = this.captureContext.createGain();
        silent.gain.value = 0;
        let levelTick = 0;
        this.processor.onaudioprocess = (event) => {
            const input = event.inputBuffer.getChannelData(0);
            if (++levelTick % 2 === 0 && this.onLevel) {
                let sum = 0;
                for (let i = 0; i < input.length; i += 4) sum += input[i] * input[i];
                this.onLevel(Math.min(1, Math.sqrt(sum / (input.length / 4)) * 6));
            }
            if (!this.ws || this.ws.readyState !== 1) return;
            const samples = this.captureContext.sampleRate === CAPTURE_RATE
                ? input
                : resample(input, this.captureContext.sampleRate, CAPTURE_RATE);
            const pcm = new Int16Array(samples.length);
            if (!this.muted) {
                for (let i = 0; i < samples.length; i++) {
                    const s = Math.max(-1, Math.min(1, samples[i]));
                    pcm[i] = s < 0 ? s * 0x8000 : s * 0x7fff;
                }
            }
            this.ws.send(pcm.buffer);
        };
        source.connect(this.processor);
        this.processor.connect(silent);
        silent.connect(this.captureContext.destination);
    }

    handleMessage(data) {
        if (data instanceof ArrayBuffer) {
            this.play(data);
            return;
        }
        let event;
        try {
            event = JSON.parse(data);
        } catch (e) {
            return;
        }
        if (event.type === 'hello' && event.outputRate) this.outputRate = event.outputRate;
        if (event.type === 'clear') this.stopPlayback();
        this.onEvent(event);
    }

    play(buffer) {
        const count = (buffer.byteLength - 4) >> 1;
        if (count <= 0) return;
        const pcm = new Int16Array(buffer, 4, count);
        const audio = this.playContext.createBuffer(1, count, this.outputRate);
        const channel = audio.getChannelData(0);
        for (let i = 0; i < count; i++) channel[i] = pcm[i] / 0x8000;
        const node = this.playContext.createBufferSource();
        node.buffer = audio;
        node.connect(this.playContext.destination);
        const now = this.playContext.currentTime;
        const at = Math.max(now + 0.04, this.nextTime);
        node.start(at);
        this.nextTime = at + audio.duration;
        this.sources.add(node);
        node.onended = () => this.sources.delete(node);
    }

    /** Stops the agent's voice at once (barge-in). */
    stopPlayback() {
        this.sources.forEach((node) => {
            try {
                node.stop();
            } catch (e) {
                // already stopped
            }
        });
        this.sources.clear();
        this.nextTime = 0;
    }

    /** True while the agent's voice is still playing. */
    isPlaying() {
        return this.playContext && this.nextTime > this.playContext.currentTime;
    }

    /** @param {string} text typed instead of spoken */
    sendText(text) {
        this.send({ type: 'text', text });
    }

    /** @param {object} message any JSON message for the gateway (for example a photo) */
    send(message) {
        if (this.ws && this.ws.readyState === 1) this.ws.send(JSON.stringify(message));
    }

    setMuted(muted) {
        this.muted = muted;
    }

    async stop() {
        try {
            if (this.ws && this.ws.readyState === 1) this.ws.send(JSON.stringify({ type: 'hangup' }));
            if (this.ws) this.ws.close();
        } catch (e) {
            // closing anyway
        }
        this.stopPlayback();
        if (this.processor) this.processor.disconnect();
        if (this.stream) this.stream.getTracks().forEach((track) => track.stop());
        await Promise.all([
            this.captureContext && this.captureContext.close().catch(() => {}),
            this.playContext && this.playContext.close().catch(() => {})
        ]);
    }
}

function resample(input, fromRate, toRate) {
    const ratio = fromRate / toRate;
    const output = new Float32Array(Math.floor(input.length / ratio));
    for (let i = 0; i < output.length; i++) {
        const position = i * ratio;
        const index = Math.floor(position);
        const next = Math.min(index + 1, input.length - 1);
        output[i] = input[index] + (input[next] - input[index]) * (position - index);
    }
    return output;
}
