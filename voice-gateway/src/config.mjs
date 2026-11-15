// Gateway settings. Every value can be set in voice-gateway/.env (see .env.example) or as an environment variable.
import fs from 'node:fs';
import path from 'node:path';
import { randomBytes } from 'node:crypto';
import { fileURLToPath } from 'node:url';

const here = path.dirname(fileURLToPath(import.meta.url));
export const GATEWAY_ROOT = path.resolve(here, '..');
export const PROJECT_ROOT = path.resolve(GATEWAY_ROOT, '..');

// minimal .env loader (KEY=value lines; real environment variables win)
const envFile = path.join(GATEWAY_ROOT, '.env');
if (fs.existsSync(envFile)) {
    for (const line of fs.readFileSync(envFile, 'utf8').split(/\r?\n/)) {
        const match = line.match(/^\s*([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(.*)\s*$/);
        if (!match || line.trim().startsWith('#')) continue;
        const value = match[2].replace(/^(['"])(.*)\1$/, '$2');
        if (process.env[match[1]] === undefined) process.env[match[1]] = value;
    }
}

function sarvamKey() {
    if (process.env.SARVAM_API_KEY) return process.env.SARVAM_API_KEY.trim();
    const file = process.env.SARVAM_API_KEY_FILE ?? path.join(GATEWAY_ROOT, 'sarvam_api_key.txt');
    if (fs.existsSync(file)) return fs.readFileSync(file, 'utf8').trim();
    throw new Error('Set SARVAM_API_KEY in voice-gateway/.env (see .env.example)');
}

const env = process.env;
const assistantName = env.ASSISTANT_NAME ?? 'Aanya';
const brandName = env.BRAND_NAME ?? 'WD Retail';

export const config = {
    port: Number(env.PORT ?? 8787),
    maxSessions: Number(env.MAX_SESSIONS ?? 4),
    accessToken: env.GATEWAY_TOKEN ?? randomBytes(12).toString('hex'),
    // pages allowed to open /ws: the portal is served by this gateway, so localhost is enough
    allowedOrigins: (env.ALLOWED_ORIGINS ?? 'localhost,127.0.0.1').split(',').map((s) => s.trim()).filter(Boolean),

    salesforce: {
        // sf CLI alias of the org (sign in once with: sf org login web -a DecathlonAI)
        orgAlias: env.SF_ORG_ALIAS ?? 'DecathlonAI',
        // agentapi: the published agent through the Agent API with streaming (default)
        // preview : the local draft .agent file through the preview API (developers; runs as the CLI user)
        mode: env.AGENT_MODE ?? 'agentapi',
        agentName: env.AGENT_NAME ?? (env.AGENT_MODE === 'preview' ? 'WD_Retail_Voice_Concierge_Interim' : 'WD_Retail_Voice_Concierge'),
        restBase: env.SF_REST_BASE ?? '/services/apexrest/wdr-voice/v1',
        agentFile: env.AGENT_FILE,
        // optional: External Client App (client credentials) instead of the CLI login
        clientId: env.SF_CLIENT_ID,
        clientSecret: env.SF_CLIENT_SECRET,
    },

    sarvam: {
        apiKey: sarvamKey(),
        sttModel: env.STT_MODEL ?? 'saaras:v4',
        sttMode: env.STT_MODE ?? 'codemix',
        sttLanguage: env.STT_LANGUAGE ?? 'auto',
        // silence that ends a caller turn; long enough for pauses inside a mobile number or an OTP
        sttSilenceMs: Number(env.STT_SILENCE_MS ?? 700),
        ttsModel: env.TTS_MODEL ?? 'bulbul:v4-flash',
        ttsPace: Number(env.TTS_PACE ?? 1.05),
        // one female persona: the "Ishita" voices for English / Hinglish / Hindi / Marathi, female voices elsewhere.
        // Bulbul V4 Flash has no accepted Tamil, Malayalam or Odia voice yet, so those use Bulbul V3.
        voices: {
            en: { model: 'bulbul:v4-flash', language_code: 'en-IN', speaker: env.VOICE_EN ?? 'ishita_en_customer' },
            enhi: { model: 'bulbul:v4-flash', language_code: 'hi-IN', speaker: env.VOICE_ENHI ?? 'ishita_enhi_customer' },
            hi: { model: 'bulbul:v4-flash', language_code: 'hi-IN', speaker: env.VOICE_HI ?? 'ishita_hi_banking' },
            mr: { model: 'bulbul:v4-flash', language_code: 'mr-IN', speaker: 'ishita_mr_conversational' },
            bn: { model: 'bulbul:v4-flash', language_code: 'bn-IN', speaker: 'roopa_bn_conversational' },
            gu: { model: 'bulbul:v4-flash', language_code: 'gu-IN', speaker: 'pooja_gu_customer' },
            kn: { model: 'bulbul:v4-flash', language_code: 'kn-IN', speaker: 'chaitra_kn_conversation' },
            pa: { model: 'bulbul:v4-flash', language_code: 'pa-IN', speaker: 'harpreet_pa_narration' },
            te: { model: 'bulbul:v4-flash', language_code: 'te-IN', speaker: 'kavitha_te_conversation' },
            ta: { model: 'bulbul:v3', language_code: 'ta-IN', speaker: 'priya' },
            ml: { model: 'bulbul:v3', language_code: 'ml-IN', speaker: 'priya' },
            od: { model: 'bulbul:v3', language_code: 'od-IN', speaker: 'priya' },
        },
    },

    voice: {
        webOutputRate: 24000,
        fillers: env.FILLERS !== '0',
        bargeInMinWords: Number(env.BARGE_IN_MIN_WORDS ?? 2),
        assistantName,
        brandName,
        smsSender: env.SMS_SENDER ?? 'WDRETL',
        // which greeting plays when a call starts: en (English) or hi (Hinglish)
        greetingLanguage: env.GREETING_LANGUAGE === 'hi' ? 'hi' : 'en',
        greeting: {
            en: env.GREETING_EN ?? `Hi, I'm ${assistantName}, your ${brandName} assistant. You can talk to me in English, Hindi or your own language. How can I help you today?`,
            enhi: env.GREETING_HI ?? `नमस्ते! मैं ${assistantName}, ${brandName} की voice assistant. आप English, हिंदी या अपनी भाषा में बात कर सकते हैं। आज मैं आपकी क्या मदद कर सकती हूँ?`,
        },
    },
};
