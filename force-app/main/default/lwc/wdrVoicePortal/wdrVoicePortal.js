import { LightningElement, api } from 'lwc';
import BRAND from '@salesforce/resourceUrl/WDR_Voice_Brand';
import { VoiceClient } from './voiceClient';

/**
 * WD Retail Care: the public voice portal for the WD Retail Care Experience Cloud site.
 * The speech runs in the voice gateway on the presenter's machine (ws://localhost:8787 by default). This component
 * only streams microphone audio, plays the replies and shows the conversation and the cards the agent's actions file.
 * It reads no Salesforce data itself, so the site guest needs no Apex access.
 */
const LANGS = { en: 'English', hi: 'हिन्दी', mr: 'मराठी', bn: 'বাংলা', gu: 'ગુજરાતી', pa: 'ਪੰਜਾਬੀ', ta: 'தமிழ்', te: 'తెలుగు', kn: 'ಕನ್ನಡ', ml: 'മലയാളം', od: 'ଓଡ଼ିଆ', or: 'ଓଡ଼ିଆ' };
const CASE_STATUS = { New: ['New', ''], Working: ['In progress', ''], 'Reply Received': ['In progress', ''], 'Waiting on Customer': ['Needs you', 'warn'], Escalated: ['Escalated', 'bad'] };
const ORDER_STATUS = { Delivered: ['Delivered', 'ok'], Activated: ['Not delivered', ''], Draft: ['Processing', ''] };
const MAX_CARDS = 6;

let nextId = 1;
const uid = () => `k${nextId++}`;
const short = (n) => String(n ?? '').replace(/^0+/, '');
const plural = (n, word) => `${n} ${word}${n === 1 ? '' : 's'}`;

export default class WdrVoicePortal extends LightningElement {
    @api gatewayUrl = 'ws://localhost:8787/ws';
    @api assistantName = 'Aanya';
    @api demoMobiles = 'Priya 98765 43210, Rohan 90123 45678, Arjun 93456 78012';

    mode = 'idle';
    voiceState = 'idle';
    messages = [];
    cards = [];
    partialText = '';
    errorText = '';
    verifyText = 'Not verified';
    verifyTone = '';
    languageLabel = '';
    muted = false;
    sms = null;
    client = null;
    micLevel = 0;
    queuedText = null;
    photoCase = null;
    year = new Date().getFullYear();
    logoUrl = `${BRAND}/warpdrive-logo.png`;
    suggestions = [
        { key: 's1', text: 'Where is my order?' },
        { key: 's2', text: 'Cancel my order' },
        { key: 's3', text: 'Return policy' }
    ];

    // ------------------------------------------------------------- view getters

    get rootClass() {
        return `page mode-${this.mode}`;
    }
    get orbWrapClass() {
        return `orb-wrap st-${this.voiceState}`;
    }
    get isBarsVisible() {
        return this.voiceState === 'speaking' || this.voiceState === 'thinking';
    }
    get isThinking() {
        return this.voiceState === 'thinking';
    }
    get stateLabel() {
        const name = this.assistantName;
        return {
            idle: `Tap to talk to ${name}`, connecting: 'Connecting…', listening: 'Listening…', thinking: `${name} is checking…`,
            speaking: `${name} is speaking`, ended: 'Call ended · tap to call again'
        }[this.voiceState] ?? '';
    }
    get verifyClass() {
        return `chip-status ${this.verifyTone}`;
    }
    get muteLabel() {
        return this.muted ? 'Unmute' : 'Mute';
    }
    get mutePressed() {
        return this.muted ? 'true' : 'false';
    }
    get inputDisabled() {
        return !this.client;
    }
    get hasCards() {
        return this.cards.length > 0;
    }
    get demoList() {
        return (this.demoMobiles || '').split(',').map((s) => s.trim()).filter(Boolean).map((n) => ({ key: n, n }));
    }
    get hasDemo() {
        return this.demoList.length > 0;
    }
    get phoneClass() {
        return this.sms ? 'phone show' : 'phone';
    }

    // ------------------------------------------------------------- lifecycle

    connectedCallback() {
        const tick = () => {
            if (!this.isConnectedFlag) return;
            let level = 0;
            if (this.voiceState === 'listening') level = Math.min(1, this.micLevel * 1.3);
            else if (this.voiceState === 'speaking') level = 0.3 + 0.2 * Math.sin(performance.now() / 170) * Math.sin(performance.now() / 430);
            const root = this.template.querySelector('.page');
            if (root) root.style.setProperty('--level', level.toFixed(3));
            window.requestAnimationFrame(tick);
        };
        this.isConnectedFlag = true;
        window.requestAnimationFrame(tick);
    }

    disconnectedCallback() {
        this.isConnectedFlag = false;
        if (this.client) this.client.stop();
        this.client = null;
    }

    renderedCallback() {
        const log = this.template.querySelector('.log');
        if (log && this.scrollPending) {
            log.scrollTop = log.scrollHeight;
            this.scrollPending = false;
        }
    }

    // ------------------------------------------------------------- call

    handleOrb() {
        if (this.client) this.endCall();
        else this.startCall();
    }

    async startCall() {
        if (this.client) return;
        this.errorText = '';
        this.mode = 'call';
        this.messages = [];
        this.cards = [];
        this.partialText = '';
        this.verifyText = 'Not verified';
        this.verifyTone = '';
        this.languageLabel = '';
        this.sms = null;
        this.voiceState = 'connecting';
        this.client = new VoiceClient({
            url: this.gatewayUrl,
            onEvent: (event) => this.onEvent(event),
            onLevel: (level) => { this.micLevel = level; },
            onConnection: (open) => { if (!open) this.finishCall(); }
        });
        try {
            await this.client.start();
            if (this.client && this.client.micError) {
                this.errorText = 'The microphone is blocked. You can type instead, or allow the microphone and call again.';
            }
        } catch (error) {
            this.errorText = (error && error.message) || 'Could not start the call.';
            this.finishCall();
        }
    }

    async endCall() {
        const active = this.client;
        this.client = null;
        if (active) await active.stop();
        this.finishCall();
    }

    finishCall() {
        if (this.client) {
            const active = this.client;
            this.client = null;
            active.stop();
        }
        if (this.voiceState === 'connecting' && !this.messages.length) {
            this.errorText = 'The voice service is not reachable. Start the WD Retail voice gateway on this computer (npm start), allow local network access, then try again.';
        } else if (this.voiceState !== 'idle' && this.voiceState !== 'ended') {
            this.addMessage('system', 'Call ended');
        }
        this.partialText = '';
        this.voiceState = 'ended';
        this.mode = 'ended';
        this.muted = false;
    }

    handleMute() {
        this.muted = !this.muted;
        if (this.client) this.client.setMuted(this.muted);
    }

    handleSuggestion(event) {
        const text = event.currentTarget.dataset.text;
        if (this.client) this.client.sendText(text);
        else {
            this.queuedText = text;
            this.startCall();
        }
    }

    handleSubmit(event) {
        event.preventDefault();
        const input = this.template.querySelector('.typer input');
        const text = (input.value || '').trim();
        if (!text || !this.client) return;
        this.client.sendText(text);
        input.value = '';
    }

    handlePhotoClick(event) {
        this.photoCase = event.currentTarget.dataset.case || null;
        this.template.querySelector('input[type="file"]').click();
    }

    async handlePhotoChange(event) {
        const file = event.target.files && event.target.files[0];
        event.target.value = '';
        if (!file || !this.client) return;
        try {
            const base64 = await shrink(file);
            this.addMessage('system', `Uploading photo${this.photoCase ? ` to case ${this.photoCase}` : ''}…`);
            this.client.send({ type: 'photo', caseNumber: this.photoCase, fileName: file.name.replace(/\.[^.]+$/, '') + '.jpg', base64 });
        } catch (e) {
            this.addMessage('system', 'That photo could not be read. Please try another one.');
        }
    }

    // ------------------------------------------------------------- gateway events

    onEvent(event) {
        switch (event.type) {
            case 'session':
                if (this.queuedText && this.client) {
                    this.client.sendText(this.queuedText);
                    this.queuedText = null;
                }
                break;
            case 'state':
                this.voiceState = event.state;
                break;
            case 'user_partial':
                this.partialText = `${event.text}…`;
                this.scrollPending = true;
                break;
            case 'user_final':
                this.partialText = '';
                if (event.language === 'photo') this.addMessage('system', 'Photo shared');
                else this.addMessage('caller', event.text);
                this.showLanguage(event.language);
                break;
            case 'agent_text':
                if (!event.stale) this.addMessage('agent', event.text);
                break;
            case 'sms':
                this.sms = { from: event.from || 'WDRETL', text: event.text, otp: event.otp || ((String(event.text).match(/\b(\d{6})\b/) || [])[1] || '') };
                break;
            case 'card':
                this.addCard(event.card);
                break;
            case 'photo_status':
                if (event.state === 'error') this.addMessage('system', event.message || 'The photo could not be added.');
                break;
            case 'error':
                this.errorText = event.message;
                break;
            default:
                break;
        }
    }

    addMessage(kind, text) {
        this.messages = [...this.messages, {
            key: uid(), text, isAgent: kind === 'agent', who: this.assistantName,
            cls: `msg ${kind}`
        }];
        this.scrollPending = true;
    }

    showLanguage(code) {
        const key = String(code ?? '').split('-')[0].toLowerCase();
        if (LANGS[key]) this.languageLabel = LANGS[key];
    }

    setVerify(tone, text) {
        this.verifyTone = tone;
        this.verifyText = text;
    }

    // ------------------------------------------------------------- cards

    addCard(card) {
        const view = this.cardView(card && card.type, (card && card.data) || {});
        if (!view) return;
        const old = this.cards.map((c) => ({ ...c, cls: c.cls.replace(' new', '') }));
        this.cards = [{ key: uid(), ...view, cls: `card new ${view.tone || ''}` }, ...old].slice(0, MAX_CARDS);
    }

    /** One card = kicker, title, optional pill, number, line, quote, list, meta, stars and photo action. */
    cardView(type, d) {
        const caseStatus = (raw, closed) => (closed ? ['Closed', 'ok'] : CASE_STATUS[raw] ?? [raw || 'Open', '']);
        const orderStatus = (raw) => ORDER_STATUS[raw] ?? [raw || '—', ''];
        const pill = ([text, tone]) => ({ text, cls: `pill ${tone}` });
        const list = (rows) => rows.map((r) => ({ key: uid(), left: r[0], right: r[1] || '' }));
        switch (type) {
            case 'otp_sent':
                this.setVerify('wait', `OTP sent to ··${String(d.maskedMobile ?? '').slice(-4)}`);
                return null;
            case 'verified':
                this.setVerify('ok', `Verified · ${d.firstName || d.name}`);
                this.sms = null;
                return null;
            case 'profiles':
                this.setVerify('wait', 'Choose a profile');
                return { kicker: 'Family number', title: 'Whose profile?', items: list((d.names || []).map((n) => [n])) };
            case 'notice':
                if (/locked/i.test(d.title)) this.setVerify('bad', 'Verification locked');
                return { kicker: d.title, title: d.text };
            case 'profile':
                return {
                    kicker: 'Profile', title: d.name,
                    line: `${plural(d.orders, 'order')} · ${plural(d.openCases, 'open request')}`,
                    meta: `Customer since ${d.since}${d.city ? ` · ${d.city}` : ''}`
                };
            case 'orders':
                return {
                    kicker: 'Recent orders', title: plural((d.items || []).length, 'order'),
                    items: list((d.items || []).slice(0, 4).map((o) => [`#${short(o.number)} · ${o.headline}`, orderStatus(o.rawStatus)[0]]))
                };
            case 'order':
                return {
                    kicker: `Order #${short(d.number)}`, title: d.headline, pill: pill(orderStatus(d.rawStatus)),
                    items: list((d.items || []).map((i) => [`${i.name} × ${i.qty}`, i.price])),
                    meta: `Ordered ${d.date} · ${d.amount}`
                };
            case 'eligibility': {
                const what = { cancel: 'Cancellation', return: 'Return', exchange: 'Exchange' }[d.intent] || 'Request';
                return {
                    kicker: `${what} check · order #${short(d.order)}`, title: d.eligible ? 'Possible' : 'Not possible',
                    pill: pill(d.eligible ? ['Eligible', 'ok'] : ['Not eligible', 'warn']), line: d.reason
                };
            }
            case 'cases':
                return {
                    kicker: d.scope === 'open' ? 'Open requests' : 'Recent requests', title: plural((d.items || []).length, 'request'),
                    items: list((d.items || []).slice(0, 4).map((c) => [c.subject, caseStatus(c.rawStatus, c.closed)[0]]))
                };
            case 'case':
                return {
                    kicker: `Case ${d.number}`, title: d.subject, pill: pill(caseStatus(d.rawStatus, d.closed)),
                    quote: d.latestUpdate ? d.latestUpdate.text : null,
                    meta: `Raised ${d.created} · Updated ${d.updated}${d.target ? ` · Target ${d.target}` : ''}`,
                    photoCase: d.closed ? null : d.number
                };
            case 'case_created':
                return {
                    kicker: d.safety ? 'Safety request logged · critical' : 'Request logged', pill: pill(['New', 'ok']),
                    number: d.number, line: d.subject,
                    meta: `${[d.category, d.subCategory].filter(Boolean).join(' › ')}${d.order ? ` · order #${short(d.order)}` : ''}`,
                    photoCase: d.number, tone: d.safety ? 'alert' : ''
                };
            case 'case_updated': {
                const label = { add_info: 'Update added', escalate: 'Escalated', callback: 'Call back requested', close: 'Closed as resolved' }[d.action] || 'Updated';
                return { kicker: `Case ${d.number}`, title: label, pill: pill(caseStatus(d.rawStatus, d.closed)), line: d.words ? `“${d.words}”` : null };
            }
            case 'article': {
                const text = String(d.snippet ?? '');
                return { kicker: 'Help article', title: d.title, line: text.length > 180 ? `${text.slice(0, 180)}…` : text };
            }
            case 'photo':
                return { kicker: `Case ${d.number}`, title: 'Photo added', pill: pill(['Received', 'ok']) };
            case 'feedback':
                return {
                    kicker: 'Thank you', title: 'Your rating',
                    stars: [1, 2, 3, 4, 5].map((n) => ({ key: uid(), cls: n <= d.rating ? 'star on' : 'star' }))
                };
            default:
                return null;
        }
    }
}

/** Shrinks a photo to at most 1280 px and returns JPEG base64 (no data: prefix). */
function shrink(file) {
    return new Promise((resolve, reject) => {
        const reader = new FileReader();
        reader.onload = () => {
            const image = new Image();
            image.onload = () => {
                const scale = Math.min(1, 1280 / Math.max(image.width, image.height));
                const canvas = document.createElement('canvas');
                canvas.width = Math.round(image.width * scale);
                canvas.height = Math.round(image.height * scale);
                canvas.getContext('2d').drawImage(image, 0, 0, canvas.width, canvas.height);
                resolve(canvas.toDataURL('image/jpeg', 0.82).split(',')[1]);
            };
            image.onerror = () => reject(new Error('unreadable'));
            image.src = reader.result;
        };
        reader.onerror = () => reject(new Error('unreadable'));
        reader.readAsDataURL(file);
    });
}
