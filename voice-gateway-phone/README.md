# WD Retail phone gateway

Connects Exotel phone calls to the Agentforce phone agent, with Sarvam speech. Separate from the website gateway (`voice-gateway`, port 8787) and the care-team demo (`voice-gateway-team`, port 8788). This one uses port 8789.

- **Incoming:** the caller's number is matched to a customer, they confirm their name, and the agent logs the case. Unknown callers get a case too, with their name and number.
- **Outgoing:** the gateway takes queued calls from Salesforce, dials them, asks for the missing details and saves them on the case.

```
phone <-> Exotel <-> cloudflared <-> this gateway <-> Sarvam (speech) and Agentforce (answers, Apex actions)
```

## Status (24 Dec 2026)

- **Works on real Exotel calls:** incoming calls that log a case, outgoing calls that ask for a missing detail, and the automatic call-back after a new case. Tested on an Exotel trial account with three phones.
- **Not running.** The gateway and tunnel run on a computer only while testing. See "Start again".
- The agent is **not published**. The gateway uses the draft (`AGENT_MODE=preview`).
- Replies averaged about 3 to 4 seconds on real calls; a few took 8 to 12 seconds. Most of that is the agent, not the speech.
- Moving the phone call to Gemini is on hold. If it is picked up again, keep Sarvam for the voice and use Gemini only for the answers.

## Set up

1. `npm install`
2. Fill in the Exotel lines of `.env` (Account SID, API key, token, ExoPhone). Mumbai accounts use `https://api.in.exotel.com`, Singapore accounts `https://api.exotel.com`.
3. Start the tunnel: `cloudflared tunnel --url http://127.0.0.1:8789`. Put the host name it prints in `PUBLIC_HOST`. It changes every time the tunnel restarts.
4. `npm start`
5. In the Exotel flow, open the **Voicebot** applet and set the URL to
   `wss://<PUBLIC_HOST>/exotel/<STREAM_SECRET>?sample-rate=8000`

## Start again

The tunnel gets a new address every time, so the order matters:

1. Start the tunnel (step 3 above) and put the new host name in `PUBLIC_HOST`.
2. `npm start`, then check that `https://<PUBLIC_HOST>/health` answers.
3. In the Voicebot applet, replace only the host name in the URL and save the flow.

With `DIALER=on`, calls already queued in Salesforce are dialled as soon as the gateway starts. For a fixed address, use a named Cloudflare tunnel (needs a domain) or a small cloud server.

## Add a tester

On an Exotel trial, outgoing calls reach only numbers verified in the Exotel account. Other numbers fail with `403 ... not yet KYC compliant`.

1. Verify the number in Exotel.
2. Add it to `ALLOWED_NUMBERS` and restart the gateway.
3. Put it on a customer account in Salesforce. `scripts/phone-demo` has scripts for test customers, orders and a case; fill in the mobile number first.

A queued call keeps the number it was queued with. If the customer's number changes, queue a new call.

## Outgoing calls

Outgoing calls need `DIALER=on` and `ALLOWED_NUMBERS`. The gateway dials only the numbers on that list, between `CALL_START_HOUR` and `CALL_END_HOUR` India time.

## Test

| Command | What it does |
|---|---|
| `npm test` | Offline checks: message format, pacing, dialler safety |
| `node test/simulate.mjs in 9812345678 "Yes" "My order has not come"` | A pretend customer calls in. Uses the real org and Sarvam, and logs a real case |
| `node test/simulate.mjs out "Yes" "It is 205" "Yes"` | Stands in for Exotel and answers the next queued call |

For `out`, start the gateway with `EXOTEL_API_BASE_URL=http://127.0.0.1:8799 PUBLIC_SCHEME=ws PUBLIC_HOST=127.0.0.1:8789 DIALER=on` so nothing reaches the real Exotel.

## Salesforce parts

- `WDR_Phone_Call__c`: one record per call, with questions, answers, attempts, outcome and transcript.
- `WDR_PhoneService`: all rules. `WDR_PhoneRest` serves this gateway; `WDR_Phone_*` classes are the agent's actions.
- `WD_Retail_Phone_Agent`: the agent. After changing it, run `node voice-gateway-phone/tools/sync-interim-agent.mjs WD_Retail_Phone_Agent` from the project root to refresh the copy used in preview mode.
- Flows `WDR_Phone_Callback_New_Case` and `WDR_Phone_Callback_Waiting` queue calls automatically. **Both are off** in DecathlonAI. `WDR_Phone_Callback_New_Case` was tested and then switched off on 24 Dec 2026; activate it in Setup > Flows to use it again. It checks every new FMCG case after 5 minutes, and calls came 6 to 9 minutes after the case. `WDR_Phone_Callback_Waiting` was never switched on.
- Case action "Call customer with AI" queues a call by hand. Add it to the case page layout to show it.

An unanswered call is tried 3 times, 2 hours apart. After that the case owner gets a task.

## Known problems (not fixed)

- **Long transcripts are not saved.** A case comment holds 4,000 characters; a long Hindi call exceeds that and the save at the end of the call fails. The code is `WDR_VoiceService.saveTranscript`, which the website agent also uses.
- **Order not checked on a call-back.** Any order of that customer is linked, without checking that the product fits the case or waiting for a yes.
- **Name check is weak.** On an outgoing call, someone who answered "No" to "Am I speaking with <name>?" was accepted after repeating that name.
- **Loudspeaker echo.** On loudspeaker the assistant can hear itself. `withoutEcho` (`src/text.mjs`) removes its own words for a few seconds after it stops speaking. This passes the offline tests but is not yet proven on a real loudspeaker call: keep the speaker off, or do a trial call first.
- **Noisy or fast speech** can be misheard ("shoes" as "suit" led to a second case), and the agent sometimes interrupts the caller.

## Before real customers

1. Fix the problems above.
2. Complete Exotel KYC.
3. Publish the agent. It needs its own agent user with `WDR_Phone_Agent_Access`.
4. Move the gateway to a server that is always on.

## Limits to know

- Identity is "registered number plus name confirmed". Caller numbers can be faked, so this is weaker than the website's OTP. Agree this with the client before real use.
- Before calling real customers in India, register the automated calls and the numbers used with the telecom provider.
