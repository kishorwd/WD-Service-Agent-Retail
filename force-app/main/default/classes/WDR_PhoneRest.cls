/**
 * REST endpoints for the phone gateway (voice-gateway-phone), called as its signed-in Salesforce user:
 *   POST /services/apexrest/wdr-phone/v1/start     {sessionKey, callSid, phone, callId}   a call connected
 *   POST /services/apexrest/wdr-phone/v1/identity  {callId}                               the person confirmed the name
 *   POST /services/apexrest/wdr-phone/v1/next      {}                                     next call to dial
 *   POST /services/apexrest/wdr-phone/v1/dialed    {callId, callSid}
 *   POST /services/apexrest/wdr-phone/v1/missed    {callId, status, detail}
 *   POST /services/apexrest/wdr-phone/v1/finish    {callId, transcript, seconds, outcome}
 */
@RestResource(urlMapping='/wdr-phone/v1/*')
global with sharing class WDR_PhoneRest {

    /** Single entry point; the last path segment picks the operation. */
    @HttpPost
    global static void post() {
        RestRequest request = RestContext.request;
        RestResponse response = RestContext.response;
        response.addHeader('Content-Type', 'application/json');
        Object result;
        try {
            Map<String, Object> body = request.requestBody == null || request.requestBody.size() == 0
                ? new Map<String, Object>()
                : (Map<String, Object>) JSON.deserializeUntyped(request.requestBody.toString());
            String callId = (String) body.get('callId');
            switch on request.requestURI.substringAfterLast('/') {
                when 'start' {
                    result = WDR_PhoneService.startCall((String) body.get('sessionKey'), (String) body.get('callSid'), (String) body.get('phone'), callId);
                }
                when 'identity' {
                    result = WDR_PhoneService.confirmIdentity(callId);
                }
                when 'next' {
                    result = new Map<String, Object>{ 'call' => WDR_PhoneService.nextCall() };
                }
                when 'dialed' {
                    WDR_PhoneService.markDialed(callId, (String) body.get('callSid'));
                    result = new Map<String, Object>{ 'ok' => true };
                }
                when 'missed' {
                    result = new Map<String, Object>{ 'status' => WDR_PhoneService.markMissed(callId, (String) body.get('status'), (String) body.get('detail')) };
                }
                when 'finish' {
                    result = WDR_PhoneService.finishCall(callId, (String) body.get('transcript'), (Integer) body.get('seconds'), (String) body.get('outcome'));
                }
                when else {
                    response.statusCode = 404;
                    result = new Map<String, Object>{ 'error' => 'Unknown path' };
                }
            }
        } catch (WDR_PhoneService.PhoneException phoneError) {
            response.statusCode = 400;
            result = new Map<String, Object>{ 'error' => phoneError.getMessage() };
        }
        response.responseBody = Blob.valueOf(JSON.serialize(result, true));
    }
}
