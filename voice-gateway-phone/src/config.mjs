// Phone gateway settings. Every value can be set in voice-gateway-phone/.env (see .env.example) or the environment.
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
    throw new Error('Set SARVAM_API_KEY in voice-gateway-phone/.env (see .env.example)');
}

const env = process.env;
const list = (value) => (value ?? '').split(',').map((s) => s.trim()).filter(Boolean);
const v4 = (language_code, speaker) => ({ model: 'bulbul:v4-flash', language_code, speaker });
const v3 = (language_code) => ({ model: 'bulbul:v3', language_code, speaker: 'priya' });

export const config = {
    port: Number(env.PORT ?? 8789),
    maxSessions: Number(env.MAX_SESSIONS ?? 4),
    // agentforce (Sarvam speech + Agentforce). A gemini engine can be added behind the same call interface.
    engine: env.CALL_ENGINE ?? 'agentforce',
    // part of the stream address, so only Exotel's configured flow can open a call
    streamSecret: env.STREAM_SECRET || randomBytes(18).toString('hex'),
    streamSecretIsTemporary: !env.STREAM_SECRET,
    // public host name of the tunnel, without wss://
    publicHost: (env.PUBLIC_HOST ?? '').replace(/^[a-z]+:\/\//i, '').replace(/\/.*$/, ''),

    salesforce: {
        orgAlias: env.SF_ORG_ALIAS ?? 'DecathlonAI',
        // preview: the draft .agent file (no publish needed); agentapi: the published agent
        mode: env.AGENT_MODE ?? 'preview',
        agentName: env.AGENT_NAME ?? ((env.AGENT_MODE ?? 'preview') === 'preview' ? 'WD_Retail_Phone_Agent_Interim' : 'WD_Retail_Phone_Agent'),
        restBase: env.SF_REST_BASE ?? '/services/apexrest/wdr-phone/v1',
        agentFile: env.AGENT_FILE,
        clientId: env.SF_CLIENT_ID,
        clientSecret: env.SF_CLIENT_SECRET,
    },

    exotel: {
        sampleRate: Number(env.EXOTEL_SAMPLE_RATE ?? 8000),
        frameBytes: Number(env.EXOTEL_FRAME_BYTES ?? 3200),
        // India (Mumbai) accounts: https://api.in.exotel.com   Singapore accounts: https://api.exotel.com
        baseUrl: env.EXOTEL_API_BASE_URL ?? 'https://api.in.exotel.com',
        accountSid: env.EXOTEL_ACCOUNT_SID ?? '',
        apiKey: env.EXOTEL_API_KEY ?? '',
        apiToken: env.EXOTEL_API_TOKEN ?? '',
        callerId: env.EXOTEL_CALLER_ID ?? '',
    },

    dialer: {
        enabled: (env.DIALER ?? 'off').toLowerCase() === 'on',
        // the only numbers this gateway may ever dial
        allowedNumbers: list(env.ALLOWED_NUMBERS),
        pollSeconds: Number(env.POLL_SECONDS ?? 10),
        statusSeconds: Number(env.STATUS_SECONDS ?? 10),
        startHour: Number(env.CALL_START_HOUR ?? 10),
        endHour: Number(env.CALL_END_HOUR ?? 19),
        maxCalls: Number(env.MAX_OUTGOING_CALLS ?? 1),
        maxCallSeconds: Number(env.MAX_CALL_SECONDS ?? 600),
    },

    sarvam: {
        apiKey: sarvamKey(),
        sttModel: env.STT_MODEL ?? 'saaras:v4',
        sttMode: env.STT_MODE ?? 'codemix',
        sttLanguage: env.STT_LANGUAGE ?? 'auto',
        sttSilenceMs: Number(env.STT_SILENCE_MS ?? 700),
        ttsModel: env.TTS_MODEL ?? 'bulbul:v4-flash',
        ttsPace: Number(env.TTS_PACE ?? 1.05),
        voices: {
            en: v4('en-IN', env.VOICE_EN ?? 'ishita_en_customer'),
            enhi: v4('hi-IN', env.VOICE_ENHI ?? 'ishita_enhi_customer'),
            hi: v4('hi-IN', env.VOICE_HI ?? 'ishita_hi_banking'),
            mr: v4('mr-IN', 'ishita_mr_conversational'),
            bn: v4('bn-IN', 'roopa_bn_conversational'),
            gu: v4('gu-IN', 'pooja_gu_customer'),
            kn: v4('kn-IN', 'chaitra_kn_conversation'),
            pa: v4('pa-IN', 'harpreet_pa_narration'),
            te: v4('te-IN', 'kavitha_te_conversation'),
            ta: v3('ta-IN'),
            ml: v3('ml-IN'),
            od: v3('od-IN'),
        },
    },

    voice: {
        fillers: env.FILLERS !== '0',
        bargeInMinWords: Number(env.BARGE_IN_MIN_WORDS ?? 2),
        assistantName: env.ASSISTANT_NAME ?? 'Aanya',
        brandName: env.BRAND_NAME ?? 'WD Retail',
        // greeting language before the caller has spoken: en or hi (Hinglish)
        greetingLanguage: env.GREETING_LANGUAGE === 'hi' ? 'hi' : 'en',
        idleSeconds: Number(env.IDLE_SECONDS ?? 12),
    },
};
