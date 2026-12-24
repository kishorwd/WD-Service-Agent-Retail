// Outgoing calls: takes queued calls from Salesforce, dials them through Exotel, and reports what happened.
// Safety: nothing is dialled unless DIALER=on, the number is in ALLOWED_NUMBERS, and it is inside calling hours.

const lastTen = (value) => (value ?? '').replace(/\D/g, '').slice(-10);
const FINAL = new Set(['completed', 'failed', 'busy', 'no-answer', 'canceled']);

/** Minimal Exotel voice API client (HTTP Basic: API key and token). */
export class ExotelApi {
    constructor({ baseUrl, accountSid, apiKey, apiToken, callerId }) {
        Object.assign(this, { baseUrl: baseUrl.replace(/\/$/, ''), accountSid, callerId });
        this.auth = `Basic ${Buffer.from(`${apiKey}:${apiToken}`).toString('base64')}`;
    }

    async request(method, path, form) {
        const response = await fetch(`${this.baseUrl}/v1/Accounts/${encodeURIComponent(this.accountSid)}/${path}`, {
            method,
            headers: { Authorization: this.auth, ...(form ? { 'Content-Type': 'application/x-www-form-urlencoded' } : {}) },
            body: form ? new URLSearchParams(form) : undefined,
            signal: AbortSignal.timeout(20000),
        });
        const text = await response.text();
        let body = null;
        try { body = JSON.parse(text); } catch { /* XML or empty */ }
        if (!response.ok) throw new Error(`Exotel ${response.status}: ${body?.RestException?.Message ?? text.slice(0, 200)}`);
        return body;
    }

    /** Rings the number and, once answered, streams the call to streamUrl. @returns {Promise<string>} the Exotel call Sid */
    async dial({ to, streamUrl, timeLimit }) {
        const body = await this.request('POST', 'Calls/connect.json', {
            From: to, CallerId: this.callerId, StreamUrl: streamUrl, StreamType: 'bidirectional', TimeLimit: String(timeLimit),
        });
        const sid = body?.Call?.Sid;
        if (!sid) throw new Error('Exotel accepted the call but returned no call Sid');
        return sid;
    }

    /** @returns {Promise<string>} queued, in-progress, completed, failed, busy or no-answer */
    async status(callSid) {
        return (await this.request('GET', `Calls/${encodeURIComponent(callSid)}.json`))?.Call?.Status ?? 'unknown';
    }
}

/** True between startHour and endHour, India time. */
export function insideCallingHours(date, startHour, endHour) {
    const hour = Number(new Intl.DateTimeFormat('en-GB', { timeZone: 'Asia/Kolkata', hour: '2-digit', hourCycle: 'h23' }).format(date));
    return hour >= startHour && hour < endHour;
}

export class Dialer {
    /**
     * @param {object} options
     * @param {ExotelApi} options.exotel
     * @param {object} options.phone Salesforce phone REST client: next(), dialed(), missed()
     * @param {(call: object) => Promise<void>} options.prepare called before dialling (prepares the greeting)
     * @param {(call: object) => string} options.streamUrl
     */
    constructor({ exotel, phone, prepare, streamUrl, config, log }) {
        Object.assign(this, { exotel, phone, prepare, streamUrl, config, log });
        this.allowed = new Set(config.allowedNumbers.map(lastTen).filter((n) => n.length === 10));
        this.watching = new Map();
        this.running = false;
    }

    start() {
        this.log.info(`[dialer] on: checking Salesforce every ${this.config.pollSeconds}s, ${this.allowed.size} approved number(s), ${this.config.startHour}:00 to ${this.config.endHour}:00`);
        this.timer = setInterval(() => this.tick(), this.config.pollSeconds * 1000);
        this.tick();
    }

    stop() {
        clearInterval(this.timer);
        for (const timer of this.watching.values()) clearInterval(timer);
        this.watching.clear();
    }

    async tick() {
        if (this.running || this.watching.size >= this.config.maxCalls) return;
        if (!insideCallingHours(new Date(), this.config.startHour, this.config.endHour)) return;
        this.running = true;
        try {
            const call = await this.phone.next();
            if (call?.id) await this.place(call);
        } catch (err) {
            this.log.warn(`[dialer] ${err.message}`);
        } finally {
            this.running = false;
        }
    }

    async place(call) {
        const digits = lastTen(call.phone);
        if (!this.allowed.has(digits)) {
            this.log.warn(`[dialer] ${call.name}: number ending ${digits.slice(-4)} is not in ALLOWED_NUMBERS, not dialled`);
            await this.phone.missed(call.id, 'blocked', 'The number is not on the approved test list.');
            return;
        }
        try {
            await this.prepare(call);
            const sid = await this.exotel.dial({ to: `+91${digits}`, streamUrl: this.streamUrl(call), timeLimit: this.config.maxCallSeconds });
            this.log.info(`[dialer] ${call.name}: ringing the number ending ${digits.slice(-4)} (Exotel ${sid})`);
            this.watch(call, sid);
            await this.phone.dialed(call.id, sid);
        } catch (err) {
            this.log.warn(`[dialer] ${call.name}: ${err.message}`);
            await this.phone.missed(call.id, 'failed', err.message.slice(0, 200));
        }
    }

    /** Asks Exotel for the result, so an unanswered call is retried. Answered calls are closed by the call session. */
    watch(call, sid) {
        const giveUpAt = Date.now() + (this.config.maxCallSeconds + 120) * 1000;
        const timer = setInterval(async () => {
            let status = 'unknown';
            try { status = await this.exotel.status(sid); } catch (err) { this.log.warn(`[dialer] status: ${err.message}`); }
            if (!FINAL.has(status) && Date.now() < giveUpAt) return;
            clearInterval(timer);
            if (!this.watching.delete(sid)) return;
            this.log.info(`[dialer] ${call.name}: Exotel says ${status}`);
            // Salesforce ignores this when the conversation already took place
            await this.phone.missed(call.id, FINAL.has(status) ? status : 'failed', `Exotel status: ${status}`).catch((err) => this.log.warn(`[dialer] ${err.message}`));
        }, this.config.statusSeconds * 1000);
        this.watching.set(sid, timer);
    }
}
