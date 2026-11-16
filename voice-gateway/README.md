# WD Retail Care: voice concierge (local gateway + portal)

A customer calls **Aanya**, WD Retail's voice assistant, from the WD Retail Care portal in a browser. Aanya verifies the
caller by registered mobile + OTP, then handles the whole case journey by voice, in **English, Hindi and nine other
Indian languages** (switching mid-call is fine). It can:
- track orders;
- check whether an order can be cancelled, returned or exchanged;
- log new requests;
- read the status and the latest update of existing requests;
- add information the team asked for;
- escalate a request, or ask the team for a call back;
- take a photo of the product;
- answer policy questions;
- collect a 1–5 rating.

While the caller talks, the **care desk** next to the call fills with live cards built from the org's own records: profile, orders, case timeline, eligibility check, new case number and more.

```
Browser (this portal, http://localhost:8787)
  │ mic audio (16 kHz PCM) + JSON events over WebSocket /ws
  ▼
Voice gateway (Node 20+, this folder, runs on your laptop)
  ├─ Sarvam AI   speech-to-text (saaras:v4, auto language) and text-to-speech (bulbul, female voices)
  ├─ Agentforce  Agent API: the WD_Retail_Voice_Concierge service agent does all reasoning and actions
  └─ Salesforce  Apex REST /wdr-voice/v1: portal cards, transcript on the case, photos on the case
```

The gateway is a "dumb pipe": all data access, rules and guardrails live in Salesforce (Agent Script + Apex
`WDR_VoiceService`). Every fact the assistant says comes from org records. Nothing is estimated, and empty fields are
said to be empty.

## Run it

**Before you start**
- Node 20 or newer.
- The Salesforce CLI (`sf`).
- Access to the org.
- A Sarvam AI API key.
- Chrome or Edge, with microphone access.

```powershell
cd voice-gateway
npm install
sf org login web -a DecathlonAI          # once; the gateway uses this CLI login
copy .env.example .env                   # then put your SARVAM_API_KEY in .env
npm start                                # http://localhost:8787
```

Open **http://localhost:8787**, allow the microphone and tap the orb.

To check the look without a call or any org data, open **http://localhost:8787/?preview=1**. It plays labelled sample cards.

### Demo customers (registered mobiles in the org)
| Say this mobile | Customer | Story |
|---|---|---|
| 98765 43210 | Priya Nair, Bengaluru | Case 00002840: Jogflow running shoes, sole separating after two runs. The team is waiting for her photos (use **Add a photo**). Order 00000229 is inside the 30-day return window |
| 90123 45678 | Rohan Mehta, Mumbai | Case 00002841: order 00000231 (hiking shoes and backpack) stuck at the courier hub, trek on 21 Nov, frustrated. The order can be cancelled; escalation and call back fit too |
| 93456 78012 | Arjun Kulkarni, Pune | Case 00002842: Rs 3,699 refund for returned shoes not credited, already escalated. Case 00002843: coupon FESTIVE15 question |

Each live case has an email thread, a resolved similar case, an AI summary, a Similar Case Insight, an Agentforce NBA and an AI draft reply, so it also looks complete in the Service Console. The older demo numbers (98123 45678, and 91234 56780 for the family "whose profile?" flow) still work. The data scripts are in `../scripts/voice-demo/demo-data-*.apex`.

The OTP is **not sent** in demo mode; it pops up on the demo phone on the page.

## Demo script (about 4 minutes)
1. *"What is the return policy for clearance sale items?"*: answered from the help articles; no verification needed.
2. *"Where is my order?"* → *"90123 45678"* (Rohan) → read the OTP from the demo phone → his orders appear.
3. Switch to Hindi: *"मेरी complaints का status क्या है?"*: the answer comes back in Hinglish, and the case cards show the latest update and timeline.
4. *"I want to cancel order 231"*: the eligibility card shows the reason from the order's own status → say *"yes"* → a case is logged on the FMCG record type, with Origin = Voice.
5. *"Can you escalate it?"* (or *"please have someone call me"*): the case is escalated, or a call-back task is created for the case owner.
6. Press **Add photo** on the case card: the photo is attached to the case, and Aanya acknowledges it.
7. *"That's all"* → rate 1–5: CSAT is saved on the case. Hang up: the transcript is saved on the case as an internal comment.
8. Open the case in Salesforce: the AI summary, next best action, similar case and articles work on it like on any FMCG case.

## Tests
```powershell
npm run journey     # typed caller journey (fast, no speech); logs a real case on the demo customer
npm run e2e         # spoken synthetic caller through Sarvam; add --no-case to skip logging a case
```
Both need the gateway running. `E2E_MOBILE` and `E2E_ORDER` pick the customer and the order.

## Settings (.env)
See `.env.example`. The most used:
- `AGENT_MODE`: `agentapi` (the published agent, default) or `preview` (the draft `.agent` file in `../force-app`, runs as your CLI user; for developers);
- `ASSISTANT_NAME`, `BRAND_NAME`, `GREETING_LANGUAGE` (`en`/`hi`);
- `DEMO_MOBILES`;
- `STT_SILENCE_MS`;
- `FILLERS`.

## Salesforce side (in this repo's `force-app`)
| Piece | What |
|---|---|
| `aiAuthoringBundles/WD_Retail_Voice_Concierge` | Agent Script service agent. The verification state machine is bound to variables, so the model never chooses record Ids |
| `classes/WDR_VoiceService` | All logic: OTP, profiles (Contact.MobilePhone), orders, eligibility, cases (FMCG record type, org categories), updates, feedback, help search, cards |
| `classes/WDR_Voice_*` | 11 invocable actions (thin wrappers) |
| `classes/WDR_VoiceGatewayRest` | `/wdr-voice/v1/events`, `/transcript` and `/photo`, used by the gateway |
| `objects/WDR_Voice_Verification__c` | One OTP verification per call (and the transcript) |
| `objects/WDR_Voice_Event__c` | Portal cards, keyed by gateway session |
| `objects/WDR_Voice_Article__c` | Copy of published Knowledge (the agent user cannot read Knowledge). Refresh with `WDR_VoiceArticleSync.sync();` |
| `permissionsets/WDR_Voice_Agent_Access` | Classes and objects for the agent user and admins |

## Good to know
- **Latency:** most of each turn is Agentforce (2–3.5 s). The reply is streamed, and short context-aware fillers ("let me check that for you") cover the wait.
- **Privacy:** audio and transcripts go to Sarvam AI, outside the Einstein Trust Layer. For production you'd need:
  - a Sarvam DPA with no retention;
  - a DPDP review;
  - real SMS for the OTP, with the OTP hashed.
- **Don't expose this gateway publicly** without the org owner's OK: it can reach the org.
