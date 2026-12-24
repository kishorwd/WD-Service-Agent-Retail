// Fixed lines spoken by the gateway itself. They play at once, without waiting for the agent.
import { synthesizeClip } from './sarvam.mjs';
import { trimSilence } from './fillers.mjs';

/** Line texts per greeting language (en, hi = Hinglish). */
export function lines({ assistantName: a, brandName: b }) {
    return {
        en: {
            intro: `Thank you for calling ${b}. I'm ${a}, an AI assistant.`,
            known: (name) => `Am I speaking with ${name}?`,
            unknown: 'You can talk to me in English, Hindi or your own language. May I have your name, and how can I help you today?',
            family: 'You can talk to me in English, Hindi or your own language. May I have your name, please?',
            outgoing: (name) => `Hello, this is ${a}, an AI assistant calling from ${b}. Am I speaking with ${name}?`,
            idle: 'Hello, are you still there?',
            bye: `I can't hear you, so I'll end the call now. Please call us again any time. Goodbye.`,
            trouble: 'Sorry, I am having a technical problem right now. Please call us again in a little while. Goodbye.',
        },
        hi: {
            intro: `${b} में call करने के लिए धन्यवाद। मैं ${a} हूँ, एक AI assistant.`,
            known: (name) => `क्या मेरी बात ${name} जी से हो रही है?`,
            unknown: 'आप English, हिंदी या अपनी भाषा में बात कर सकते हैं। अपना नाम बताइए, और मैं आपकी क्या मदद कर सकती हूँ?',
            family: 'आप English, हिंदी या अपनी भाषा में बात कर सकते हैं। कृपया अपना नाम बताइए।',
            outgoing: (name) => `नमस्ते, मैं ${b} से ${a} बोल रही हूँ, एक AI assistant. क्या मेरी बात ${name} जी से हो रही है?`,
            idle: 'Hello, क्या आप line पर हैं?',
            bye: 'मुझे आपकी आवाज़ नहीं आ रही, इसलिए अभी call समाप्त कर रही हूँ। आप कभी भी दोबारा call कर सकते हैं। धन्यवाद।',
            trouble: 'माफ़ कीजिए, अभी एक technical problem है। कृपया थोड़ी देर बाद दोबारा call कीजिए। धन्यवाद।',
        },
    };
}

/** Synthesizes lines once and keeps them in memory (24 kHz PCM16). */
export class Speaker {
    constructor({ sarvam, log }) {
        this.sarvam = sarvam;
        this.log = log;
        this.cache = new Map();
    }

    /** @returns {Promise<Buffer>} */
    clip(text, language) {
        const key = `${language}|${text}`;
        if (!this.cache.has(key)) {
            const voice = this.sarvam.voices[language === 'hi' ? 'enhi' : 'en'];
            const job = synthesizeClip({ apiKey: this.sarvam.apiKey, model: voice.model, sampleRate: 24000, pace: this.sarvam.ttsPace, voice, text })
                .then((pcm) => trimSilence(pcm));
            job.catch(() => this.cache.delete(key));
            this.cache.set(key, job);
            if (this.cache.size > 200) this.cache.delete(this.cache.keys().next().value);
        }
        return this.cache.get(key);
    }
}
