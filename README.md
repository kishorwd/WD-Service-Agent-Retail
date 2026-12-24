# WD Service Agent: Retail voice concierge

**Aanya** is the voice assistant of WD Retail, a demo sports and footwear retailer. Customers talk to her on the WD
Retail Care portal in English, Hindi or nine other Indian languages, and she handles the case lifecycle end to end:
- verification by registered mobile + OTP;
- order tracking;
- cancellation and return checks;
- logging new requests;
- status and latest updates of existing requests;
- adding information, escalating, and requesting a call back;
- product photos on the case;
- policy answers and a 1–5 rating.

Every fact comes from the Salesforce org.

| Folder | What |
|---|---|
| [`voice-gateway/`](voice-gateway/README.md) | Local Node gateway (Sarvam AI speech ⇄ Agentforce Agent API) and the customer portal. **Start here.** |
| `force-app/main/default/` | Salesforce side: Agent Script service agent `WD_Retail_Voice_Concierge`, Apex `WDR_VoiceService` + 11 actions, REST for the gateway, 3 objects, permission set |
| [`voice-gateway-phone/`](voice-gateway-phone/README.md) | Phone agent: customers call an Exotel number and a case is logged; the AI calls back for missing details. Status, restart steps and known problems are in its README. Salesforce side: `WD_Retail_Phone_Agent`, `WDR_Phone*` |
| `scripts/phone-demo/` | Test customers, orders and a case for the phone agent |
| `scripts/voice-demo/` | Dry run of a voice case insert (proves no emails, async jobs or callouts) and the demo-mobile revert script |

## Quick start (demo)
```powershell
cd voice-gateway
npm install
sf org login web -a DecathlonAI      # the shared demo org login
copy .env.example .env               # add SARVAM_API_KEY
npm start                            # open http://localhost:8787
```

## Deploying the Salesforce side to an org
```powershell
sf project deploy start -o <alias> --source-dir force-app/main/default --test-level RunSpecifiedTests --tests WDR_VoiceServiceTest
sf apex run -o <alias> --file scripts/voice-demo/sync-articles.apex        # copy published Knowledge for the agent
```

The service agent then needs:
1. its own Einstein Agent User, with the permission sets `AgentforceServiceAgentUser` and `WDR_Voice_Agent_Access`, set as `default_agent_user` in the `.agent` file;
2. publishing: `sf agent publish authoring-bundle -n WD_Retail_Voice_Concierge`;
3. activation: `sf agent activate -n WD_Retail_Voice_Concierge --version <n>`.

The Apex is written for the demo org's FMCG case model (`FMCG_Case` record type and its category fields). Adapt
`WDR_VoiceService.CATEGORIES` and the field names for another org.

## Keys
Never commit a `.env` file or any API key; `.gitignore` covers them.
