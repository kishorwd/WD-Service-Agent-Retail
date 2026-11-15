/**
 * REST endpoints for the WD Retail voice gateway (the local Node service that does the speech). The gateway calls
 * them as its signed-in Salesforce user:
 *   POST /services/apexrest/wdr-voice/v1/events      {"sessionKey": "..."}                         -> {"events": [...]}
 *   POST /services/apexrest/wdr-voice/v1/transcript  {"sessionKey": "...", "transcript": "..."}   -> {"cases": ["00002851"]}
 *   POST /services/apexrest/wdr-voice/v1/photo       {"sessionKey", "caseNumber", "fileName", "base64"} -> {"caseNumber": "..."}
 * Photos can only go to a case of the profile verified in the same session.
 */
@RestResource(urlMapping='/wdr-voice/v1/*')
global with sharing class WDR_VoiceGatewayRest {

    /** Single entry point; the last path segment picks the operation. */
    @HttpPost
    global static void post() {
        RestRequest request = RestContext.request;
        RestResponse response = RestContext.response;
        response.addHeader('Content-Type', 'application/json');
        Map<String, Object> result = new Map<String, Object>();
        try {
            Map<String, Object> body = request.requestBody == null || request.requestBody.size() == 0
                ? new Map<String, Object>()
                : (Map<String, Object>) JSON.deserializeUntyped(request.requestBody.toString());
            String sessionKey = (String) body.get('sessionKey');
            String path = request.requestURI.substringAfterLast('/');
            if (path == 'events') {
                result.put('events', WDR_VoiceService.takeEvents(sessionKey));
            } else if (path == 'transcript') {
                result.put('cases', WDR_VoiceService.saveTranscript(sessionKey, (String) body.get('transcript')));
            } else if (path == 'photo') {
                String data = (String) body.get('base64');
                if (String.isBlank(data)) {
                    throw new WDR_VoiceService.VoiceException('No photo received.');
                }
                result.put('caseNumber', WDR_VoiceService.attachPhoto(sessionKey, (String) body.get('caseNumber'),
                    (String) body.get('fileName'), EncodingUtil.base64Decode(data)));
            } else {
                response.statusCode = 404;
                result.put('error', 'Unknown path');
            }
        } catch (WDR_VoiceService.VoiceException voiceError) {
            response.statusCode = 400;
            result.put('error', voiceError.getMessage());
        }
        response.responseBody = Blob.valueOf(JSON.serialize(result, true));
    }
}
