// One caller conversation: audio in → Sarvam STT → Agentforce turn → Sarvam TTS → audio out.
// WD Retail additions: a session key passed to the agent every turn (the Apex actions file portal cards under it),
// card polling for the portal, photo upload to a case, and the transcript saved on the case when the call ends.
import { randomUUID } from 'node:crypto';
import { SttStream, TtsStream, downsample } from './sarvam.mjs';
import { classifyTurn } from './fillers.mjs';
import { LANGUAGES, SentenceAssembler, callerLanguage, cleanForSpeech, looksLikeEcho, splitSentences, voiceKeyFor, wordCount } from './text.mjs';

let nextSessionNumber = 1;

export class VoiceSession {
    /**
     * @param {object} options
     * @param {object} options.transport sendJson(obj), sendAudio(pcm, turnId), clearAudio()
     * @param {import('./salesforce.mjs').SalesforceAgent} options.agent
     * @param {object} options.config gateway config
     * @param {object} options.clips pre-synthesized greeting and filler clips (24 kHz PCM16)
     * @param {string} options.channel 'Web voice' or 'Phone'
     * @param {number} options.inputRate caller audio sample rate
     * @param {number} options.outputRate audio rate sent back to the caller
     */
    constructor({ transport, agent, config, clips, channel, inputRate, outputRate, log, onEvent }) {
        this.id = `S${nextSessionNumber++}`;
        this.sessionKey = randomUUID();
        Object.assign(this, { transport, agent, config, clips, channel, inputRate, outputRate, onEvent });
        this.log = {
            info: (m) => log.info(`[${this.id}] ${m}`),
            warn: (m) => log.warn(`[${this.id}] ${m}`),
        };
        this.startedAt = new Date();
        this.agentSessionId = null;
        this.agentReady = null;
        this.turnId = 0;
        this.busy = false;
        this.pending = [];
        this.speakingUntil = 0;
        this.speakingText = '';
        this.greetingKey = config.voice.greetingLanguage === 'hi' ? 'enhi' : 'en';
        this.language = this.greetingKey === 'enhi' ? 'hi' : 'en';
        this.closed = false;
        this.metrics = null;
        this.turns = [];
        this.fillerHistory = [];
    }

    // ---------------------------------------------------------------- lifecycle

    async start() {
        const { sarvam } = this.config;
        this.stt = new SttStream({
            apiKey: sarvam.apiKey, model: sarvam.sttModel, mode: sarvam.sttMode, language: sarvam.sttLanguage,
            sampleRate: this.inputRate, silenceMs: sarvam.sttSilenceMs, log: this.log,
        }).connect();
        this.tts = new TtsStream({
            apiKey: sarvam.apiKey, model: sarvam.ttsModel, sampleRate: this.outputRate, pace: sarvam.ttsPace,
            voices: sarvam.voices, log: this.log,
        }).connect();
        this.stt.on('speech_start', () => this.onSpeechStart());
        this.stt.on('speech_end', () => { this.lastSpeechEnd = Date.now(); this.emit({ type: 'vad', speaking: false }); });
        this.stt.on('partial', (text) => this.onPartial(text));
        this.stt.on('final', (text, language) => this.onFinal(text, language));
        this.stt.on('error', (err) => this.emit({ type: 'error', message: `Speech recognition: ${err.message}` }));
        this.tts.on('audio', (pcm, turnId) => this.onTtsAudio(pcm, turnId));
        this.tts.on('done', (turnId) => this.onTtsDone(turnId));
        this.tts.on('tts_error', () => {
            this.emit({ type: 'error', message: 'The voice could not be played for that answer; it is shown as text.' });
            this.setState('listening');
        });

        // Greet at once from the cached clip, and open the agent session while the greeting plays.
        const greeting = this.config.voice.greeting[this.greetingKey];
        this.playClip(this.clips.greeting[this.greetingKey], 0, greeting);
        this.emit({ type: 'session', sessionKey: this.sessionKey.slice(0, 8), assistant: this.config.voice.assistantName, brand: this.config.voice.brandName });
        this.emit({ type: 'agent_text', text: greeting, turnId: 0 });
        this.turns.push({ user: null, agent: greeting });
        this.setState('speaking');
        this.agentReady = this.agent.startSession()
            .then(({ sessionId }) => {
                this.agentSessionId = sessionId;
                this.log.info(`agent session ready (${Date.now() - this.startedAt}ms)`);
            })
            .catch((err) => {
                this.log.warn(`agent session failed: ${err.message}`);
                this.emit({ type: 'error', message: 'The assistant could not start. Please try again in a moment.' });
            });
        this.cardTimer = setInterval(() => this.pollCards(), 3000);
    }

    async close() {
        if (this.closed) return;
        this.closed = true;
        clearInterval(this.cardTimer);
        clearTimeout(this.fillerTimer);
        clearTimeout(this.longFillerTimer);
        this.stt?.close();
        this.tts?.close();
        await this.agentReady;
        await this.saveTranscript();
        await this.agent.endSession(this.agentSessionId);
        this.log.info(`closed after ${this.turns.length} turns`);
    }

    // ---------------------------------------------------------------- caller audio

    onCallerAudio(pcm) {
        if (!this.closed) this.stt.sendAudio(pcm);
    }

    /** Typed text from the page (fallback when there is no microphone). */
    onCallerText(text) {
        if (!text?.trim()) return;
        this.emit({ type: 'user_final', text, language: 'typed' });
        this.enqueue(text.trim(), null);
    }

    /**
     * A photo from the portal: attached to the caller's case in Salesforce (only a case of the profile verified in
     * this session), then the agent is told so it can acknowledge it by voice.
     */
    async onPhoto({ caseNumber, fileName, base64 }) {
        if (!base64) return;
        this.emit({ type: 'photo_status', state: 'uploading' });
        const result = await this.agent.attachPhoto(this.sessionKey, caseNumber, fileName, base64).catch((err) => ({ error: err.message }));
        if (result.error) {
            this.emit({ type: 'photo_status', state: 'error', message: result.error });
            return;
        }
        this.emit({ type: 'photo_status', state: 'done', caseNumber: result.caseNumber });
        await this.pollCards();
        const note = `I have just added a photo of the product to case ${result.caseNumber}.`;
        this.emit({ type: 'user_final', text: note, language: 'photo' });
        this.enqueue(note, null);
    }

    agentSpeaking() {
        return Date.now() < this.speakingUntil;
    }

    onSpeechStart() {
        this.speechStartedAt = Date.now();
        this.emit({ type: 'vad', speaking: true });
    }

    onPartial(text) {
        if (!text) return;
        this.emit({ type: 'user_partial', text });
        // Barge-in: the caller talks over the agent. Ignore our own voice leaking back (echo) and one-word sounds.
        if (this.agentSpeaking() && wordCount(text) >= this.config.voice.bargeInMinWords && !looksLikeEcho(text, this.speakingText)) {
            this.bargeIn();
        }
    }

    onFinal(text, language) {
        const clean = (text ?? '').trim();
        if (!clean) return;
        if (this.agentSpeaking() && looksLikeEcho(clean, this.speakingText)) {
            this.log.info(`ignored echo: ${clean}`);
            return;
        }
        if (this.agentSpeaking()) this.bargeIn();
        this.language = callerLanguage(language, clean);
        this.emit({ type: 'user_final', text: clean, language, replyLanguage: this.language });
        this.enqueue(clean, this.lastSpeechEnd ?? Date.now());
    }

    bargeIn() {
        this.log.info('barge-in');
        this.transport.clearAudio();
        this.tts.cancel();
        clearTimeout(this.fillerTimer);
        clearTimeout(this.longFillerTimer);
        this.speakingUntil = 0;
        this.interrupted = this.turnId;
        this.onEvent?.(this, { type: 'clear' });
        this.setState('listening');
    }

    // ---------------------------------------------------------------- agent turns

    enqueue(text, speechEnd) {
        if (this.busy) {
            // the caller said more while the agent is still thinking: answer that next, skip the stale reply
            this.pending.push(text);
            this.superseded = this.turnId;
            return;
        }
        this.runTurn(text, speechEnd);
    }

    async runTurn(text, speechEnd) {
        this.busy = true;
        const turnId = ++this.turnId;
        const metrics = { turnId, speechEnd, final: Date.now(), firstAudio: null, firstAgentText: null, agentDone: null, filler: null };
        this.metrics = metrics;
        this.firstRealAudioSent = false;
        this.setState('thinking');
        const filler = classifyTurn(text, this.lastAgentText);
        metrics.fillerKind = filler.kind;
        if (this.config.voice.fillers) this.scheduleFillers(turnId, filler);
        let spokeStreaming = false;
        const assembler = new SentenceAssembler((sentence) => {
            if (this.turnId !== turnId || this.superseded === turnId) return;
            if (!spokeStreaming) { this.tts.begin(turnId); spokeStreaming = true; metrics.firstAgentText ??= Date.now(); }
            this.speak(sentence);
        });
        try {
            await this.agentReady;
            if (!this.agentSessionId && this.agent.mode !== 'action') throw new Error('no agent session');
            const replyLanguage = LANGUAGES[this.language] ?? LANGUAGES.en;
            const result = await this.agent.turn(this.agentSessionId, text, (chunk) => assembler.push(chunk),
                { caller_language: replyLanguage, session_key: this.sessionKey });
            this.agentSessionId = result.sessionId ?? this.agentSessionId;
            metrics.agentDone = Date.now();
            metrics.firstAgentText ??= metrics.agentDone;
            const reply = result.text?.trim() || (this.language === 'en' ? 'Sorry, I could not get that. Could you say it again?' : 'माफ़ कीजिए, मैं समझ नहीं पाई। क्या आप दोबारा बोलेंगे?');
            const stale = this.superseded === turnId || this.interrupted === turnId;
            this.emit({ type: 'agent_text', text: reply, turnId, stale });
            if (!stale) this.lastAgentText = reply;
            this.turns.push({ user: text, agent: reply });
            if (!stale) {
                if (spokeStreaming) {
                    assembler.end();
                } else {
                    this.tts.begin(turnId);
                    for (const sentence of splitSentences(cleanForSpeech(reply))) this.speak(sentence);
                }
                this.tts.end();
            }
            this.pollCards();
        } catch (err) {
            this.log.warn(`turn failed: ${err.message}`);
            this.emit({ type: 'error', message: 'The assistant had a problem answering. Please say that again.' });
            clearTimeout(this.fillerTimer);
            clearTimeout(this.longFillerTimer);
            this.setState('listening');
        } finally {
            this.busy = false;
            if (this.pending.length) {
                const next = this.pending.splice(0).join(' ');
                this.runTurn(next, Date.now());
            }
        }
    }

    speak(sentence) {
        const text = cleanForSpeech(sentence);
        if (!text) return;
        this.speakingText = `${this.speakingText} ${text}`.slice(-600);
        this.tts.say(text, voiceKeyFor(text, this.language)).catch((err) => this.log.warn(`tts say failed ${err.message}`));
    }

    /**
     * Plays a filler that fits the turn (see fillers.mjs) if the answer has not started by then, and for slow turns
     * a second "still working" line.
     */
    scheduleFillers(turnId, filler) {
        clearTimeout(this.fillerTimer);
        clearTimeout(this.longFillerTimer);
        const bank = this.clips.fillerBank;
        if (!bank || filler.first == null) return;
        const speechEnd = this.metrics?.speechEnd ?? Date.now();
        const play = (kind, mark) => {
            if (this.turnId !== turnId || this.firstRealAudioSent || this.interrupted === turnId) return;
            const clip = bank.pick(kind, this.language, this.fillerHistory);
            if (!clip) return;
            if (mark) this.metrics.filler = Date.now();
            this.playClip(clip.pcm, turnId, clip.text);
        };
        // timings count from when the caller stopped talking, not from when the transcript arrived
        this.fillerTimer = setTimeout(() => play(filler.kind, true), Math.max(0, filler.first - (Date.now() - speechEnd)));
        if (filler.long != null) {
            this.longFillerTimer = setTimeout(() => play('long', false), Math.max(0, filler.long - (Date.now() - speechEnd)));
        }
    }

    // ---------------------------------------------------------------- audio out

    playClip(pcm24k, turnId, text) {
        if (!pcm24k) return;
        const pcm = downsample(pcm24k, 24000 / this.outputRate);
        this.sendAudio(pcm, turnId);
        if (text) this.speakingText = `${this.speakingText} ${text}`.slice(-600);
    }

    onTtsAudio(pcm, turnId) {
        if (turnId == null || turnId !== this.turnId || this.interrupted === turnId) return;
        if (!this.firstRealAudioSent) {
            this.firstRealAudioSent = true;
            clearTimeout(this.fillerTimer);
            clearTimeout(this.longFillerTimer);
            if (this.metrics?.turnId === turnId) this.metrics.firstAudio = Date.now();
        }
        this.setState('speaking');
        this.sendAudio(pcm, turnId);
    }

    onTtsDone(turnId) {
        const m = this.metrics;
        if (!m || m.turnId !== turnId) return;
        const summary = {
            type: 'metrics',
            turnId,
            // caller stopped talking → transcript ready
            sttMs: m.speechEnd ? m.final - m.speechEnd : null,
            // transcript → first agent text
            agentMs: m.firstAgentText - m.final,
            // first agent text → first audio
            ttsMs: m.firstAudio ? m.firstAudio - m.firstAgentText : null,
            // caller stopped talking → first audio of the answer
            responseMs: m.firstAudio ? m.firstAudio - (m.speechEnd ?? m.final) : null,
            // caller stopped talking → filler played, and which kind was chosen
            fillerMs: m.filler && m.speechEnd ? m.filler - m.speechEnd : null,
            fillerKind: m.fillerKind,
        };
        this.log.info(`turn ${turnId}: stt ${summary.sttMs}ms, agent ${summary.agentMs}ms, tts ${summary.ttsMs}ms, response ${summary.responseMs}ms, filler ${m.fillerKind}${summary.fillerMs ? ` at ${summary.fillerMs}ms` : ' (not needed)'}`);
        this.emit(summary);
        const remaining = Math.max(0, this.speakingUntil - Date.now());
        setTimeout(() => { if (!this.busy && !this.agentSpeaking()) { this.setState('listening'); this.speakingText = ''; } }, remaining + 150);
    }

    sendAudio(pcm, turnId) {
        if (this.closed || !pcm?.length) return;
        const durationMs = (pcm.length / 2 / this.outputRate) * 1000;
        this.speakingUntil = Math.max(Date.now(), this.speakingUntil) + durationMs;
        this.transport.sendAudio(pcm, turnId);
    }

    // ---------------------------------------------------------------- page events

    /** Portal cards (and the demo OTP text) the agent's actions filed for this session. */
    async pollCards() {
        if (this.closed || this.polling) return;
        this.polling = true;
        try {
            for (const event of await this.agent.takeEvents(this.sessionKey)) {
                if (event.type === 'sms') this.emit({ type: 'sms', text: event.data?.text, otp: event.data?.otp, from: event.data?.from ?? this.config.voice.smsSender });
                else this.emit({ type: 'card', card: event });
            }
        } catch (err) {
            this.log.warn(`cards: ${err.message}`);
        } finally {
            this.polling = false;
        }
    }

    /** Saves the transcript on the cases created or changed in this call (and on the verification). */
    async saveTranscript() {
        const lines = [];
        for (const turn of this.turns) {
            if (turn.user) lines.push(`Caller: ${turn.user}`);
            if (turn.agent) lines.push(`${this.config.voice.assistantName}: ${turn.agent}`);
        }
        if (this.turns.filter((t) => t.user).length === 0) return;
        try {
            const cases = await this.agent.saveTranscript(this.sessionKey, lines.join('\n'));
            if (cases.length) this.log.info(`transcript saved on case ${cases.join(', ')}`);
        } catch (err) {
            this.log.warn(`transcript not saved: ${err.message}`);
        }
    }

    setState(state) {
        if (state === this.state) return;
        this.state = state;
        this.emit({ type: 'state', state });
    }

    emit(event) {
        this.transport.sendJson(event);
        this.onEvent?.(this, event);
    }
}
