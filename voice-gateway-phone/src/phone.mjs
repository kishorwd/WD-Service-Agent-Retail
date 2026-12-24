// Salesforce side of phone calls: the Apex REST service /wdr-phone/v1 (class WDR_PhoneRest).
export class PhoneService {
    /** @param {{agent: import('./salesforce.mjs').SalesforceAgent, restBase: string}} options */
    constructor({ agent, restBase }) {
        this.agent = agent;
        this.restBase = restBase;
    }

    post(name, body) {
        return this.agent.conn.request({
            method: 'POST', url: `${this.restBase}/${name}`, body: JSON.stringify(body ?? {}),
            headers: { 'Content-Type': 'application/json' },
        });
    }

    /** Registers a connected call and finds the customer by number (incoming) or by the queued call (outgoing). */
    start({ sessionKey, callSid, from, callId }) {
        return this.post('start', { sessionKey, callSid, phone: from, callId });
    }

    /** The person on the line confirmed the name: customer data may flow from now on. */
    confirmIdentity(callId) {
        return this.post('identity', { callId });
    }

    /** Takes the next queued outgoing call, or null. */
    async next() {
        return (await this.post('next', {}))?.call ?? null;
    }

    dialed(callId, callSid) {
        return this.post('dialed', { callId, callSid });
    }

    /** The call did not connect: Salesforce retries it later or hands it to a person. */
    missed(callId, status, detail) {
        return this.post('missed', { callId, status, detail });
    }

    /** Saves the transcript and closes the call. @returns {Promise<{status: string, cases: string[]}>} */
    finish({ callId, sessionKey, transcript, seconds, outcome }) {
        return this.post('finish', { callId, sessionKey, transcript, seconds, outcome });
    }
}
