// Context-aware fillers: what the assistant says while Agentforce works on the answer.
// The caller's turn (and the agent's previous question) decide the kind of filler, how soon it plays, and whether a
// second "still working" line follows. Deterministic and instant: no model call.
//
//   ack       "okay", "thanks", "no", "bye"                 → nothing
//   micro     short one-liners                              → "Mm-hmm." / "जी।" if the answer is not there in ~1.2 s
//   general   longer or how-to questions                    → "Sure, one moment."                         at ~1 s
//   lookup    account, holdings, balance, case status, or   → "Let me check that for you."               at ~0.7 s, + long
//             picking from choices the agent just offered
//   otpSend   a 10-digit mobile number                      → "Thanks, sending the OTP now."             at ~0.6 s, + long
//   otpVerify a 6-digit OTP                                 → "Thank you, let me verify that."           at ~0.6 s, + long
//   logCase   "yes" after the agent asked to log a request  → "Okay, logging your request now."          at ~0.6 s, + long
import fs from 'node:fs';
import path from 'node:path';
import { createHash } from 'node:crypto';
import { synthesizeClip } from './sarvam.mjs';
import { GATEWAY_ROOT } from './config.mjs';

// synthesized fillers are kept on disk, so restarts cost no Sarvam calls (Sarvam rate-limits bursts)
const CACHE_DIR = path.join(GATEWAY_ROOT, '.cache', 'fillers');

const ACK_WORDS = new Set(['ok', 'okay', 'k', 'yes', 'yeah', 'yep', 'no', 'nope', 'nah', 'thanks', 'thank', 'thankyou', 'you', 'bye',
    'goodbye', 'fine', 'great', 'cool', 'sure', 'alright', 'right', 'done', 'that', 'is', 'all', 'it', 'nothing', 'else', 'hmm', 'hm',
    'हाँ', 'हां', 'जी', 'नहीं', 'ना', 'ठीक', 'है', 'धन्यवाद', 'शुक्रिया', 'बस', 'अच्छा', 'ओके', 'बाय', 'haan', 'nahi', 'theek', 'hai', 'dhanyavad', 'shukriya']);
const YES_WORDS = /\b(yes|yeah|yep|sure|ok|okay|go ahead|please do|do it|confirm|correct|right)\b|हाँ|हां|जी|ठीक है|डाल दीजिए|कर दीजिए|हो|होय|ஆம்|అవును|ಹೌದು|হ্যাঁ|હા|ਹਾਂ|അതെ|ହଁ/i;
// Words that mean "look up my data" for WD Retail (the filler then says "let me check that for you").
const LOOKUP = /\b(account|profile|status|case|cases|request|requests|complaint|refund|refunds|order|orders|delivery|deliveries|shipment|tracking|parcel|package|return|returns|exchange|replace|replacement|cancel|cancellation|escalate|invoice|payment|coupon|offer|cashback)\b|खाता|खाते|स्टेटस|स्थिति|केस|रिक्वेस्ट|शिकायत|पैसे|ऑर्डर|डिलीवरी|रिफंड|वापसी/i;
const HOW_TO = /\b(how|what|why|when|where|which|can i|process|steps|procedure|explain)\b|कैसे|क्या|क्यों|कब|कहाँ|कौन/i;
// "how do I / how to / what is the process" questions are answered from the SOPs, not the caller's data
const PROCESS_QUESTION = /\bhow (do|can|should) (i|we|you)\b|\bhow to\b|\bwhat is the (process|procedure)\b|\b(process|procedure|steps)\b|कैसे|तरीका|प्रक्रिया/i;
const LOG_WORDS = /\b(log|logged|raise|register|request)\b|लॉग|रिक्वेस्ट|request/i;
const ASKING = /\?|\b(confirm|shall i|should i)\b|क्या|confirm/i;
// the agent offered choices: "which account / which one / कौन सा"
const CHOICE_ASK = /\bwhich (one|account|case|request)\b|\bwhich of\b|कौन सा|कौनसा|कौन सी|किस/i;

/** What the assistant says, per kind and language. Kinds missing for a language fall back as in pick(). */
export const FILLER_TEXTS = {
    en: {
        micro: ['Mm-hmm.', 'Right.', 'Okay.', 'Got it.'],
        general: ['Sure, one moment.', 'Okay, give me a second.', 'Hmm, let me see.', 'Good question, one moment.'],
        lookup: ['Let me check that for you.', 'Sure, checking your details now.', 'Just a second, let me pull that up.',
            'Okay, looking into it.', 'One moment, I am checking.'],
        otpSend: ['Thanks, sending the OTP now.', 'Got it, sending you an OTP.', 'Okay, your OTP is on its way.'],
        otpVerify: ['Thank you, let me verify that.', 'Thanks, verifying now.', 'Got it, checking the OTP.'],
        logCase: ['Okay, logging your request now.', 'Sure, I am raising that request now.', 'Alright, creating your request.'],
        long: ['Almost there, thanks for waiting.', 'Just a little longer, I am on it.', 'Thanks for your patience, nearly done.'],
    },
    hi: {
        micro: ['जी।', 'अच्छा।', 'हम्म।', 'ठीक है।'],
        general: ['जी, एक second.', 'हम्म, देखती हूँ।', 'ठीक है, एक moment.', 'जी, बताती हूँ, एक second.'],
        lookup: ['ठीक है, मैं check करती हूँ।', 'जी, आपकी details देख रही हूँ।', 'एक second, मैं देख लेती हूँ।',
            'जी, अभी check करती हूँ।', 'ठीक है, एक moment, देख रही हूँ।'],
        otpSend: ['धन्यवाद, OTP भेज रही हूँ।', 'जी, आपको OTP भेज रही हूँ।', 'जी, OTP भेजती हूँ।'],
        otpVerify: ['धन्यवाद, verify कर रही हूँ।', 'जी, OTP check कर रही हूँ।', 'शुक्रिया, OTP मिला रही हूँ।'],
        logCase: ['ठीक है, request log कर रही हूँ।', 'जी, आपकी request डाल रही हूँ।', 'ठीक है, अभी request बना देती हूँ।'],
        long: ['बस एक moment और, धन्यवाद।', 'बस थोड़ा सा और, मैं देख रही हूँ।', 'इंतज़ार के लिए धन्यवाद, बस हो गया।'],
    },
    // other languages: short acknowledgements, "one moment, let me check" lines and "still working" lines
    mr: {
        micro: ['हं.', 'बरं.', 'ठीक आहे.'],
        lookup: ['एक क्षण, मी तपासते.', 'ठीक आहे, मी पाहते.', 'थांबा, माहिती बघते.'],
        long: ['थोडा वेळ, धन्यवाद.', 'जवळजवळ झालं, धन्यवाद.', 'अजून थोडं, मी पाहते आहे.'],
    },
    bn: {
        micro: ['হুম।', 'আচ্ছা।', 'ঠিক আছে।'],
        lookup: ['এক মুহূর্ত, আমি দেখে নিচ্ছি।', 'ঠিক আছে, আমি দেখছি।', 'একটু অপেক্ষা করুন, দেখে বলছি।'],
        long: ['আর একটু, ধন্যবাদ।', 'প্রায় হয়ে গেছে, ধন্যবাদ।', 'আর একটু সময়, আমি দেখছি।'],
    },
    gu: {
        micro: ['હં.', 'સારું.', 'બરાબર.'],
        lookup: ['એક ક્ષણ, હું તપાસું છું.', 'ઠીક છે, હું જોઉં છું.', 'થોડી રાહ જુઓ, હું જોઈ લઉં.'],
        long: ['થોડી વાર, આભાર.', 'લગભગ થઈ ગયું, આભાર.', 'બસ થોડું વધારે, હું જોઉં છું.'],
    },
    pa: {
        micro: ['ਜੀ।', 'ਅੱਛਾ।', 'ਠੀਕ ਹੈ।'],
        lookup: ['ਇੱਕ ਪਲ, ਮੈਂ ਦੇਖਦੀ ਹਾਂ।', 'ਠੀਕ ਹੈ, ਮੈਂ ਚੈੱਕ ਕਰਦੀ ਹਾਂ।', 'ਥੋੜ੍ਹਾ ਰੁਕੋ, ਮੈਂ ਦੇਖ ਲੈਂਦੀ ਹਾਂ।'],
        long: ['ਬੱਸ ਥੋੜ੍ਹਾ ਹੋਰ, ਧੰਨਵਾਦ।', 'ਲਗਭਗ ਹੋ ਗਿਆ, ਧੰਨਵਾਦ।', 'ਬੱਸ ਇੱਕ ਪਲ ਹੋਰ।'],
    },
    ta: {
        micro: ['ம்ம்.', 'சரி.', 'ஓகே.'],
        lookup: ['ஒரு நிமிடம், நான் பார்க்கிறேன்.', 'சரி, சரிபார்க்கிறேன்.', 'கொஞ்சம் பொறுங்கள், பார்த்துச் சொல்கிறேன்.'],
        long: ['இன்னும் கொஞ்சம், நன்றி.', 'கிட்டத்தட்ட முடிந்தது, நன்றி.', 'இன்னும் ஒரு நிமிடம்.'],
    },
    te: {
        micro: ['హ్మ్.', 'సరే.', 'అలాగే.'],
        lookup: ['ఒక్క క్షణం, నేను చూస్తాను.', 'సరే, చెక్ చేస్తాను.', 'కొంచెం ఆగండి, చూసి చెబుతాను.'],
        long: ['ఇంకొంచెం సేపు, ధన్యవాదాలు.', 'దాదాపు అయిపోయింది, ధన్యవాదాలు.', 'ఇంకో క్షణం.'],
    },
    kn: {
        micro: ['ಹ್ಮ್.', 'ಸರಿ.', 'ಆಯ್ತು.'],
        lookup: ['ಒಂದು ಕ್ಷಣ, ನಾನು ನೋಡುತ್ತೇನೆ.', 'ಸರಿ, ಪರಿಶೀಲಿಸುತ್ತೇನೆ.', 'ಸ್ವಲ್ಪ ಇರಿ, ನೋಡಿ ಹೇಳುತ್ತೇನೆ.'],
        long: ['ಇನ್ನೂ ಸ್ವಲ್ಪ, ಧನ್ಯವಾದಗಳು.', 'ಬಹುತೇಕ ಆಯಿತು, ಧನ್ಯವಾದಗಳು.', 'ಇನ್ನೊಂದು ಕ್ಷಣ.'],
    },
    ml: {
        micro: ['ഉം.', 'ശരി.', 'ഓക്കേ.'],
        lookup: ['ഒരു നിമിഷം, ഞാൻ നോക്കട്ടെ.', 'ശരി, പരിശോധിക്കുന്നു.', 'അൽപ്പം കാത്തിരിക്കൂ, നോക്കി പറയാം.'],
        long: ['കുറച്ചുകൂടി, നന്ദി.', 'ഏതാണ്ട് കഴിഞ്ഞു, നന്ദി.', 'ഒരു നിമിഷം കൂടി.'],
    },
    od: {
        micro: ['ହଁ।', 'ଠିକ୍ ଅଛି।', 'ଆଚ୍ଛା।'],
        lookup: ['ଗୋଟିଏ ମୁହୂର୍ତ୍ତ, ମୁଁ ଦେଖୁଛି।', 'ଠିକ୍ ଅଛି, ମୁଁ ଯାଞ୍ଚ କରୁଛି।', 'ଟିକେ ଅପେକ୍ଷା କରନ୍ତୁ, ଦେଖି କହୁଛି।'],
        long: ['ଆଉ ଟିକେ, ଧନ୍ୟବାଦ।', 'ପ୍ରାୟ ହୋଇଗଲା, ଧନ୍ୟବାଦ।', 'ଆଉ ଗୋଟିଏ ମୁହୂର୍ତ୍ତ।'],
    },
};

/** When each kind plays (ms after the caller stops), and whether a "still working" line follows. */
const TIMING = {
    ack: null,
    micro: { first: 1200, long: null },
    general: { first: 1000, long: null },
    lookup: { first: 700, long: 6000 },
    otpSend: { first: 600, long: 6000 },
    otpVerify: { first: 600, long: 6000 },
    logCase: { first: 600, long: 6500 },
};

// how many recent fillers (any kind) a conversation avoids repeating
const RECENT_LIMIT = 6;

const words = (text) => (text ?? '').toLowerCase().replace(/[^\p{L}\p{N}\s&]/gu, ' ').split(/\s+/).filter(Boolean);

/**
 * Decides the filler for one caller turn.
 * @param {string} text the caller's words
 * @param {string} lastAgentText what the agent said just before
 * @returns {{kind: string, first: number|null, long: number|null}}
 */
export function classifyTurn(text, lastAgentText = '') {
    const all = words(text);
    const digits = (text ?? '').replace(/\D/g, '');
    let kind;
    if (digits.length >= 10 && digits.length <= 13) kind = 'otpSend';
    else if (digits.length === 6 || (/\botp\b|ओटीपी/i.test(text) && digits.length >= 4)) kind = 'otpVerify';
    else if (LOG_WORDS.test(lastAgentText ?? '') && ASKING.test(lastAgentText ?? '') && YES_WORDS.test(text) && all.length <= 8) kind = 'logCase';
    else if (all.length <= 6 && all.every((w) => ACK_WORDS.has(w))) {
        // a "yes" to the agent's offer ("would you like the steps?") still starts work; "no", "thanks", "bye" do not
        kind = YES_WORDS.test(text) && /\?\s*$/.test((lastAgentText ?? '').trim()) ? 'micro' : 'ack';
    } else if (PROCESS_QUESTION.test(text)) kind = 'general';
    else if (LOOKUP.test(text) || CHOICE_ASK.test(lastAgentText ?? '')) kind = 'lookup';
    else if (all.length >= 7 || HOW_TO.test(text)) kind = 'general';
    else kind = 'micro';
    const timing = TIMING[kind];
    return { kind, first: timing?.first ?? null, long: timing?.long ?? null };
}

/**
 * Pre-synthesized filler clips with lazy loading for less common languages.
 */
export class FillerBank {
    constructor({ sarvam, log }) {
        this.sarvam = sarvam;
        this.log = log;
        this.clips = new Map();
        this.loading = new Map();
    }

    /** Synthesizes every filler for these languages (English and Hindi at start-up). */
    async preload(languages) {
        const pending = [];
        for (const lang of languages) {
            for (const list of Object.values(FILLER_TEXTS[lang] ?? {})) {
                for (const text of list) pending.push([lang, text]);
            }
        }
        // cached clips load instantly; new ones go 5 at a time with a short pause, to stay under Sarvam's rate limit
        const missing = pending.filter(([lang, text]) => !this.fromDisk(lang, text));
        for (let i = 0; i < missing.length; i += 5) {
            await Promise.all(missing.slice(i, i + 5).map(([lang, text]) => this.load(lang, text)));
            if (i + 5 < missing.length) await new Promise((resolve) => setTimeout(resolve, 400));
        }
        return { cached: pending.length - missing.length, synthesized: missing.length };
    }

    cacheFile(lang, text) {
        const voice = this.sarvam.voices[this.voiceKey(lang)];
        const hash = createHash('sha1').update([voice.model, voice.speaker, voice.language_code, this.sarvam.ttsPace, text].join('|')).digest('hex');
        return path.join(CACHE_DIR, `${lang}-${hash.slice(0, 16)}.pcm`);
    }

    /** Loads a clip from the disk cache into memory; false when it is not cached. */
    fromDisk(lang, text) {
        try {
            const pcm = fs.readFileSync(this.cacheFile(lang, text));
            this.clips.set(`${lang}|${text}`, pcm);
            return true;
        } catch {
            return false;
        }
    }

    voiceKey(lang) {
        if (lang === 'hi') return 'enhi';
        return this.sarvam.voices[lang] ? lang : 'en';
    }

    load(lang, text) {
        const key = `${lang}|${text}`;
        if (this.clips.has(key)) return Promise.resolve(this.clips.get(key));
        if (this.loading.has(key)) return this.loading.get(key);
        const voice = this.sarvam.voices[this.voiceKey(lang)];
        const synth = () => synthesizeClip({
            apiKey: this.sarvam.apiKey, model: voice.model, sampleRate: 24000, pace: this.sarvam.ttsPace,
            voice: { language_code: voice.language_code, speaker: voice.speaker }, text,
        });
        // Sarvam answers 429 when too many requests arrive at once: back off (2 s, 4 s, 8 s) and retry
        const withRetry = (attempt = 0) => synth().catch((err) => {
            if (attempt < 3 && /429|rate limit/i.test(err.message)) {
                return new Promise((resolve) => setTimeout(resolve, 2000 * 2 ** attempt)).then(() => withRetry(attempt + 1));
            }
            throw err;
        });
        const job = withRetry().then((pcm) => {
            const trimmed = trimSilence(pcm);
            this.clips.set(key, trimmed);
            try {
                fs.mkdirSync(CACHE_DIR, { recursive: true });
                fs.writeFileSync(this.cacheFile(lang, text), trimmed);
            } catch {
                // read-only file system (containers): memory only
            }
            return trimmed;
        }).catch((err) => {
            this.log.warn(`[fillers] ${lang} "${text}": ${err.message}`);
            return null;
        }).finally(() => this.loading.delete(key));
        this.loading.set(key, job);
        return job;
    }

    /**
     * A ready clip for this kind and language that is not among this conversation's recent fillers (oldest reused
     * first if every variant was used lately). Missing languages load in the background for next time.
     * @param {string[]} recent the conversation's recent filler texts; updated here
     * @returns {{text: string, pcm: Buffer}|null}
     */
    pick(kind, lang, recent) {
        const texts = FILLER_TEXTS[lang] ?? FILLER_TEXTS.en;
        // languages with only micro/lookup/long lines: heavier kinds use the lookup lines, general uses micro
        const list = texts[kind] ?? (kind === 'general' ? texts.micro : texts.lookup) ?? FILLER_TEXTS.en[kind];
        // never one of the last few fillers of this conversation; if every variant was used lately, the oldest one
        const fresh = list.filter((t) => !recent.includes(t)).sort(() => Math.random() - 0.5);
        const stale = list.filter((t) => recent.includes(t)).sort((a, b) => recent.indexOf(a) - recent.indexOf(b));
        for (const text of [...fresh, ...stale]) {
            const pcm = this.clips.get(`${lang}|${text}`);
            if (pcm) {
                // the conversation's own history (array owned by the session), oldest first
                const at = recent.indexOf(text);
                if (at >= 0) recent.splice(at, 1);
                recent.push(text);
                if (recent.length > RECENT_LIMIT) recent.shift();
                return { text, pcm };
            }
            if (!this.fromDisk(lang, text)) this.load(lang, text);
            else return this.pick(kind, lang, recent);
        }
        return null;
    }
}

/** Cuts leading and trailing near-silence (keeps 40 ms) so short fillers start and end crisply. */
export function trimSilence(pcm, threshold = 500) {
    const samples = new Int16Array(pcm.buffer, pcm.byteOffset, Math.floor(pcm.length / 2));
    let start = 0;
    let end = samples.length - 1;
    while (start < end && Math.abs(samples[start]) < threshold) start++;
    while (end > start && Math.abs(samples[end]) < threshold) end--;
    const pad = 960; // 40 ms at 24 kHz
    start = Math.max(0, start - pad);
    end = Math.min(samples.length - 1, end + pad);
    return Buffer.from(samples.slice(start, end + 1).buffer);
}
