// Salesforce side of the voice gateway: runs agent turns and reads the Mock Mode demo SMS.
//
// Agent modes (AGENT_MODE):
//  - preview  : compiles the local draft .agent file and runs it through the Agentforce preview API with live actions.
//               Needs no publish; for the POC until the agent is published. Not for production traffic.
//  - agentapi : the published agent through the Agent API (api.salesforce.com) with SSE streaming (default).
//               Authenticates with an External Client App (SF_CLIENT_ID/SF_CLIENT_SECRET, client credentials) when
//               given, else with the CLI user's named-user token. A service agent always runs as its own Einstein
//               Agent User (bypassUser); an employee agent runs as the caller.
//  - action   : the published agent through the generateAiAgentResponse REST action (no streaming).
// Org auth comes from the Salesforce CLI's stored login for SF_ORG_ALIAS. Tokens stay in this process and are
// never printed or written anywhere. The WD Retail REST endpoints (portal cards, transcript, photos) use the same login.
import { AuthInfo, Connection, StateAggregator } from '@salesforce/core';
import { randomUUID } from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import { PROJECT_ROOT, config } from './config.mjs';

const API_VERSION = '66.0';
const SPARE_MAX_AGE_MS = 5 * 60 * 1000;
const SFAP = 'https://api.salesforce.com/einstein/ai-agent';

export class SalesforceAgent {
    constructor({ orgAlias, agentName, agentFile, mode = 'preview', clientId, clientSecret, log = console }) {
        Object.assign(this, { orgAlias, agentName, mode, clientId, clientSecret, log });
        // preview mode reads the draft .agent file from the Salesforce project next to this gateway
        this.agentFile = agentFile ?? path.join(PROJECT_ROOT, process.env.PACKAGE_DIR ?? path.join('force-app', 'main', 'default'), 'aiAuthoringBundles', agentName, `${agentName}.agent`);
        this.conn = null;
        this.jwt = null;
        this.jwtExpiry = 0;
        this.agentId = null;
        this.compiled = null;
    }

    /**
     * Connects with the CLI's stored auth on a laptop, or with the External Client App (client credentials) when
     * SF_INSTANCE_URL, SF_CLIENT_ID and SF_CLIENT_SECRET are set (hosted gateway, no CLI).
     */
    async connect() {
        let who;
        if (process.env.SF_INSTANCE_URL && this.clientId && this.clientSecret) {
            this.instanceUrl = process.env.SF_INSTANCE_URL.replace(/\/$/, '');
            await this.refreshClientConnection();
            who = 'External Client App (client credentials)';
        } else {
            const aggregator = await StateAggregator.getInstance();
            who = aggregator.aliases.getUsername(this.orgAlias) ?? this.orgAlias;
            this.conn = await Connection.create({ authInfo: await AuthInfo.create({ username: who }) });
            this.conn.setApiVersion(API_VERSION);
        }
        await this.conn.identity();
        this.log.info(`[sf] ${this.conn.instanceUrl} as ${who}, agent ${this.agentName}, mode ${this.mode}`);
        if (this.mode === 'agentapi') {
            const rows = await this.conn.query(`SELECT Id, Type FROM BotDefinition WHERE DeveloperName = '${this.agentName.replace(/'/g, '')}' LIMIT 1`);
            if (!rows.records.length) throw new Error(`Agent ${this.agentName} is not published in the org`);
            this.agentId = rows.records[0].Id;
            // a service agent (ExternalCopilot) runs as its own Einstein Agent User; an employee agent as the caller
            this.serviceAgent = rows.records[0].Type === 'ExternalCopilot';
        }
        if (this.mode === 'preview') await this.compileDraft();
        return this;
    }

    /** Hosted mode: an org connection from a client-credentials token, renewed every 25 minutes. */
    async refreshClientConnection() {
        const response = await fetch(`${this.instanceUrl}/services/oauth2/token`, {
            method: 'POST',
            headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
            body: new URLSearchParams({ grant_type: 'client_credentials', client_id: this.clientId, client_secret: this.clientSecret }),
        });
        if (!response.ok) throw new Error(`Token ${response.status}: ${(await response.text()).slice(0, 200)}`);
        const token = (await response.json()).access_token;
        this.conn = new Connection({ instanceUrl: this.instanceUrl, accessToken: token, version: API_VERSION });
        this.jwt = token;
        this.jwtExpiry = Date.now() + 25 * 60 * 1000;
        clearTimeout(this.renewTimer);
        this.renewTimer = setTimeout(() => this.refreshClientConnection().catch((err) => this.log.warn(`[sf] token renew failed: ${err.message}`)), 25 * 60 * 1000);
        this.renewTimer.unref?.();
    }

    /** Token for api.salesforce.com: client credentials when configured, else the CLI user's named-user JWT. */
    async sfapToken() {
        if (this.jwt && Date.now() < this.jwtExpiry) return this.jwt;
        if (this.clientId && this.clientSecret) {
            const response = await fetch(`${this.conn.instanceUrl}/services/oauth2/token`, {
                method: 'POST',
                headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
                body: new URLSearchParams({ grant_type: 'client_credentials', client_id: this.clientId, client_secret: this.clientSecret }),
            });
            if (!response.ok) throw new Error(`Token ${response.status}: ${(await response.text()).slice(0, 200)}`);
            this.jwt = (await response.json()).access_token;
        } else {
            await this.conn.refreshAuth();
            const response = await fetch(`${this.conn.instanceUrl}/agentforce/bootstrap/nameduser`, {
                headers: { Cookie: `sid=${this.conn.accessToken}`, 'Content-Type': 'application/json' },
            });
            if (!response.ok) throw new Error(`Named-user token ${response.status}`);
            this.jwt = (await response.json()).access_token;
        }
        this.jwtExpiry = Date.now() + 20 * 60 * 1000;
        return this.jwt;
    }

    async sfap(method, url, body, extraHeaders = {}) {
        const token = await this.sfapToken();
        return fetch(`${SFAP}${url}`, {
            method,
            headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json', ...extraHeaders },
            body: body == null ? undefined : JSON.stringify(body),
        });
    }

    async compileDraft() {
        const script = fs.readFileSync(this.agentFile, 'utf8');
        const response = await this.sfap('POST', '/v1.1/authoring/scripts',
            { assets: [{ type: 'AFScript', name: 'AFScript', content: script }], afScriptVersion: '2.0.0' },
            { 'x-client-name': 'afdx' });
        const body = await response.json();
        if (body.status !== 'success') throw new Error(`Agent compile failed: ${JSON.stringify(body).slice(0, 400)}`);
        this.compiled = body.compiledArtifact;
        this.compiled.agentVersion.developerName = 'v0';
        this.log.info(`[sf] compiled draft ${path.basename(this.agentFile)}`);
    }

    // ---------------------------------------------------------------- conversation

    /**
     * A session at once: one spare is kept ready, because opening one takes seconds a caller would hear as silence.
     * @returns {Promise<{sessionId: string|null, welcome: string|null}>}
     */
    async takeSession() {
        const spare = this.spare;
        this.prepareSpare();
        if (spare && Date.now() - spare.at < SPARE_MAX_AGE_MS) {
            const ready = await spare.session;
            if (ready) return ready;
        }
        return this.startSession();
    }

    /** Opens the next spare session in the background, and replaces it before it gets old. */
    prepareSpare() {
        clearTimeout(this.spareTimer);
        const session = this.startSession().catch((err) => { this.log.warn(`[sf] spare session: ${err.message}`); return null; });
        this.spare = { at: Date.now(), session };
        this.spareTimer = setTimeout(async () => {
            const old = await session;
            this.prepareSpare();
            if (old) await this.endSession(old.sessionId);
        }, SPARE_MAX_AGE_MS - 30000);
        this.spareTimer.unref?.();
        return session;
    }

    /** @returns {Promise<{sessionId: string|null, welcome: string|null}>} */
    async startSession() {
        if (this.mode === 'action') return { sessionId: null, welcome: null };
        let response;
        if (this.mode === 'preview') {
            response = await this.sfap('POST', '/v1.1/preview/sessions', {
                agentDefinition: this.compiled,
                enableSimulationMode: false,
                externalSessionKey: randomUUID(),
                instanceConfig: { endpoint: this.conn.instanceUrl },
                variables: [], parameters: {},
                streamingCapabilities: { chunkTypes: ['Text'] },
                richContentCapabilities: {},
                bypassUser: false,
                executionHistory: [], conversationContext: [],
            }, { 'x-client-name': 'afdx', 'x-attributed-client': 'no-builder' });
        } else {
            response = await this.sfap('POST', `/v1/agents/${this.agentId}/sessions`, {
                externalSessionKey: randomUUID(),
                instanceConfig: { endpoint: this.conn.instanceUrl },
                streamingCapabilities: { chunkTypes: ['Text'] },
                bypassUser: this.serviceAgent || Boolean(this.clientId),
            });
        }
        if (!response.ok) throw new Error(`Agent session ${response.status}: ${(await response.text()).slice(0, 300)}`);
        const body = await response.json();
        const welcome = (body.messages ?? []).map((m) => m.message).filter(Boolean).join(' ');
        return { sessionId: body.sessionId, welcome: welcome || null };
    }

    /**
     * One caller turn.
     * @param {string|null} sessionId
     * @param {string} text
     * @param {(chunk: string) => void} [onChunk] streamed text (agentapi mode)
     * @param {Record<string, string>} [variables] agent context variables for this turn (e.g. caller_language)
     * @returns {Promise<{sessionId: string, text: string}>}
     */
    async turn(sessionId, text, onChunk, variables = {}) {
        const message = {
            message: { sequenceId: Date.now(), type: 'Text', text },
            variables: Object.entries(variables).map(([name, value]) => ({ name, type: 'Text', value })),
        };
        if (this.mode === 'preview') {
            const response = await this.sfap('POST', `/v1.1/preview/sessions/${sessionId}/messages`, message, { 'x-client-name': 'afdx' });
            if (!response.ok) throw new Error(`Agent turn ${response.status}: ${(await response.text()).slice(0, 300)}`);
            const body = await response.json();
            return { sessionId, text: (body.messages ?? []).map((m) => m.message).filter(Boolean).join(' ') };
        }
        if (this.mode === 'agentapi') return this.streamTurn(sessionId, message, onChunk);
        const result = await this.conn.request({
            method: 'POST',
            url: `/services/data/v${API_VERSION}/actions/custom/generateAiAgentResponse/${this.agentName}`,
            body: JSON.stringify({ inputs: [{ userMessage: text, ...(sessionId ? { sessionId } : {}) }] }),
            headers: { 'Content-Type': 'application/json' },
        });
        const row = Array.isArray(result) ? result[0] : result;
        if (!row?.isSuccess) throw new Error(`Agent turn failed: ${JSON.stringify(row?.errors ?? row).slice(0, 300)}`);
        return { sessionId: row.outputValues.sessionId, text: replyText(row.outputValues.agentResponse) };
    }

    async streamTurn(sessionId, message, onChunk) {
        const response = await this.sfap('POST', `/v1/sessions/${sessionId}/messages/stream`, message, { Accept: 'text/event-stream' });
        if (!response.ok) throw new Error(`Agent turn ${response.status}: ${(await response.text()).slice(0, 300)}`);
        const decoder = new TextDecoder();
        let buffer = '';
        let full = '';
        let streamed = '';
        for await (const part of response.body) {
            buffer += decoder.decode(part, { stream: true });
            let index;
            while ((index = buffer.indexOf('\n\n')) >= 0) {
                const event = buffer.slice(0, index);
                buffer = buffer.slice(index + 2);
                const data = event.split('\n').filter((l) => l.startsWith('data:')).map((l) => l.slice(5).trim()).join('');
                if (!data) continue;
                let parsed;
                try { parsed = JSON.parse(data); } catch { continue; }
                const m = parsed.message ?? parsed;
                if (m.type === 'TextChunk' && m.message) {
                    streamed += m.message;
                    onChunk?.(m.message);
                } else if (m.type === 'Inform' && m.message) {
                    full = m.message;
                }
            }
        }
        return { sessionId, text: full || streamed };
    }

    async endSession(sessionId) {
        if (!sessionId || this.mode === 'action') return;
        try {
            const url = this.mode === 'preview' ? `/v1.1/preview/sessions/${sessionId}` : `/v1/sessions/${sessionId}`;
            await this.sfap('DELETE', url, null, { 'x-session-end-reason': 'UserRequest', 'x-client-name': 'afdx' });
        } catch {
            // sessions time out on their own
        }
    }

    // ---------------------------------------------------------------- WD Retail REST endpoints

    async rest(name, body) {
        return this.conn.request({
            method: 'POST',
            url: `${config.salesforce.restBase}/${name}`,
            body: JSON.stringify(body),
            headers: { 'Content-Type': 'application/json' },
        });
    }

    /** @returns {Promise<Array<{type: string, data: object, at: string}>>} portal cards not shown yet for the session */
    async takeEvents(sessionKey) {
        const result = await this.rest('events', { sessionKey });
        return result?.events ?? [];
    }

    /** Saves the call transcript on the verification and on the cases touched in the call. */
    async saveTranscript(sessionKey, transcript) {
        const result = await this.rest('transcript', { sessionKey, transcript });
        return result?.cases ?? [];
    }

    /** Attaches a portal photo to a case of the profile verified in this session; returns the case number. */
    async attachPhoto(sessionKey, caseNumber, fileName, base64) {
        try {
            const result = await this.rest('photo', { sessionKey, caseNumber, fileName, base64 });
            return { caseNumber: result?.caseNumber };
        } catch (err) {
            // Apex returns 400 with {"error": "..."}: a message safe to show the caller
            let message = err.message;
            try { message = JSON.parse(err.data ?? err.message)?.error ?? message; } catch { /* plain text */ }
            return { error: message };
        }
    }
}

/** The REST action returns {"type":"Text","value":"..."} as a string; some orgs return plain text. */
export function replyText(raw) {
    if (!raw) return '';
    try {
        const parsed = JSON.parse(raw);
        if (typeof parsed === 'string') return parsed;
        if (Array.isArray(parsed)) return parsed.map((p) => p.value ?? p.message ?? '').join(' ');
        return parsed.value ?? parsed.message ?? raw;
    } catch {
        return raw;
    }
}
