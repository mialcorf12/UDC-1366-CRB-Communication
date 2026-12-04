@isTest
private class CRBCommunicationTest
{
    private static final String TOKEN_RESPONSE = '{"access_token":"mock-token-123"}';

    private static final String MESSAGES_RESPONSE =
        '{"results":{' +
            '"current_thread":[' +
                '{"id":1001,"created_at":"2024-01-05T19:47:06Z","created_by":501,"message_type":"MESSAGE_WITH_REPLY","button_enable":true,' +
                '"body":"{\\"subject\\":\\"Please review the case\\",\\"content\\":\\"It has been designed.\\"}","plan_name":"Standard Plan"},' +
                '{"id":1002,"created_at":"2024-01-06T10:15:00Z","created_by":502,"message_type":"MESSAGE_SELECTED","button_enable":false,' +
                '"body":"{\\"subject\\":\\"\\",\\"content\\":\\"Looks good, thanks.\\"}","plan_name":""}' +
            '],' +
            '"previous_thread":[' +
                '{"id":900,"created_at":"2023-12-01T08:00:00Z","created_by":501,"message_type":"MESSAGE","button_enable":false,' +
                '"body":"{\\"subject\\":\\"Older subject\\",\\"content\\":\\"Older content\\"}","plan_name":"Prior Plan"}' +
            '],' +
            '"users_avatar":[' +
                '{"id":501,"first_name":"Test","last_name":"Uassist","avatar_colour":"#16AADC","avatar_link":"-","title_name":{"type_name":"uAssist User"}},' +
                '{"id":502,"first_name":"Test","last_name":"Doctor","avatar_colour":"#739EFF","avatar_link":"-","title_name":{"type_name":"Doctor"}}' +
            ']' +
        '}}';

    private static final String CASE_RESPONSE = '{"result":{"caseDisposition":"REVIEW_PLAN"}}';

    private class CalloutRouterMock implements HttpCalloutMock
    {
        public HTTPResponse respond(HTTPRequest req)
        {
            HttpResponse res = new HttpResponse();
            res.setStatusCode(200);
            String endpoint = req.getEndpoint();

            if (endpoint.contains('/oauth') || endpoint.endsWith('token') || req.getBody() != null && req.getBody().startsWith('grant_type=')) {
                res.setBody(TOKEN_RESPONSE);
            } else if (endpoint.contains('/patient-mgmt/v2/')) {
                res.setBody(CASE_RESPONSE);
            } else if (endpoint.contains('/messages') && req.getMethod() == 'GET') {
                res.setBody(MESSAGES_RESPONSE);
            } else {
                // POST /messages, POST orchestration/.../messages/, PUT /messages/{id}
                res.setBody('{}');
            }
            return res;
        }
    }

    private static Id createTestOrder()
    {
        // uLab_Order__c.uLab_Acct_Number__c is a formula (TEXT(uLab_Case__r.Account__r.uLab_Acct_Number__c)),
        // so the account number has to be seeded on the related Account instead.
        Account acct = new Account(Name = 'Test Account', uLab_Acct_Number__c = 199040);
        insert acct;

        // Patient__c.Name is an auto-number ("PID-xxxx"); requery to read the generated value.
        // Portal_Pt_ID__c feeds the Patient_Portal_ID__c formulas; resolveIdsFromOrder parses it as an Integer.
        Patient__c patient = new Patient__c(Portal_Pt_ID__c = '7001');
        insert patient;
        patient = [SELECT Id, Name FROM Patient__c WHERE Id = :patient.Id LIMIT 1];

        uLab_Case__c caseRec = new uLab_Case__c(
            Name = '616614',
            Account__c = acct.Id,
            Patient_ID__c = patient.Id
        );
        insert caseRec;

        uLab_Order__c order = new uLab_Order__c(uLab_Case__c = caseRec.Id);
        insert order;
        return order.Id;
    }

    @isTest
    static void testGetMessagesFromApi_success()
    {
        Id orderId = createTestOrder();
        Test.setMock(HttpCalloutMock.class, new CalloutRouterMock());

        Test.startTest();
        CRBCommunication.CaseMessagesResult result = CRBCommunication.getMessagesFromApi(orderId);
        Test.stopTest();

        System.assertEquals(null, result.errorMessage, 'Should not have an error: ' + result.errorMessage);
        System.assertEquals(2, result.messages.size(), 'Expected two current-thread rows');
        System.assertEquals(1, result.history.size(), 'Expected one previous-thread row');
        System.assertEquals('REVIEW_PLAN', result.caseDisposition);

        CRBCommunication.CaseMessageRow first = result.messages[0];
        System.assertEquals('UASSIST USER', first.role);
        System.assertEquals('Please review the case', first.subject);
        System.assertEquals('It has been designed.', first.text);
        System.assertEquals('Standard Plan', first.title);
        System.assertEquals(true, first.buttonEnable);
        System.assertEquals('TU', first.initials);

        CRBCommunication.CaseMessageRow second = result.messages[1];
        System.assertEquals('DOCTOR', second.role);
        System.assertEquals('Looks good, thanks.', second.text);
    }

    @isTest
    static void testGetMessagesFromApi_handlesError()
    {
        Test.setMock(HttpCalloutMock.class, new CalloutRouterMock());

        Test.startTest();
        CRBCommunication.CaseMessagesResult result = CRBCommunication.getMessagesFromApi(null);
        Test.stopTest();

        System.assertNotEquals(null, result.errorMessage, 'Expected an error message for a null recordId');
        System.assertEquals(0, result.messages.size());
        System.assertEquals(0, result.history.size());
    }

    private static Id createTestCase()
    {
        Account acct = new Account(Name = 'Test Account', uLab_Acct_Number__c = 199040);
        insert acct;

        Patient__c patient = new Patient__c();
        insert patient;

        uLab_Case__c caseRec = new uLab_Case__c(
            Name = '616614',
            Account__c = acct.Id,
            Patient_ID__c = patient.Id
        );
        insert caseRec;
        return caseRec.Id;
    }

    @isTest
    static void testGetWidgetConfig_fromCase()
    {
        Id caseId = createTestCase();
        // Read the stored values back so the test holds whether the fields are
        // plain or formula fields on uLab_Case__c.
        uLab_Case__c stored = [
            SELECT uLab_Acct_Number__c, uLab_Case_Number__c, Patient_Portal_ID__c
            FROM uLab_Case__c WHERE Id = :caseId LIMIT 1
        ];

        Test.startTest();
        CRBCommunication.WidgetConfig config = CRBCommunication.getWidgetConfig(caseId);
        Test.stopTest();

        System.assertEquals(String.valueOf(stored.uLab_Acct_Number__c), config.orgId);
        System.assertEquals(String.valueOf(stored.uLab_Case_Number__c), config.caseId);
        System.assertEquals(String.valueOf(stored.Patient_Portal_ID__c), config.patientId);
    }

    @isTest
    static void testGetMessagesFromApi_fromCase()
    {
        Id caseId = createTestCase();
        Test.setMock(HttpCalloutMock.class, new CalloutRouterMock());

        Test.startTest();
        CRBCommunication.CaseMessagesResult result = CRBCommunication.getMessagesFromApi(caseId);
        Test.stopTest();

        System.assertEquals(null, result.errorMessage, 'Should not have an error: ' + result.errorMessage);
        System.assertEquals(2, result.messages.size());
    }

    @isTest
    static void testResolveIds_unsupportedRecordType()
    {
        Account acct = new Account(Name = 'Not a case or order');
        insert acct;

        Test.startTest();
        try {
            CRBCommunication.getWidgetConfig(acct.Id);
            System.assert(false, 'Expected an exception for an unsupported record type');
        } catch (AuraHandledException e) {
            System.assert(true);
        }
        Test.stopTest();
    }

    @isTest
    static void testPostMessage()
    {
        Id orderId = createTestOrder();
        Test.setMock(HttpCalloutMock.class, new CalloutRouterMock());

        Test.startTest();
        CRBCommunication.postMessage(orderId, 'Standard Plan', 'A new reply');
        Test.stopTest();
        // no exception thrown => callout completed successfully
    }

    @isTest
    static void testPostModification_request()
    {
        Id orderId = createTestOrder();
        Test.setMock(HttpCalloutMock.class, new CalloutRouterMock());

        Test.startTest();
        CRBCommunication.postModification(orderId, 'Standard Plan', 'Please adjust the plan', true);
        Test.stopTest();
    }

    @isTest
    static void testPostModification_reply()
    {
        Id orderId = createTestOrder();
        Test.setMock(HttpCalloutMock.class, new CalloutRouterMock());

        Test.startTest();
        CRBCommunication.postModification(orderId, null, 'Just a reply', false);
        Test.stopTest();
    }

    @isTest
    static void testMarkRead()
    {
        Id orderId = createTestOrder();
        Test.setMock(HttpCalloutMock.class, new CalloutRouterMock());

        Test.startTest();
        CRBCommunication.markRead(orderId, 1001L);
        Test.stopTest();
    }

    @isTest
    static void testGetWidgetConfig()
    {
        Id orderId = createTestOrder();

        Test.startTest();
        CRBCommunication.WidgetConfig config = CRBCommunication.getWidgetConfig(orderId);
        Test.stopTest();

        System.assertEquals('199040', config.orgId);
        System.assertEquals('616614', config.caseId);
        System.assertNotEquals(null, config.patientId);
        System.assertNotEquals(null, config.apiBaseUrl);
        System.assertEquals('https://crb-widget.internal', config.apiBaseUrl, 'apiBaseUrl stays the proxy placeholder');
        System.assertEquals(CRBCommunication.DIRECT_UPLOAD_DOMAIN, config.uploadBaseUrl, 'Real gateway host for direct uploads');
        System.assert(config.uploadBaseUrl.startsWith('https://'), 'Direct uploads must be https');
        System.assertEquals(CRBCommunication.FILES_CDN_DOMAIN, config.filesBaseUrl, 'CloudFront host for direct file downloads');
        System.assert(config.filesBaseUrl.startsWith('https://'), 'Direct file downloads must be https');
    }

    // ---- proxyApiRequest ----------------------------------------------------

    private static final Blob PNG_BYTES = Blob.valueOf('PNGDATA');
    private static final Blob PDF_BYTES = Blob.valueOf('%PDF-1.4 synthetic');

    private class ProxyMock implements HttpCalloutMock
    {
        public List<HttpRequest> seen = new List<HttpRequest>();

        public HTTPResponse respond(HTTPRequest req)
        {
            seen.add(req);
            HttpResponse res = new HttpResponse();
            res.setStatusCode(200);
            String endpoint = req.getEndpoint();

            if (endpoint == System.Label.tokenapi) {
                res.setHeader('Content-Type', 'application/json');
                res.setBody(TOKEN_RESPONSE);
            } else if (endpoint.contains('/redirect/')) {
                res.setStatusCode(302);
                res.setHeader('Location', 'https://files.example.com/blob.png');
            } else if (endpoint.contains('/uassist-summary/')) {
                res.setHeader('Content-Type', 'application/pdf');
                res.setBodyAsBlob(PDF_BYTES);
            } else if (endpoint.contains('/blankct/')) {
                // download served without any Content-Type header
                res.setBodyAsBlob(PNG_BYTES);
            } else if (endpoint.startsWith('https://files.example.com') || endpoint.contains('/download/')) {
                res.setHeader('Content-Type', 'image/png');
                res.setBodyAsBlob(PNG_BYTES);
            } else if (endpoint.contains('/huge/')) {
                res.setHeader('Content-Type', 'image/png');
                res.setHeader('Content-Length', '9999999');
                res.setBodyAsBlob(Blob.valueOf('x'));
            } else {
                res.setHeader('Content-Type', 'application/json');
                res.setBody('{"results":{}}');
            }
            return res;
        }

        public HttpRequest lastTo(String fragment)
        {
            HttpRequest found;
            for (HttpRequest r : seen) {
                if (r.getEndpoint().contains(fragment)) {
                    found = r;
                }
            }
            return found;
        }
    }

    private static String requestJson(String method, String path)
    {
        return System.JSON.serialize(new Map<String, Object>{ 'method' => method, 'path' => path });
    }

    private static String uploadJson(String path)
    {
        return System.JSON.serialize(new Map<String, Object>{
            'method' => 'POST',
            'path' => path,
            'fields' => new Map<String, String>{ 'case_id' => '616614' },
            'file' => new Map<String, String>{ 'name' => 'scan.png', 'type' => 'image/png' }
        });
    }

    private static String casePath(CRBCommunication.WidgetConfig c, String version)
    {
        return '/shared/' + version + '/org/' + c.orgId + '/patients/' + c.patientId + '/txplans/' + c.caseId + '/messages';
    }

    private static String filesPath(CRBCommunication.WidgetConfig c)
    {
        return '/file-mgmt/v1/org/' + c.orgId + '/files/attachment/';
    }

    private static void assertRejected(Id orderId, String json, String fileBase64)
    {
        try {
            CRBCommunication.proxyApiRequest(orderId, json, fileBase64);
            System.assert(false, 'Expected an AuraHandledException for: ' + json);
        } catch (AuraHandledException e) {
            // expected
        }
    }

    // orderId__c may be Text or Number in the org: seed it with the matching type.
    private static void seedOrderNumber(Id orderId, String value)
    {
        Schema.DisplayType fieldType = Schema.SObjectType.uLab_Order__c.fields.getMap().get('orderId__c').getDescribe().getType();
        uLab_Order__c order = new uLab_Order__c(Id = orderId);
        order.put('orderId__c', fieldType == Schema.DisplayType.String ? (Object) value : (Object) Decimal.valueOf(value));
        update order;
    }

    @isTest
    static void testProxyApiRequest_uassistSummaryOfOwnOrderIsBase64Pdf()
    {
        Id orderId = createTestOrder();
        seedOrderNumber(orderId, '1345890');
        Test.setMock(HttpCalloutMock.class, new ProxyMock());
        CRBCommunication.WidgetConfig c = CRBCommunication.getWidgetConfig(orderId);
        String path = '/order-mgmt/v2/org/' + c.orgId + '/orders/1345890/uassist-summary/';

        Test.startTest();
        CRBCommunication.ProxyResponse absolute = CRBCommunication.proxyApiRequest(
            orderId, requestJson('GET', 'https://apis.qa.udesign.cloud' + path), null);
        CRBCommunication.ProxyResponse relative = CRBCommunication.proxyApiRequest(orderId, requestJson('GET', path), null);
        Test.stopTest();

        for (CRBCommunication.ProxyResponse r : new List<CRBCommunication.ProxyResponse>{ absolute, relative }) {
            System.assertEquals(200, r.statusCode);
            System.assertEquals('application/pdf', r.contentType);
            System.assertEquals(EncodingUtil.base64Encode(PDF_BYTES), r.bodyBase64);
        }
    }

    @isTest
    static void testProxyApiRequest_uassistSummaryOfOtherOrderIsRejected()
    {
        Id orderId = createTestOrder();
        seedOrderNumber(orderId, '1345890');
        ProxyMock mock = new ProxyMock();
        Test.setMock(HttpCalloutMock.class, mock);
        CRBCommunication.WidgetConfig c = CRBCommunication.getWidgetConfig(orderId);
        String base = '/order-mgmt/v2/org/' + c.orgId + '/orders/';

        Test.startTest();
        assertRejected(orderId, requestJson('GET', base + '999/uassist-summary/'), null);
        assertRejected(orderId, requestJson('GET', base + '1345890/other/'), null);
        assertRejected(orderId, requestJson('POST', base + '1345890/uassist-summary/'), null);
        Test.stopTest();

        System.assertEquals(null, mock.lastTo('/uassist-summary/'), 'No upstream call for rejected paths');
    }

    @isTest
    static void testProxyApiRequest_forwardsAllowedFamilies()
    {
        Id orderId = createTestOrder();
        ProxyMock mock = new ProxyMock();
        Test.setMock(HttpCalloutMock.class, mock);
        CRBCommunication.WidgetConfig c = CRBCommunication.getWidgetConfig(orderId);
        String orchestration = '/shared/v1/org/' + c.orgId + '/orchestration/patients/' + c.patientId + '/txplans/' + c.caseId + '/v2/messages/';

        Test.startTest();
        List<CRBCommunication.ProxyResponse> responses = new List<CRBCommunication.ProxyResponse>{
            CRBCommunication.proxyApiRequest(orderId, requestJson('GET', casePath(c, 'v1')), null),
            CRBCommunication.proxyApiRequest(orderId, requestJson('GET', casePath(c, 'v2') + '?limit=20'), null),
            CRBCommunication.proxyApiRequest(orderId, requestJson('POST', orchestration), null),
            CRBCommunication.proxyApiRequest(orderId, requestJson('DELETE', filesPath(c) + '55/'), null),
            CRBCommunication.proxyApiRequest(orderId, requestJson('PUT', '/order-mgmt/v2/org/' + c.orgId + '/orders/123'), null)
        };
        Test.stopTest();

        for (CRBCommunication.ProxyResponse r : responses) {
            System.assertEquals(200, r.statusCode);
            System.assertEquals('{"results":{}}', r.body);
            System.assertEquals(null, r.bodyBase64);
        }
        HttpRequest upstream = mock.lastTo('/orders/123');
        System.assertEquals('PUT', upstream.getMethod());
        System.assert(upstream.getHeader('Authorization').startsWith('Bearer mock-token-123'));
        String configuredUserId = System.Label.CRBApiUserId;
        System.assertEquals(String.isBlank(configuredUserId) ? null : configuredUserId, upstream.getHeader('user-id'), 'user-id must mirror the CRBApiUserId label');
        System.assertEquals('SFDC', upstream.getHeader('X-Client-App'));
        System.assertEquals(UserInfo.getUserId(), upstream.getHeader('X-User-Id'));
        System.assertEquals(UserInfo.getUserEmail(), upstream.getHeader('X-User-Email'));
        List<User> me = [SELECT UserRole.Name FROM User WHERE Id = :UserInfo.getUserId()];
        String expectedRole = me[0].UserRole == null ? null : me[0].UserRole.Name;
        System.assertEquals(expectedRole, upstream.getHeader('X-User-Role'), 'Role header must match the running user role (omitted when none)');
        for (CRBCommunication.ProxyResponse r : responses) {
            System.assertEquals('SFDC', r.clientHeaders.get('X-Client-App'), 'Headers must be mirrored in the Aura response');
            System.assertEquals(UserInfo.getUserId(), r.clientHeaders.get('X-User-Id'));
            System.assertEquals(UserInfo.getUserEmail(), r.clientHeaders.get('X-User-Email'));
            System.assertEquals(expectedRole, r.clientHeaders.get('X-User-Role'));
        }
    }

    @isTest
    static void testProxyApiRequest_rejectsDisallowedRequests()
    {
        Id orderId = createTestOrder();
        Test.setMock(HttpCalloutMock.class, new ProxyMock());
        CRBCommunication.WidgetConfig c = CRBCommunication.getWidgetConfig(orderId);
        String org = c.orgId;

        Test.startTest();
        assertRejected(orderId, requestJson('GET', '/shared/v1/org/000000/patients/0/txplans/0/messages'), null);
        assertRejected(orderId, requestJson('GET', casePath(c, 'v2').replace('/messages', '/../../other')), null);
        assertRejected(orderId, requestJson('GET', casePath(c, 'v2') + '%2e%2e/x'), null);
        assertRejected(orderId, requestJson('GET', '/file-mgmt/v1/org/' + org + '/files/attachment//x'), null);
        assertRejected(orderId, requestJson('GET', '/file-mgmt/v1/org/000000/files/attachment/1/'), null);
        assertRejected(orderId, requestJson('GET', '/order-mgmt/v2/org/' + org + '/orders/123'), null);
        assertRejected(orderId, requestJson('PUT', '/order-mgmt/v2/org/' + org + '/orders/abc'), null);
        assertRejected(orderId, requestJson('PUT', '/order-mgmt/v2/org/' + org + '/orders/1/../2'), null);
        assertRejected(orderId, requestJson('PATCH', casePath(c, 'v2')), null);
        assertRejected(orderId, requestJson('GET', 'shared/v2/relative'), null);
        assertRejected(orderId, requestJson('GET', casePath(c, 'v2') + ' x'), null);
        assertRejected(orderId, requestJson('GET', ''), null);
        assertRejected(orderId, 'not json', null);
        assertRejected(orderId, requestJson('GET', filesPath(c) + '1/'), 'QUJD'); // file on non-POST
        assertRejected(orderId, requestJson('POST', filesPath(c) + 'upload/'), 'QUJD'); // file metadata missing
        assertRejected(orderId, uploadJson(filesPath(c) + 'upload/'), 'abc'); // not valid base64 length
        Test.stopTest();
    }

    @isTest
    static void testProxyApiRequest_uploadsMultipartForEveryPaddingCase()
    {
        Id orderId = createTestOrder();
        ProxyMock mock = new ProxyMock();
        Test.setMock(HttpCalloutMock.class, mock);
        CRBCommunication.WidgetConfig c = CRBCommunication.getWidgetConfig(orderId);
        String path = filesPath(c) + 'upload/';

        Test.startTest();
        for (String content : new List<String>{ 'abc', 'abcd', 'abcde' }) { // 3n, 3n+1, 3n+2 bytes
            CRBCommunication.ProxyResponse r = CRBCommunication.proxyApiRequest(
                orderId, uploadJson(path), EncodingUtil.base64Encode(Blob.valueOf(content))
            );
            System.assertEquals(200, r.statusCode);

            HttpRequest upstream = mock.lastTo('/upload/');
            System.assert(upstream.getHeader('Content-Type').startsWith('multipart/form-data; boundary=----CRB'));
            String sent = upstream.getBodyAsBlob().toString();
            System.assert(sent.contains('name="case_id"\r\n\r\n616614\r\n'), sent);
            System.assert(sent.contains('filename="scan.png"'), sent);
            System.assert(sent.contains('Content-Type: image/png'), sent);
            System.assert(sent.contains('\r\n\r\n' + content + '\r\n--'), 'File bytes must be intact: ' + sent);
            System.assert(sent.endsWith('--\r\n'), sent);
        }
        Test.stopTest();
    }

    @isTest
    static void testProxyApiRequest_rejectsOversizedUpload()
    {
        Id orderId = createTestOrder();
        ProxyMock mock = new ProxyMock();
        Test.setMock(HttpCalloutMock.class, mock);
        CRBCommunication.WidgetConfig c = CRBCommunication.getWidgetConfig(orderId);
        // Built directly as base64 text (4 chars = 3 bytes): going through Blob would blow the
        // 6 MB test heap now that the cap is ~3 MB. Rejected before any decoding anyway.
        String big = 'AAAA'.repeat(CRBCommunication.MAX_UPLOAD_BYTES / 3 + 2);

        Test.startTest();
        CRBCommunication.ProxyResponse r = CRBCommunication.proxyApiRequest(orderId, uploadJson(filesPath(c) + 'upload/'), big);
        Test.stopTest();

        System.assertEquals(413, r.statusCode);
        System.assert(r.body.contains('file_too_large'));
        System.assertEquals(null, mock.lastTo('/upload/'), 'Nothing must be sent upstream');
    }

    @isTest
    static void testProxyApiRequest_returnsBinaryAsBase64()
    {
        Id orderId = createTestOrder();
        Test.setMock(HttpCalloutMock.class, new ProxyMock());
        CRBCommunication.WidgetConfig c = CRBCommunication.getWidgetConfig(orderId);

        Test.startTest();
        CRBCommunication.ProxyResponse r = CRBCommunication.proxyApiRequest(orderId, requestJson('GET', filesPath(c) + 'download/9/?t=abc'), null);
        Test.stopTest();

        System.assertEquals(200, r.statusCode);
        System.assertEquals('image/png', r.contentType);
        System.assertEquals(EncodingUtil.base64Encode(PNG_BYTES), r.bodyBase64);
        System.assertEquals(null, r.body);
    }

    @isTest
    static void testProxyApiRequest_followsRedirectWithoutCredentials()
    {
        Id orderId = createTestOrder();
        ProxyMock mock = new ProxyMock();
        Test.setMock(HttpCalloutMock.class, mock);
        CRBCommunication.WidgetConfig c = CRBCommunication.getWidgetConfig(orderId);

        Test.startTest();
        CRBCommunication.ProxyResponse r = CRBCommunication.proxyApiRequest(orderId, requestJson('GET', filesPath(c) + 'redirect/9/'), null);
        Test.stopTest();

        System.assertEquals(200, r.statusCode);
        System.assertEquals(EncodingUtil.base64Encode(PNG_BYTES), r.bodyBase64);
        HttpRequest first = mock.lastTo('/redirect/');
        HttpRequest second = mock.lastTo('files.example.com');
        System.assertNotEquals(null, first.getHeader('Authorization'));
        System.assertEquals(null, second.getHeader('Authorization'), 'Credentials must not leave the API host');
        System.assertEquals('SFDC', first.getHeader('X-Client-App'));
        System.assertEquals(null, second.getHeader('X-Client-App'), 'Client headers must not leave the API host');
        System.assertEquals(null, second.getHeader('X-User-Id'), 'User headers must not leave the API host');
        System.assertEquals(null, second.getHeader('X-User-Email'), 'User headers must not leave the API host');
    }

    @isTest
    static void testProxyApiRequest_rejectsHugeDownload()
    {
        Id orderId = createTestOrder();
        Test.setMock(HttpCalloutMock.class, new ProxyMock());
        CRBCommunication.WidgetConfig c = CRBCommunication.getWidgetConfig(orderId);

        Test.startTest();
        CRBCommunication.ProxyResponse r = CRBCommunication.proxyApiRequest(orderId, requestJson('GET', filesPath(c) + 'huge/1/'), null);
        Test.stopTest();

        System.assertEquals(413, r.statusCode);
        System.assertEquals(null, r.bodyBase64);
    }

    private static String attachmentsPath(CRBCommunication.WidgetConfig c)
    {
        return '/shared/v1/org/' + c.orgId + '/orchestration/patients/' + c.patientId + '/txplans/' + c.caseId + '/attachments/';
    }

    @isTest
    static void testProxyApiRequest_rewritesAbsoluteAliasUrlsOntoApiDomain()
    {
        Id orderId = createTestOrder();
        ProxyMock mock = new ProxyMock();
        Test.setMock(HttpCalloutMock.class, mock);
        CRBCommunication.WidgetConfig c = CRBCommunication.getWidgetConfig(orderId);
        String tail = attachmentsPath(c) + '77/download/?t=abc123';

        Test.startTest();
        CRBCommunication.ProxyResponse viaAlias = CRBCommunication.proxyApiRequest(orderId, requestJson('GET', 'https://apis.qa.udesign.cloud' + tail), null);
        CRBCommunication.ProxyResponse viaApiHost = CRBCommunication.proxyApiRequest(orderId, requestJson('GET', 'https://apis.qa.aligneroem.com' + tail), null);
        Test.stopTest();

        for (CRBCommunication.ProxyResponse r : new List<CRBCommunication.ProxyResponse>{ viaAlias, viaApiHost }) {
            System.assertEquals(200, r.statusCode);
            System.assertEquals(EncodingUtil.base64Encode(PNG_BYTES), r.bodyBase64);
            System.assertEquals(null, r.body);
        }
        for (HttpRequest req : mock.seen) {
            if (req.getEndpoint() != System.Label.tokenapi) {
                System.assert(!req.getEndpoint().contains('udesign.cloud'), 'Alias host must be rewritten onto API_DOMAIN');
            }
        }
        HttpRequest sent = mock.lastTo('/attachments/77/download/');
        System.assertEquals('https://apis.qa.aligneroem.com' + tail, sent.getEndpoint(), 'Ticket query string must be preserved');
        System.assertNotEquals(null, sent.getHeader('Authorization'));
    }

    @isTest
    static void testProxyApiRequest_rejectsUntrustedAbsoluteUrls()
    {
        Id orderId = createTestOrder();
        ProxyMock mock = new ProxyMock();
        Test.setMock(HttpCalloutMock.class, mock);
        CRBCommunication.WidgetConfig c = CRBCommunication.getWidgetConfig(orderId);
        String tail = attachmentsPath(c) + '77/download/?t=abc123';
        String otherOrg = '/shared/v1/org/999999/orchestration/patients/' + c.patientId + '/txplans/' + c.caseId + '/attachments/77/download/';

        Test.startTest();
        assertRejected(orderId, requestJson('GET', 'https://evil.example.com' + tail), null);
        assertRejected(orderId, requestJson('GET', 'https://apis.qa.udesign.cloud.evil.example.com' + tail), null);
        assertRejected(orderId, requestJson('GET', 'https://user@apis.qa.udesign.cloud' + tail), null);
        assertRejected(orderId, requestJson('GET', 'https://apis.qa.udesign.cloud:8443' + tail), null);
        assertRejected(orderId, requestJson('GET', 'http://apis.qa.udesign.cloud' + tail), null);
        assertRejected(orderId, requestJson('GET', 'https://apis.qa.udesign.cloud' + otherOrg), null);
        Test.stopTest();

        System.assertEquals(0, mock.seen.size(), 'No callout may leave for rejected paths');
    }

    @isTest
    static void testProxyApiRequest_allowsOrchestrationAttachmentRoutes()
    {
        Id orderId = createTestOrder();
        ProxyMock mock = new ProxyMock();
        Test.setMock(HttpCalloutMock.class, mock);
        CRBCommunication.WidgetConfig c = CRBCommunication.getWidgetConfig(orderId);
        String base = attachmentsPath(c);
        String fileBase64 = EncodingUtil.base64Encode(Blob.valueOf('abc'));

        Test.startTest();
        CRBCommunication.ProxyResponse upload = CRBCommunication.proxyApiRequest(orderId, uploadJson(base + 'upload/'), fileBase64);
        CRBCommunication.ProxyResponse remove = CRBCommunication.proxyApiRequest(orderId, requestJson('DELETE', base + '55/'), null);
        CRBCommunication.ProxyResponse download = CRBCommunication.proxyApiRequest(orderId, requestJson('GET', base + '55/download/?t=abc'), null);
        Test.stopTest();

        System.assertEquals(200, upload.statusCode);
        System.assertEquals(200, remove.statusCode);
        System.assertEquals(EncodingUtil.base64Encode(PNG_BYTES), download.bodyBase64);
        System.assertEquals('POST', mock.lastTo('/attachments/upload/').getMethod());
        // The download GET also targets /attachments/55/..., so match the DELETE by method, not by last endpoint hit.
        Boolean deleteSeen = false;
        for (HttpRequest r : mock.seen) {
            if (r.getMethod() == 'DELETE' && r.getEndpoint().endsWith('/attachments/55/')) {
                deleteSeen = true;
            }
        }
        System.assert(deleteSeen, 'Expected an upstream DELETE to /attachments/55/');
    }

    @isTest
    static void testProxyApiRequest_blankContentTypeDownloadIsBase64()
    {
        Id orderId = createTestOrder();
        Test.setMock(HttpCalloutMock.class, new ProxyMock());
        CRBCommunication.WidgetConfig c = CRBCommunication.getWidgetConfig(orderId);

        Test.startTest();
        CRBCommunication.ProxyResponse r = CRBCommunication.proxyApiRequest(orderId, requestJson('GET', attachmentsPath(c) + 'blankct/download/9/?t=abc'), null);
        Test.stopTest();

        System.assertEquals(200, r.statusCode);
        System.assertEquals(EncodingUtil.base64Encode(PNG_BYTES), r.bodyBase64);
        System.assertEquals(null, r.body);
    }

    // ---- direct attachment upload (UDC-6077) --------------------------------
    // Large files skip the proxy: the browser POSTs them to the gateway's open authn route.
    // Through the proxy only the small authenticated "create upload session" call is made.

    private static String sessionJson(String path)
    {
        String files = '{"files":[{"name":"scan.stl","mime_type":"model/stl","size_bytes":1276449,"sha256":"'
            + '0'.repeat(64) + '"}]}';
        return System.JSON.serialize(new Map<String, Object>{
            'method' => 'POST',
            'path' => path,
            'body' => files
        });
    }

    @isTest
    static void testProxyApiRequest_createsUploadSessionForOwnCase()
    {
        Id orderId = createTestOrder();
        ProxyMock mock = new ProxyMock();
        Test.setMock(HttpCalloutMock.class, mock);
        CRBCommunication.WidgetConfig c = CRBCommunication.getWidgetConfig(orderId);
        String path = attachmentsPath(c) + 'sessions/';

        Test.startTest();
        CRBCommunication.ProxyResponse r = CRBCommunication.proxyApiRequest(orderId, sessionJson(path), null);
        Test.stopTest();

        System.assertEquals(200, r.statusCode);
        HttpRequest sent = mock.lastTo('/attachments/sessions/');
        System.assertNotEquals(null, sent, 'The session call must reach the gateway');
        System.assertEquals('POST', sent.getMethod());
        System.assertEquals('https://apis.qa.aligneroem.com' + path, sent.getEndpoint());
        System.assertEquals('application/json', sent.getHeader('Content-Type'));
        System.assert(sent.getBody().contains('"sha256"'), 'The declared files must be forwarded');
        System.assertNotEquals(null, sent.getHeader('Authorization'), 'Session creation is the authenticated call');
        System.assertEquals('SFDC', sent.getHeader('X-Client-App'));
        System.assertEquals(UserInfo.getUserEmail(), sent.getHeader('X-User-Email'), 'Uploader identity for orchestration');
    }

    @isTest
    static void testProxyApiRequest_rejectsUploadSessionForAnotherCase()
    {
        Id orderId = createTestOrder();
        ProxyMock mock = new ProxyMock();
        Test.setMock(HttpCalloutMock.class, mock);
        CRBCommunication.WidgetConfig c = CRBCommunication.getWidgetConfig(orderId);
        String otherCase = '/shared/v1/org/' + c.orgId + '/orchestration/patients/' + c.patientId + '/txplans/999999/attachments/sessions/';
        String otherOrg = '/shared/v1/org/999999/orchestration/patients/' + c.patientId + '/txplans/' + c.caseId + '/attachments/sessions/';

        Test.startTest();
        assertRejected(orderId, sessionJson(otherCase), null);
        assertRejected(orderId, sessionJson(otherOrg), null);
        Test.stopTest();

        System.assertEquals(0, mock.seen.size(), 'No callout may leave for another record');
    }

    @isTest
    static void testProxyApiRequest_directUploadRouteStaysClosedThroughProxy()
    {
        Id orderId = createTestOrder();
        ProxyMock mock = new ProxyMock();
        Test.setMock(HttpCalloutMock.class, mock);
        CRBCommunication.WidgetConfig c = CRBCommunication.getWidgetConfig(orderId);
        // The open authn route is called by the browser only. If it ever went through the proxy
        // it would carry the bearer token to a route that is meant to be reached without one.
        String authn = '/file-mgmt/v1/authn/org/' + c.orgId + '/patients/' + c.patientId + '/txplans/' + c.caseId + '/attachments/?t=abc&index=0';

        Test.startTest();
        assertRejected(orderId, uploadJson(authn), EncodingUtil.base64Encode(Blob.valueOf('abc')));
        assertRejected(orderId, requestJson('POST', authn), null);
        assertRejected(orderId, requestJson('POST', 'https://apis.qa.udesign.cloud' + authn), null);
        Test.stopTest();

        System.assertEquals(0, mock.seen.size(), 'No callout may leave for the authn route');
    }
}
