// One phone conversation with the Agentforce engine: caller audio → Sarvam STT → Agentforce turn → Sarvam TTS → phone.
// Works for both directions. Another engine (for example Gemini Live) only has to offer the same start(), onCallerAudio(),
// onDigit() and close().
import { randomUUID } from 'node:crypto';
import { SttStream, TtsStream, downsample } from './sarvam.mjs';
import { classifyTurn } from './fillers.mjs';
import { LANGUAGES, SentenceAssembler, callerLanguage, cleanForSpeech, looksLikeEcho, saidYes, splitSentences, voiceKeyFor, withoutEcho, wordCount } from './text.mjs';

const GOODBYE = /\b(good ?bye|bye|have a (great|good|nice|lovely|wonderful) (day|evening|one))\b|अलविदा|(आपका|आप का) दिन (शुभ|अच्छा)|शुभ दिन|नमस्कार|\bdin shubh\b/i;
// an 8-digit case number, read digit by digit or not: the caller must hear it
const CASE_NUMBER = /\d(?:\s?\d){7}/;
// how long after the assistant stops its echo can still arrive as text
const ECHO_MS = 6000;
let nextSessionNumber = 1;

export class PhoneSession {
    /**
     * @param {object} options
     * @param {import('./exotel.mjs').ExotelCall} options.line the phone line
     * @param {import('./salesforce.mjs').SalesforceAgent} options.agent
     * @param {import('./phone.mjs').PhoneService} options.phone
     * @param {object} options.speech {speaker, fillerBank, lines}
     * @param {{callSid: string, from: string, callId: string|null}} options.call
     */
    constructor({ line, agent, phone, speech, config, call, log }) {
        this.id = `C${nextSessionNumber++}`;
        this.sessionKey = randomUUID();
        Object.assign(this, { line, agent, phone, speech, config, call });
        this.log = { info: (m) => log.info(`[${this.id}] ${m}`), warn: (m) => log.warn(`[${this.id}] ${m}`) };
        this.rate = config.exotel.sampleRate;
        this.language = config.voice.greetingLanguage;
        this.lines = speech.lines[this.language];
        this.startedAt = Date.now();
        this.turnId = 0;
        this.busy = false;
        this.pending = [];
        this.turns = [];
        this.speakingText = '';
        this.recentSpeech = [];
        this.clearedAt = 0;
        this.fillerHistory = [];
        this.digits = '';
        this.closed = false;
        this.context = null;
        this.contextSent = false;
        this.identityConfirmed = false;
        this.idlePrompts = 0;
        this.lastActivity = Date.now();
        this.responseTimes = [];
        this.outcome = 'caller hung up';
    }

    // ---------------------------------------------------------------- lifecycle

    async start() {
        const { sarvam } = this.config;
        const outgoing = Boolean(this.call.callId);
        // an incoming caller hears this at once, while Salesforce looks up the number
        if (!outgoing) this.sayLine(this.lines.intro);
        this.stt = new SttStream({
            apiKey: sarvam.apiKey, model: sarvam.sttModel, mode: sarvam.sttMode, language: sarvam.sttLanguage,
            sampleRate: this.rate, silenceMs: sarvam.sttSilenceMs, log: this.log,
        }).connect();
        this.tts = new TtsStream({
            apiKey: sarvam.apiKey, model: sarvam.ttsModel, sampleRate: this.rate, pace: sarvam.ttsPace, voices: sarvam.voices, log: this.log,
        }).connect();
        this.stt.on('speech_start', () => this.touch());
        this.stt.on('speech_end', () => { this.lastSpeechEnd = Date.now(); this.touch(); });
        this.stt.on('partial', (text) => this.onPartial(text));
        this.stt.on('final', (text, language) => this.onFinal(text, language));
        this.stt.on('error', (err) => this.fail(`speech recognition: ${err.message}`));
        this.tts.on('audio', (pcm, turnId) => this.onTtsAudio(pcm, turnId));
        this.tts.on('done', (turnId) => this.onTtsDone(turnId));
        this.tts.on('tts_error', (data) => this.log.warn(`speech failed: ${JSON.stringify(data).slice(0, 200)}`));

        this.agentReady = this.agent.takeSession().then(({ sessionId }) => {
            this.agentSessionId = sessionId;
            this.log.info(`agent ready after ${Date.now() - this.startedAt}ms`);
        }).catch((err) => { this.agentError = err; });

        // turns wait for this, because the caller may speak before Salesforce has looked up the number
        this.contextReady = this.phone.start({ sessionKey: this.sessionKey, callSid: this.call.callSid, from: this.call.from, callId: this.call.callId })
            .then((context) => { this.context = context; });
        try {
            await this.contextReady;
        } catch (err) {
            this.log.warn(`Salesforce call start failed: ${err.message}`);
            await this.fail('Salesforce did not answer');
            return;
        }
        const c = this.context;
        this.identityConfirmed = c.identityConfirmed === true;
        this.log.info(`${c.direction} call ${c.callName}: ${c.match}${c.questions?.length ? `, to ask: ${c.questions.map((q) => q.key).join(', ')}` : ''}`);
        if (c.direction === 'Outbound') this.sayLine(this.lines.outgoing(c.firstName));
        else if (c.match === 'single') this.sayLine(this.lines.known(c.firstName));
        else if (c.match === 'several') this.sayLine(this.lines.family);
        else this.sayLine(this.lines.unknown);
        this.idleTimer = setInterval(() => this.checkIdle(), 1000);
        this.maxTimer = setTimeout(() => this.endCall('maximum call length'), this.config.dialer.maxCallSeconds * 1000);
    }

    /** Ends the conversation and saves it. Safe to call more than once. */
    async close(reason) {
        if (this.closed) return;
        this.closed = true;
        clearInterval(this.idleTimer);
        for (const timer of [this.maxTimer, this.fillerTimer, this.longFillerTimer, this.digitTimer, this.hangTimer]) clearTimeout(timer);
        this.stt?.close();
        this.tts?.close();
        await this.agentReady;
        const seconds = Math.round((Date.now() - this.startedAt) / 1000);
        if (this.context?.callId) {
            const transcript = this.turns.flatMap((t) => [t.user && `Caller: ${t.user}`, t.agent && `${this.config.voice.assistantName}: ${t.agent}`]).filter(Boolean).join('\n');
            try {
                const saved = await this.phone.finish({ callId: this.context.callId, sessionKey: this.sessionKey, transcript, seconds, outcome: this.outcome });
                this.log.info(`saved: ${saved.status}${saved.cases?.length ? `, transcript on case ${saved.cases.join(', ')}` : ''}`);
            } catch (err) {
                this.log.warn(`call not saved: ${err.message}`);
            }
        }
        await this.agent.endSession(this.agentSessionId);
        const times = this.responseTimes;
        const average = times.length ? Math.round(times.reduce((a, b) => a + b, 0) / times.length) : null;
        this.log.info(`ended after ${seconds}s (${reason}); ${times.length} spoken replies, average ${average ?? '-'}ms, slowest ${times.length ? Math.max(...times) : '-'}ms`);
    }

    /** A fault: apologise, then end the call. */
    async fail(reason) {
        if (this.closed || this.ending) return;
        this.log.warn(reason);
        this.outcome = `technical problem: ${reason}`.slice(0, 200);
        this.tts?.cancel();
        await this.sayLine(this.lines.trouble);
        this.endCall('technical problem', true);
    }

    /** Hangs up once the caller has heard everything. */
    endCall(reason, keepOutcome = false) {
        if (this.closed || this.ending) return;
        this.ending = true;
        if (!keepOutcome) this.outcome = reason;
        const wait = () => {
            if (this.closed) return;
            const left = this.line.pendingMs();
            if (left > 0) { this.hangTimer = setTimeout(wait, left + 100); return; }
            this.line.hangUp();
        };
        this.hangTimer = setTimeout(wait, 300);
    }

    touch() {
        this.lastActivity = Date.now();
    }

    async checkIdle() {
        if (this.busy || this.ending || this.line.pendingMs() > 0) { this.touch(); return; }
        if (Date.now() - this.lastActivity < this.config.voice.idleSeconds * 1000) return;
        this.touch();
        if (this.idlePrompts++ < 2) {
            await this.sayLine(this.lines.idle);
        } else {
            await this.sayLine(this.lines.bye);
            this.endCall('caller was silent');
        }
    }

    // ---------------------------------------------------------------- caller

    onCallerAudio(pcm) {
        if (!this.closed) this.stt?.sendAudio(pcm);
    }

    /** Keypad digits: collected until # or a two-second pause, then passed on as one answer. */
    onDigit(digit) {
        this.touch();
        clearTimeout(this.digitTimer);
        const send = () => {
            const digits = this.digits;
            this.digits = '';
            if (digits) this.enqueue(`I typed ${digits} on the keypad.`, Date.now());
        };
        if (digit === '#') { send(); return; }
        if (/^\d$/.test(digit)) this.digits += digit;
        this.digitTimer = setTimeout(send, 2000);
    }

    /** Remembers what was said, so its echo from a phone on loudspeaker is not taken for the caller. */
    noteSpoken(text, filler = false) {
        this.speakingText = `${this.speakingText} ${text}`.slice(-600);
        this.recentSpeech = [...(this.echoPossible() ? this.recentSpeech : []), { text, filler }].slice(-12);
    }

    /** The recogniser delivers an echo up to a few seconds after the assistant has stopped. */
    echoPossible() {
        return this.speaking() || this.busy === true || Date.now() - Math.max(this.line.playedUntil, this.clearedAt) < ECHO_MS;
    }

    speaking() {
        return this.line.pendingMs() > 0;
    }

    onPartial(text) {
        this.touch();
        if (!text || !this.speaking() || looksLikeEcho(text, this.speakingText)) return;
        if (wordCount(withoutEcho(text, this.recentSpeech)) >= this.config.voice.bargeInMinWords) this.bargeIn();
    }

    onFinal(text, language) {
        const heard = (text ?? '').trim();
        if (!heard || this.ending) return;
        const clean = this.echoPossible() ? withoutEcho(heard, this.recentSpeech) : heard;
        if (clean !== heard) this.log.info(`ignored echo: ${heard}`);
        if (!clean) return;
        this.idlePrompts = 0;
        this.touch();
        if (this.speaking() && looksLikeEcho(clean, this.speakingText)) { this.log.info(`ignored echo: ${clean}`); return; }
        if (this.speaking()) this.bargeIn();
        this.language = callerLanguage(language, clean);
        this.enqueue(clean, this.lastSpeechEnd ?? Date.now());
    }

    bargeIn() {
        this.log.info('caller interrupted');
        this.line.clearAudio();
        this.clearedAt = Date.now();
        this.tts.cancel();
        clearTimeout(this.fillerTimer);
        clearTimeout(this.longFillerTimer);
        // interrupting only a "one moment" filler does not cancel the answer still being prepared
        if (!this.busy || this.firstRealAudioSent) this.interrupted = this.turnId;
        this.runAfterSpeech();
    }

    // ---------------------------------------------------------------- agent turns

    enqueue(text, speechEnd) {
        this.log.info(`caller: ${text}`);
        if (this.busy) {
            // the caller said more while the agent is thinking: answer that next, skip the stale reply
            this.pending.push(text);
            this.superseded = this.turnId;
            return;
        }
        this.runTurn(text, speechEnd);
    }

    /** Name check on a matched number: a yes, or the first name itself, unlocks the customer's data in Salesforce. */
    async checkIdentity(text) {
        this.nameTurn = false;
        const c = this.context;
        if (this.identityConfirmed || c?.match !== 'single') return;
        const named = c.firstName && text.toLowerCase().includes(c.firstName.toLowerCase()) && !/\b(not|no|isn't)\b|नहीं/i.test(text);
        if (!saidYes(text) && !named) return;
        const result = await this.phone.confirmIdentity(c.callId);
        this.identityConfirmed = result?.confirmed === true;
        // this yes answered "Am I speaking with ...?", so it must not count as a yes to log or save something
        this.nameTurn = this.identityConfirmed;
        if (this.identityConfirmed) this.log.info('name confirmed');
    }

    /** What the agent knows about this call: stable facts once, per-turn facts every time. */
    variables(text) {
        const c = this.context;
        const perTurn = {
            caller_language: LANGUAGES[this.language] ?? LANGUAGES.en,
            session_key: this.sessionKey,
            identity_confirmed: this.identityConfirmed ? 'yes' : 'no',
            caller_said_yes: saidYes(text) && !this.nameTurn ? 'yes' : 'no',
        };
        if (this.contextSent) return perTurn;
        return {
            ...perTurn,
            call_direction: c.direction === 'Outbound' ? 'outgoing' : 'incoming',
            number_match: c.match,
            phone_call_id: c.callId,
            verification_id: c.verificationId ?? '',
            customer_id: c.customerId ?? '',
            customer_name: c.firstName ?? '',
            call_brief: c.brief ?? '',
            open_questions: (c.questions ?? []).filter((q) => q.answer == null).map((q) => `${q.ask} (${q.key})`).join('; '),
        };
    }

    async runTurn(text, speechEnd) {
        this.busy = true;
        const turnId = ++this.turnId;
        const metrics = { turnId, speechEnd, final: Date.now() };
        this.metrics = metrics;
        this.firstRealAudioSent = false;
        const filler = classifyTurn(text, this.lastAgentText);
        if (this.config.voice.fillers) this.scheduleFillers(turnId, filler);
        let streaming = false;
        const assembler = new SentenceAssembler((sentence) => {
            if (this.turnId !== turnId || this.superseded === turnId || this.interrupted === turnId) return;
            if (!streaming) { this.tts.begin(turnId); streaming = true; metrics.firstText ??= Date.now(); }
            this.speak(sentence);
        });
        try {
            await this.contextReady;
            const [, identity] = await Promise.allSettled([this.agentReady, this.checkIdentity(text)]);
            if (identity.status === 'rejected') this.log.warn(`name check: ${identity.reason?.message}`);
            if (this.agentError) throw this.agentError;
            const result = await this.agent.turn(this.agentSessionId, text, (chunk) => assembler.push(chunk), this.variables(text));
            this.contextSent = true;
            metrics.agentDone = Date.now();
            metrics.firstText ??= metrics.agentDone;
            const reply = result.text?.trim() || (this.language === 'hi' ? 'माफ़ कीजिए, मैं समझ नहीं पाई। क्या आप दोबारा बोलेंगे?' : 'Sorry, I could not get that. Could you say it again?');
            // a case number is still spoken when the caller talked meanwhile; what they said is answered right after
            const mustHear = this.superseded === turnId && this.interrupted !== turnId && CASE_NUMBER.test(reply) && !streaming;
            const stale = (this.superseded === turnId && !mustHear) || this.interrupted === turnId;
            this.log.info(`agent${stale ? ' (not heard in full)' : ''}: ${reply}`);
            this.turns.push({ user: text, agent: reply });
            if (!stale) {
                this.lastAgentText = reply;
                if (streaming) {
                    assembler.end();
                } else {
                    this.tts.begin(turnId);
                    for (const sentence of splitSentences(cleanForSpeech(reply))) this.speak(sentence);
                }
                if (mustHear) this.afterSpeech = true;
                this.tts.end();
                this.saidGoodbye = GOODBYE.test(reply) && !/\?\s*$/.test(reply);
            }
            this.failures = 0;
        } catch (err) {
            this.log.warn(`turn failed: ${err.message}`);
            clearTimeout(this.fillerTimer);
            clearTimeout(this.longFillerTimer);
            this.failures = (this.failures ?? 0) + 1;
            if (this.failures >= 2 || this.agentError) await this.fail('the agent did not answer');
            else {
                this.tts.begin(turnId);
                this.speak(this.language === 'hi' ? 'माफ़ कीजिए, क्या आप दोबारा बोलेंगे?' : 'Sorry, could you please say that again?');
                this.tts.end();
            }
        } finally {
            this.touch();
            if (!this.afterSpeech) this.nextTurn();
        }
    }

    /** Answers what the caller said while the agent was thinking, if anything. */
    nextTurn() {
        this.busy = false;
        if (this.pending.length && !this.closed) this.runTurn(this.pending.splice(0).join(' '), Date.now());
    }

    /** The case number was heard, or the caller interrupted it: go on. */
    runAfterSpeech() {
        if (!this.afterSpeech) return;
        this.afterSpeech = false;
        this.nextTurn();
    }

    // ---------------------------------------------------------------- speech out

    speak(sentence) {
        const text = cleanForSpeech(sentence);
        if (!text) return;
        this.noteSpoken(text);
        this.tts.say(text, voiceKeyFor(text, this.language)).catch((err) => this.log.warn(`speech: ${err.message}`));
    }

    /** A fixed line of the gateway; lines are spoken in the order they are asked for. */
    sayLine(text) {
        this.turns.push({ agent: text });
        this.lastAgentText = text;
        const clip = this.speech.speaker.clip(text, this.lines === this.speech.lines.hi ? 'hi' : 'en');
        this.lineQueue = (this.lineQueue ?? Promise.resolve()).then(() => clip).then((pcm) => this.playClip(pcm, text))
            .catch((err) => this.log.warn(`line not spoken: ${err.message}`));
        return this.lineQueue;
    }

    playClip(pcm24k, text, filler = false) {
        if (this.closed || !pcm24k) return;
        this.noteSpoken(text, filler);
        this.line.sendAudio(downsample(pcm24k, 24000 / this.rate));
    }

    scheduleFillers(turnId, filler) {
        clearTimeout(this.fillerTimer);
        clearTimeout(this.longFillerTimer);
        if (filler.first == null) return;
        // there is no OTP step on the phone: digits are an order or case number to look up
        const kind = filler.kind.startsWith('otp') ? 'lookup' : filler.kind;
        const waited = Date.now() - (this.metrics.speechEnd ?? Date.now());
        const play = (which) => {
            if (this.turnId !== turnId || this.firstRealAudioSent || this.interrupted === turnId || this.closed) return;
            const clip = this.speech.fillerBank.pick(which, this.language, this.fillerHistory);
            if (clip) this.playClip(clip.pcm, clip.text, true);
        };
        this.fillerTimer = setTimeout(() => play(kind), Math.max(0, filler.first - waited));
        if (filler.long != null) this.longFillerTimer = setTimeout(() => play('long'), Math.max(0, filler.long - waited));
    }

    onTtsAudio(pcm, turnId) {
        if (this.closed || turnId == null || turnId !== this.turnId || this.interrupted === turnId) return;
        if (!this.firstRealAudioSent) {
            this.firstRealAudioSent = true;
            clearTimeout(this.fillerTimer);
            clearTimeout(this.longFillerTimer);
            if (this.metrics?.turnId === turnId) this.metrics.firstAudio = Date.now();
        }
        this.touch();
        this.line.sendAudio(pcm);
    }

    onTtsDone(turnId) {
        if (this.afterSpeech && turnId === this.turnId) setTimeout(() => this.runAfterSpeech(), this.line.pendingMs());
        const m = this.metrics;
        if (!m || m.turnId !== turnId || !m.firstAudio) return;
        // from the end of the caller's speech (as Sarvam reports it) to the first word of the real answer
        const response = m.firstAudio - (m.speechEnd ?? m.final);
        this.responseTimes.push(response);
        this.log.info(`reply ${turnId}: ${response}ms (agent ${m.firstText - m.final}ms, speech ${m.firstAudio - m.firstText}ms)`);
        if (this.saidGoodbye) this.endCall('completed');
        setTimeout(() => { if (!this.busy && !this.speaking()) this.speakingText = ''; }, this.line.pendingMs() + 150);
    }
}
