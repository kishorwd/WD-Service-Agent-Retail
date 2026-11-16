// WD Retail Care portal: the call and the live details panel (cards built from Salesforce data).
import { VoiceClient } from './voiceClient.js';

const $ = (id) => document.getElementById(id);
const esc = (value) => String(value ?? '').replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));

const LANGS = { en: 'English', hi: 'हिन्दी', mr: 'मराठी', bn: 'বাংলা', gu: 'ગુજરાતી', pa: 'ਪੰਜਾਬੀ', ta: 'தமிழ்', te: 'తెలుగు', kn: 'ಕನ್ನಡ', ml: 'മലയാളം', od: 'ଓଡ଼ିଆ', or: 'ଓଡ଼ିଆ' };

let cfg = { assistant: 'Aanya', brand: 'WD Retail', demoMobiles: [] };
let client = null;
let partialEl = null;
let typingEl = null;
let muted = false;
let state = 'idle';
let micLevel = 0;
let queuedText = null;
let photoCase = null;
let phoneTimer = null;

const stateLabel = (s) => ({
    idle: `Tap to talk to ${cfg.assistant}`, connecting: 'Connecting…', listening: 'Listening…', thinking: `${cfg.assistant} is checking…`,
    speaking: `${cfg.assistant} is speaking`, ended: 'Call ended · tap to call again',
}[s] ?? s);

// ---------------------------------------------------------------- setup

$('year').textContent = new Date().getFullYear();
fetch('/config').then((r) => r.json()).then((c) => {
    cfg = { ...cfg, ...c };
    document.querySelectorAll('[data-bind="assistant"]').forEach((el) => { el.textContent = cfg.assistant; });
    $('smsFrom').textContent = cfg.smsSender ?? 'WDRETL';
    if (cfg.demoMobiles?.length) {
        $('demoHints').hidden = false;
        $('demoList').innerHTML = cfg.demoMobiles.map((m) => `<b>${m.label ? `${esc(m.label)} · ` : ''}${esc(m.number)}</b>`).join('');
    }
    if (state === 'idle') $('statePill').textContent = stateLabel('idle');
}).catch(() => {});

$('orb').addEventListener('click', () => (client ? endCall() : startCall()));
$('endBtn').addEventListener('click', endCall);
$('muteBtn').addEventListener('click', () => {
    muted = !muted;
    client?.setMuted(muted);
    $('muteBtn').setAttribute('aria-pressed', String(muted));
    $('muteBtn').textContent = muted ? 'Unmute' : 'Mute';
});
$('typer').addEventListener('submit', (event) => {
    event.preventDefault();
    const text = $('textInput').value.trim();
    if (!text || !client) return;
    client.sendText(text);
    $('textInput').value = '';
});
$('chips').addEventListener('click', (event) => {
    const chip = event.target.closest('.chip');
    if (!chip) return;
    if (client) client.sendText(chip.textContent);
    else { queuedText = chip.textContent; startCall(); }
});
$('cards').addEventListener('click', (event) => {
    const button = event.target.closest('[data-photo]');
    if (!button) return;
    photoCase = button.dataset.photo || null;
    $('photoInput').click();
});
$('photoInput').addEventListener('change', async () => {
    const file = $('photoInput').files?.[0];
    $('photoInput').value = '';
    if (!file || !client) return;
    try {
        const base64 = await shrink(file);
        addSystem(`Uploading photo${photoCase ? ` to case ${photoCase}` : ''}…`);
        client.send({ type: 'photo', caseNumber: photoCase, fileName: file.name.replace(/\.[^.]+$/, '') + '.jpg', base64 });
    } catch {
        addSystem('That photo could not be read. Please try another one.');
    }
});

// ---------------------------------------------------------------- call

async function startCall() {
    if (client) return;
    hideError();
    document.body.dataset.mode = 'call';
    $('log').innerHTML = '';
    $('cards').innerHTML = '<p class="hint">Verified details appear here as you talk.</p>';
    setVerify('', 'Not verified');
    $('langPill').hidden = true;
    hidePhone();
    setState('connecting');
    const url = `${location.protocol === 'https:' ? 'wss' : 'ws'}://${location.host}/ws`;
    client = new VoiceClient({ url, onEvent, onLevel: (level) => { micLevel = level; }, onConnection: (open) => { if (!open) finishCall(); } });
    try {
        await client.start();
        if (client?.micError) showError('The microphone is blocked. You can type instead, or allow the microphone and call again.');
        $('orb').setAttribute('aria-label', 'End the call');
    } catch (err) {
        showError(err.message);
        finishCall();
    }
}

async function endCall() {
    const active = client;
    client = null;
    if (active) await active.stop();
    finishCall();
}

function finishCall() {
    if (client) { const c = client; client = null; c.stop(); }
    removeTyping();
    if (partialEl) { partialEl.remove(); partialEl = null; }
    if (state !== 'idle' && state !== 'ended') addSystem('Call ended');
    setState('ended');
    document.body.dataset.mode = 'ended';
    $('orb').setAttribute('aria-label', 'Start talking');
    muted = false;
    $('muteBtn').setAttribute('aria-pressed', 'false');
    $('muteBtn').textContent = 'Mute';
}

function setState(next) {
    state = next;
    $('orbWrap').dataset.state = next;
    $('statePill').textContent = stateLabel(next);
    const typing = next === 'thinking';
    $('textInput').disabled = !client && next !== 'connecting';
    if (typing) showTyping(); else removeTyping();
}

// the orb follows the microphone while listening, and breathes while speaking
(function animate() {
    let level = 0;
    if (state === 'listening') level = Math.min(1, micLevel * 1.3);
    else if (state === 'speaking') level = 0.3 + 0.2 * Math.sin(performance.now() / 170) * Math.sin(performance.now() / 430);
    document.documentElement.style.setProperty('--level', level.toFixed(3));
    requestAnimationFrame(animate);
})();

// ---------------------------------------------------------------- gateway events

function onEvent(event) {
    switch (event.type) {
        case 'session':
            if (queuedText) { client?.sendText(queuedText); queuedText = null; }
            break;
        case 'state':
            setState(event.state);
            break;
        case 'user_partial':
            if (!partialEl) partialEl = addMessage('caller partial', '');
            partialEl.textContent = event.text + '…';
            scrollLog();
            break;
        case 'user_final':
            if (partialEl) { partialEl.remove(); partialEl = null; }
            if (event.language === 'photo') addSystem('Photo shared');
            else addMessage('caller', event.text);
            showLanguage(event.language);
            break;
        case 'agent_text':
            if (event.stale) break;
            removeTyping();
            addMessage('agent', event.text);
            break;
        case 'sms':
            showPhone(event);
            break;
        case 'card':
            renderCard(event.card);
            break;
        case 'photo_status':
            if (event.state === 'error') addSystem(event.message || 'The photo could not be added.');
            break;
        case 'metrics':
            if (event.responseMs) console.info(`[voice] answered in ${event.responseMs} ms (stt ${event.sttMs}, agent ${event.agentMs}, tts ${event.ttsMs})`);
            break;
        case 'error':
            showError(event.message);
            break;
        default:
            break;
    }
}

// ---------------------------------------------------------------- conversation

function addMessage(kind, text) {
    const el = document.createElement('div');
    el.className = `msg ${kind}`;
    if (kind === 'agent') {
        el.innerHTML = `<span class="who">${esc(cfg.assistant)}</span><span class="text"></span>`;
        el.querySelector('.text').textContent = text;
    } else {
        el.textContent = text;
    }
    $('log').appendChild(el);
    scrollLog();
    return el;
}

function addSystem(text) {
    const el = document.createElement('div');
    el.className = 'msg system';
    el.textContent = text;
    $('log').appendChild(el);
    scrollLog();
}

function showTyping() {
    if (typingEl) return;
    typingEl = document.createElement('div');
    typingEl.className = 'typing';
    typingEl.innerHTML = '<i></i><i></i><i></i>';
    $('log').appendChild(typingEl);
    scrollLog();
}

function removeTyping() {
    typingEl?.remove();
    typingEl = null;
}

function scrollLog() {
    $('log').scrollTop = $('log').scrollHeight;
}

function showLanguage(code) {
    const key = String(code ?? '').split('-')[0].toLowerCase();
    if (!LANGS[key]) return;
    $('langPill').hidden = false;
    $('langPill').textContent = LANGS[key];
}

function setVerify(tone, text) {
    $('verifyChip').className = `chip-status ${tone}`;
    $('verifyChip').innerHTML = `<i></i><span>${esc(text)}</span>`;
}

function showError(message) {
    $('error').hidden = false;
    $('error').textContent = message;
}

function hideError() {
    $('error').hidden = true;
}

// ---------------------------------------------------------------- demo phone

function showPhone({ text, otp, from }) {
    $('smsFrom').textContent = from || 'WDRETL';
    $('smsText').textContent = text || '';
    $('smsOtp').textContent = otp || (String(text).match(/\b(\d{6})\b/) || [])[1] || '';
    $('phone').classList.add('show');
    $('phone').setAttribute('aria-hidden', 'false');
    clearTimeout(phoneTimer);
    phoneTimer = setTimeout(hidePhone, 90000);
}

function hidePhone() {
    $('phone').classList.remove('show');
    $('phone').setAttribute('aria-hidden', 'true');
}

// ---------------------------------------------------------------- details cards

const caseStatus = (raw, closed) => (closed ? ['Closed', 'ok'] : ({
    New: ['New', ''], Working: ['In progress', ''], 'Reply Received': ['In progress', ''], 'Waiting on Customer': ['Needs you', 'warn'], Escalated: ['Escalated', 'bad'],
}[raw] ?? [raw || 'Open', '']));
const orderStatus = (raw) => ({ Delivered: ['Delivered', 'ok'], Activated: ['Not delivered', ''], Draft: ['Processing', ''] }[raw] ?? [raw || '—', '']);
const pill = ([text, tone]) => `<span class="pill ${tone}">${esc(text)}</span>`;
const head = (kicker, title, right = '') => `<div class="card-head"><div class="t"><div class="kicker">${esc(kicker)}</div><div class="title">${title}</div></div>${right}</div>`;
const photoAct = (number) => `<button type="button" class="act" data-photo="${esc(number ?? '')}">Add a photo</button>`;
const shortOrder = (n) => String(n ?? '').replace(/^0+/, '');
const STAR = '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M12 17.3 18.2 21l-1.6-7L22 9.2l-7.2-.6L12 2 9.2 8.6 2 9.2 7.4 14l-1.6 7z"/></svg>';

const RENDER = {
    otp_sent: (d) => { setVerify('wait', `OTP sent to ··${String(d.maskedMobile ?? '').slice(-4)}`); return null; },
    verified: (d) => { setVerify('ok', `Verified · ${d.firstName || d.name}`); hidePhone(); return null; },
    profiles: (d) => {
        setVerify('wait', 'Choose a profile');
        return head('Family number', 'Whose profile?') + `<ul class="items">${(d.names || []).map((n) => `<li><span>${esc(n)}</span></li>`).join('')}</ul>`;
    },
    notice: (d) => {
        if (/locked/i.test(d.title)) setVerify('bad', 'Verification locked');
        return head(d.title, esc(d.text));
    },
    profile: (d) => head('Profile', esc(d.name))
        + `<p class="line">${esc(d.orders)} order${d.orders === 1 ? '' : 's'} · ${esc(d.openCases)} open request${d.openCases === 1 ? '' : 's'}</p>`
        + `<p class="meta">Customer since ${esc(d.since)}${d.city ? ` · ${esc(d.city)}` : ''}</p>`,
    orders: (d) => head('Recent orders', `${(d.items || []).length} orders`)
        + `<ul class="items">${(d.items || []).slice(0, 4).map((o) => `<li><span>#${esc(shortOrder(o.number))} · ${esc(o.headline)}</span><span>${esc(orderStatus(o.rawStatus)[0])}</span></li>`).join('')}</ul>`,
    order: (d) => head(`Order #${shortOrder(d.number)}`, esc(d.headline), pill(orderStatus(d.rawStatus)))
        + `<ul class="items">${(d.items || []).map((i) => `<li><span>${esc(i.name)} × ${esc(i.qty)}</span><span>${esc(i.price)}</span></li>`).join('')}</ul>`
        + `<p class="meta">Ordered ${esc(d.date)} · ${esc(d.amount)}</p>`,
    eligibility: (d) => {
        const what = { cancel: 'Cancellation', return: 'Return', exchange: 'Exchange' }[d.intent] ?? 'Request';
        return head(`${what} check · order #${shortOrder(d.order)}`, d.eligible ? 'Possible' : 'Not possible', pill(d.eligible ? ['Eligible', 'ok'] : ['Not eligible', 'warn']))
            + `<p class="line">${esc(d.reason)}</p>`;
    },
    cases: (d) => head(d.scope === 'open' ? 'Open requests' : 'Recent requests', `${(d.items || []).length} request${(d.items || []).length === 1 ? '' : 's'}`)
        + `<ul class="items">${(d.items || []).slice(0, 4).map((c) => `<li><span>${esc(c.subject)}</span><span>${esc(caseStatus(c.rawStatus, c.closed)[0])}</span></li>`).join('')}</ul>`,
    case: (d) => head(`Case ${d.number}`, esc(d.subject), pill(caseStatus(d.rawStatus, d.closed)))
        + (d.latestUpdate ? `<div class="quote">${esc(d.latestUpdate.text)}</div>` : '')
        + `<p class="meta">Raised ${esc(d.created)} · Updated ${esc(d.updated)}${d.target ? ` · Target ${esc(d.target)}` : ''}</p>`
        + (d.closed ? '' : photoAct(d.number)),
    case_created: (d) => ({
        cls: d.safety ? 'alert' : '',
        html: head(d.safety ? 'Safety request logged · critical' : 'Request logged', '', pill(['New', 'ok']))
            + `<div class="number">${esc(d.number)}</div><p class="line">${esc(d.subject)}</p>`
            + `<p class="meta">${esc([d.category, d.subCategory].filter(Boolean).join(' › '))}${d.order ? ` · order #${esc(shortOrder(d.order))}` : ''}</p>`
            + photoAct(d.number),
    }),
    case_updated: (d) => {
        const label = { add_info: 'Update added', escalate: 'Escalated', callback: 'Call back requested', close: 'Closed as resolved' }[d.action] ?? 'Updated';
        return head(`Case ${d.number}`, label, pill(caseStatus(d.rawStatus, d.closed))) + (d.words ? `<p class="line">“${esc(d.words)}”</p>` : '');
    },
    article: (d) => head('Help article', esc(d.title)) + `<p class="line">${esc(String(d.snippet ?? '').slice(0, 180))}${String(d.snippet ?? '').length > 180 ? '…' : ''}</p>`,
    photo: (d) => head(`Case ${d.number}`, 'Photo added', pill(['Received', 'ok'])),
    feedback: (d) => head('Thank you', 'Your rating') + `<div class="stars">${[1, 2, 3, 4, 5].map((n) => `<span class="${n <= d.rating ? '' : 'off'}">${STAR}</span>`).join('')}</div>`,
};

function renderCard(card) {
    const render = RENDER[card?.type];
    if (!render) return;
    const out = render(card.data ?? {});
    if (!out) return;
    const { html, cls } = typeof out === 'string' ? { html: out, cls: '' } : out;
    const host = $('cards');
    host.querySelector('.hint')?.remove();
    host.querySelectorAll('.card.new').forEach((el) => el.classList.remove('new'));
    const el = document.createElement('article');
    el.className = `card new ${cls ?? ''}`;
    el.innerHTML = html;
    host.prepend(el);
    while (host.children.length > 6) host.lastElementChild.remove();
    host.scrollTop = 0;
}

// ---------------------------------------------------------------- design preview (?preview=1)
// Plays labelled SAMPLE events through the same renderers, with no call and no Salesforce data.
if (new URLSearchParams(location.search).has('preview')) {
    document.body.dataset.mode = 'call';
    setVerify('', 'Not verified');
    const sample = [
        { type: 'state', state: 'speaking' },
        { type: 'agent_text', text: `Hi, I'm ${cfg.assistant}, your WD Retail assistant. How can I help you today?` },
        { type: 'user_final', text: 'मेरा order कहाँ है?', language: 'hi-IN' },
        { type: 'agent_text', text: 'ज़रूर, पहले आपको verify कर लेती हूँ। आपका registered mobile number क्या है?' },
        { type: 'sms', text: '482913 is your OTP to verify your WD Retail profile. Valid for 5 minutes. (sample)', otp: '482913', from: 'WDRETL' },
        { type: 'card', card: { type: 'otp_sent', data: { maskedMobile: 'ending 5678' } } },
        { type: 'card', card: { type: 'verified', data: { firstName: 'Riya', name: 'Riya Sample' } } },
        { type: 'user_final', text: 'I want to cancel order 123', language: 'en-IN' },
        { type: 'card', card: { type: 'order', data: { number: '00000123', headline: 'Trail Running Shoe and Sports Socks', date: '07 Jul 2026', rawStatus: 'Activated', amount: '₹4,698',
            items: [{ name: 'Trail Running Shoe', qty: 1, price: '₹3,999' }, { name: 'Sports Socks', qty: 1, price: '₹699' }] } } },
        { type: 'card', card: { type: 'eligibility', data: { order: '00000123', intent: 'cancel', eligible: true, reason: 'It is confirmed and not delivered yet, so it can be cancelled.' } } },
        { type: 'agent_text', text: 'Riya, order 123 is not delivered yet, so I can cancel it. Shall I log the cancellation?' },
        { type: 'user_final', text: 'Yes please', language: 'en-IN' },
        { type: 'card', card: { type: 'case_created', data: { number: '00009002', subject: 'Cancel order 00000123', category: 'Order & Delivery', order: '00000123' } } },
        { type: 'agent_text', text: 'Done. Your request number is 0 0 0 0 9 0 0 2. Anything else?' },
        { type: 'state', state: 'listening' },
    ];
    sample.forEach((event, i) => setTimeout(() => onEvent(event), 120 * i));
}

// ---------------------------------------------------------------- photos

/** Shrinks a photo to at most 1280 px and returns JPEG base64 (no data: prefix). */
function shrink(file) {
    return new Promise((resolve, reject) => {
        const image = new Image();
        const url = URL.createObjectURL(file);
        image.onload = () => {
            const scale = Math.min(1, 1280 / Math.max(image.width, image.height));
            const canvas = document.createElement('canvas');
            canvas.width = Math.round(image.width * scale);
            canvas.height = Math.round(image.height * scale);
            canvas.getContext('2d').drawImage(image, 0, 0, canvas.width, canvas.height);
            URL.revokeObjectURL(url);
            resolve(canvas.toDataURL('image/jpeg', 0.82).split(',')[1]);
        };
        image.onerror = () => { URL.revokeObjectURL(url); reject(new Error('unreadable')); };
        image.src = url;
    });
}
