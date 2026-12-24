// Text helpers between the agent and the speech layer.

const LATIN_WORD = /[A-Za-z]{2,}/;
// Indic scripts → the language whose voice reads them (Devanagari is Hindi unless the caller speaks Marathi)
const SCRIPTS = [
    { lang: 'hi', re: /[ऀ-ॿ]/g },
    { lang: 'bn', re: /[ঀ-৿]/g },
    { lang: 'pa', re: /[਀-੿]/g },
    { lang: 'gu', re: /[઀-૿]/g },
    { lang: 'od', re: /[଀-୿]/g },
    { lang: 'ta', re: /[஀-௿]/g },
    { lang: 'te', re: /[ఀ-౿]/g },
    { lang: 'kn', re: /[ಀ-೿]/g },
    { lang: 'ml', re: /[ഀ-ൿ]/g },
];

// ADAPT: the domain words customers say in English inside any Indian language (kept in Latin letters, so TTS says them right)
const DOMAIN_WORDS = process.env.DOMAIN_WORDS ?? 'account, OTP, order, case, refund';

/** Languages the speech layer can answer in (Sarvam TTS), with how the agent should write them. */
export const LANGUAGES = {
    en: 'English',
    hi: `Hinglish: Hindi words in Devanagari script, English service words (${DOMAIN_WORDS}) in Latin letters`,
    mr: 'Marathi in Devanagari script, English service words in Latin letters',
    bn: 'Bengali in Bengali script, English service words in Latin letters',
    gu: 'Gujarati in Gujarati script, English service words in Latin letters',
    pa: 'Punjabi in Gurmukhi script, English service words in Latin letters',
    ta: 'Tamil in Tamil script, English service words in Latin letters',
    te: 'Telugu in Telugu script, English service words in Latin letters',
    kn: 'Kannada in Kannada script, English service words in Latin letters',
    ml: 'Malayalam in Malayalam script, English service words in Latin letters',
    od: 'Odia in Odia script, English service words in Latin letters',
};

function dominantScript(text) {
    let best = null;
    let bestCount = 0;
    for (const { lang, re } of SCRIPTS) {
        const count = (text.match(re) ?? []).length;
        if (count > bestCount) {
            best = lang;
            bestCount = count;
        }
    }
    return best;
}

/**
 * Which voice reads the text: by its script, the caller's language deciding Hindi or Marathi for Devanagari,
 * and the Hinglish voice for Devanagari mixed with English words.
 * @param {string} text
 * @param {string} callerLang language code from callerLanguage()
 * @returns {string} key of config.sarvam.voices
 */
export function voiceKeyFor(text, callerLang = 'en') {
    const script = dominantScript(text);
    // English-only sentences inside a non-English answer keep the caller's voice, so one turn never switches voice
    if (!script) return callerLang === 'en' ? 'en' : callerLang === 'hi' ? 'enhi' : callerLang;
    if (script === 'hi') {
        if (callerLang === 'mr') return 'mr';
        return LATIN_WORD.test(text) ? 'enhi' : 'hi';
    }
    return script;
}

/**
 * The caller's language from the STT language code (e.g. ta-IN), falling back to the transcript's script.
 * Languages the speech layer cannot answer in fall back to English.
 * @param {string} languageCode
 * @param {string} text
 * @returns {string} a key of LANGUAGES
 */
export function callerLanguage(languageCode, text) {
    let code = (languageCode ?? '').split('-')[0].toLowerCase();
    if (code === 'or') code = 'od';
    if (!LANGUAGES[code] || code === 'en') {
        const script = dominantScript(text ?? '');
        code = script ?? (LANGUAGES[code] ? code : 'en');
    }
    return LANGUAGES[code] ? code : 'en';
}

/**
 * Makes agent text speakable: no markdown or URLs, and long digit runs (case numbers, OTPs) read digit by digit.
 * Amounts keep the rupee sign and Indian grouping so the speech model reads lakhs and crores.
 * @param {string} text
 * @returns {string}
 */
export function cleanForSpeech(text) {
    return (text ?? '')
        .replace(/https?:\/\/\S+/g, '')
        .replace(/[*_#`>|~]+/g, ' ')
        .replace(/^\s*[-•]\s+/gm, '')
        .replace(/\s*\n+\s*/g, ' ')
        .replace(/(^|[^₹\d,.])(\d{5,})(?![\d,])/g, (match, before, digits) => before + digits.split('').join(' '))
        .replace(/\s{2,}/g, ' ')
        .trim();
}

/**
 * Splits into sentences for streaming speech; very short pieces are merged into the next one.
 * @param {string} text
 * @returns {string[]}
 */
export function splitSentences(text) {
    const parts = text.match(/[^.!?।]+[.!?।]+["')\]]*\s*|[^.!?।]+$/g) ?? [];
    const sentences = [];
    let carry = '';
    for (const part of parts) {
        const piece = (carry + part).trim();
        if (piece.length < 18) {
            carry = piece + ' ';
        } else {
            sentences.push(piece);
            carry = '';
        }
    }
    if (carry.trim()) {
        if (sentences.length) sentences[sentences.length - 1] += ' ' + carry.trim();
        else sentences.push(carry.trim());
    }
    return sentences;
}

/**
 * Collects streamed text chunks and releases whole sentences.
 */
export class SentenceAssembler {
    constructor(onSentence) {
        this.buffer = '';
        this.onSentence = onSentence;
    }

    push(chunk) {
        this.buffer += chunk;
        let match;
        // release everything up to the last sentence end, keeping at least 18 characters per piece
        while ((match = this.buffer.match(/^([\s\S]{18,}?[.!?।]["')\]]*)(\s+|$)/))) {
            this.onSentence(match[1].trim());
            this.buffer = this.buffer.slice(match[0].length);
        }
    }

    end() {
        if (this.buffer.trim()) this.onSentence(this.buffer.trim());
        this.buffer = '';
    }
}

/**
 * Rough echo check: does the caller's partial transcript mostly repeat what the agent is saying right now?
 * @param {string} heard
 * @param {string} spoken
 * @returns {boolean}
 */
export function looksLikeEcho(heard, spoken) {
    const words = (s) => echoTokens(s).map((t) => t.word).filter((w) => w.length > 1);
    const heardWords = words(heard);
    if (!heardWords.length) return true;
    const spokenWords = new Set(words(spoken));
    const overlap = heardWords.filter((w) => spokenWords.has(w)).length;
    return overlap / heardWords.length >= 0.6;
}

// Words with their place in the original text; spellings the recogniser varies are made equal.
function echoTokens(text) {
    const same = { sec: 'second', secs: 'second', ok: 'okay', info: 'information' };
    const joined = (text ?? '').replace(/\ball right\b/gi, (m) => `alright${' '.repeat(m.length - 7)}`);
    return [...joined.matchAll(/[\p{L}\p{M}\p{N}]+/gu)].map((m) => {
        const word = m[0].toLowerCase();
        return { word: same[word] ?? word, start: m.index, end: m.index + m[0].length };
    });
}

// Equal, or one letter added or dropped in a longer word ("Aanya" / "Anya", "Kishor" / "Kishore"). Numbers must be equal.
function sameWord(a, b) {
    if (a === b) return true;
    const [short, long] = a.length < b.length ? [a, b] : [b, a];
    if (short.length < 4 || long.length - short.length !== 1 || /\p{N}/u.test(long)) return false;
    let i = 0;
    while (i < short.length && short[i] === long[i]) i++;
    return short.slice(i) === long.slice(i + 1);
}

/**
 * Takes the assistant's own words, picked up by a phone on loudspeaker, out of what was heard, and keeps what the caller
 * said. Only long word-for-word repeats count, so a short answer that reuses words of the question is kept.
 * @param {string} heard
 * @param {{text: string, filler?: boolean}[]} spoken what the assistant said last, oldest first
 * @returns {string} the caller's own words; empty when it was all echo
 */
export function withoutEcho(heard, spoken) {
    const tokens = echoTokens(heard);
    if (!tokens.length || !spoken.length) return (heard ?? '').trim();
    const said = [];
    for (const { text, filler } of spoken) {
        const words = echoTokens(text);
        words.forEach(({ word }, i) => said.push({ word, last: i === words.length - 1, fillerLength: filler && i === 0 ? words.length : 0 }));
    }
    const echo = new Array(tokens.length).fill(false);
    for (let i = 0; i < tokens.length; i++) {
        for (let j = 0; j < said.length; j++) {
            let n = 0;
            while (i + n < tokens.length && j + n < said.length && sameWord(tokens[i + n].word, said[j + n].word)) n++;
            const wholeFiller = said[j].fillerLength >= 3 && n >= said[j].fillerLength;
            // a repeat of six words, of the last four of a sentence, or of a complete filler
            const length = n >= 6 || (n >= 4 && said[j + n - 1].last) ? n : wholeFiller ? said[j].fillerLength : 0;
            for (let k = 0; k < length; k++) echo[i + k] = true;
        }
    }
    const isNumber = (i) => /\p{N}/u.test(tokens[i].word);
    // one or two misheard words inside an echo belong to it
    for (let i = 1; i < tokens.length; i++) {
        if (echo[i] || !echo[i - 1]) continue;
        let end = i;
        while (end < tokens.length && !echo[end]) end++;
        if (end < tokens.length && end - i <= 2 && !tokens.slice(i, end).some((_, k) => isNumber(i + k))) echo.fill(true, i, end);
    }
    const left = tokens.map((_, i) => i).filter((i) => !echo[i]);
    const leftWords = left.map((i) => tokens[i].word).join(' ');
    // a short filler ("One moment.") that is the last thing said, or that stands next to an echo
    const fillers = spoken.filter((s, i) => s.filler && (left.length < tokens.length || i === spoken.length - 1));
    if (!left.length || fillers.some((s) => echoTokens(s.text).map((t) => t.word).join(' ') === leftWords)) return '';
    if (left.length === tokens.length) return heard.trim();
    // keep the caller's parts as they were written
    const parts = [];
    for (const i of left) {
        if (parts.length && parts.at(-1).to === i - 1) parts.at(-1).to = i;
        else parts.push({ from: i, to: i });
    }
    return parts.map(({ from, to }) => heard.slice(tokens[from].start, tokens[to].end)).join(' ').trim();
}

export function wordCount(text) {
    return (text ?? '').trim().split(/\s+/).filter(Boolean).length;
}

// Clear agreement words in the languages the gateway serves (matched as whole words).
const YES_WORDS = [
    'yes', 'yeah', 'yep', 'yup', 'ok', 'okay', 'okey', 'sure', 'go ahead', 'please do', 'do it', 'log it', 'please log',
    'raise it', 'confirm', 'confirmed', 'haan', 'haa', 'han ji', 'haan ji', 'theek hai', 'thik hai', 'kar do', 'kar dijiye',
    'हाँ', 'हां', 'जी हाँ', 'जी हां', 'ठीक है', 'कर दो', 'कर दीजिए', 'कर दीजिये', 'कीजिए', 'चलेगा', 'ज़रूर', 'जरूर', 'बिल्कुल',
    'होय', 'हो', 'चालेल', 'करा', // Marathi
    'হ্যাঁ', 'ঠিক আছে', 'করুন', // Bengali
    'હા', 'બરાબર', 'કરો', // Gujarati
    'ਹਾਂ', 'ਠੀਕ ਹੈ', 'ਕਰ ਦਿਓ', // Punjabi
    'ஆமா', 'ஆம்', 'சரி', 'பண்ணுங்க', // Tamil
    'అవును', 'సరే', 'చేయండి', // Telugu
    'ಹೌದು', 'ಸರಿ', 'ಮಾಡಿ', // Kannada
    'അതെ', 'ശരി', 'ചെയ്യൂ', // Malayalam
    'ହଁ', 'ଠିକ୍ ଅଛି', // Odia
];
const NO_WORDS = ['no', 'nope', 'not now', 'not sure', 'wait', "don't", 'do not', 'nahi', 'nahin', 'नहीं', 'नही', 'मत', 'रुको', 'नको', 'না', 'ના', 'ਨਹੀਂ', 'வேண்டாம்', 'వద్దు', 'ಬೇಡ', 'വേണ്ട', 'ନା'];
const escapeWord = (w) => w.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
const wordsPattern = (words) => new RegExp(`(?:^|[\\s,.!?।"'])(?:${words.map(escapeWord).join('|')})(?=$|[\\s,.!?।"'])`, 'iu');
const YES_PATTERN = wordsPattern(YES_WORDS);
const NO_PATTERN = wordsPattern(NO_WORDS);

/**
 * True when the caller's line is a clear yes ("okay", "हाँ कर दो"), and has no no in it. "बस", "hmm" or a description
 * of the problem are not a yes. The agent may log a case only on a turn where this is true.
 * @param {string} text
 * @returns {boolean}
 */
export function saidYes(text) {
    const clean = ` ${(text ?? '').toLowerCase().replace(/[’`]/g, "'")} `;
    return YES_PATTERN.test(clean) && !NO_PATTERN.test(clean);
}
