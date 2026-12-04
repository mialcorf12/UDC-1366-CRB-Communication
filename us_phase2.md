# Sample url from Scanner-service
https://files.qa.udesign.cloud/scanner-files/199040/easyrx/9999396/lower.stl?Expires=1796056132&Signature=MMj9nAe3w3pu4FatNABNQ8Sk8SM3vtL6mRNJBvb2oT0ee~1ft5S73koGOaZBXi9QdeSpyv9vLJTiqAr3Q0n~3JAI3MWN-JwqGJY6-Gmjq2QDFO7fWXJF0xNtYwWWcNYJOI5xDoIwq77ISscVaCmdLZm8ymkRykLJgko0Ss76kJsPSda8Qm6bgZ~2OC2LLT79cYP4oWR-u7Ab-SQ~rXRxNL65hbo5GT5f6TO5jCpm7hqbfLTf6H3jlsi8g5LZCii0wbOXBAgHqFIDeO~coQPpDcpyEnamVVbIu7M~lb3h19hBaStpnJuvjFaVwmukCs3znSH-k~E3YiTXK5Zii04a-g__&Key-Pair-Id=K6EQWLNCC5XQJ


# UDC-6077
- TItle: INFRA | Implement Authn and Open URL Policy Changes in File Management
## Context
OPA (gateway) changes needed for the SFDC direct attachment upload:

orchestration-service: https://github.com/uLabSystems/orchestration-service/pull/188 (upload session API)

files-service: https://github.com/uLabSystems/files-service/pull/165 (direct upload API)

OPA PR: https://github.com/uLabSystems/opa-access-policies/pull/20 (feature-udc-6077-sfdc-attachment-opa-rules → develop)

## Changes
### 1. Open route for direct upload (apis/file.rego)
POST /file-mgmt/v1/authn/org/{org_id}/patients/{patient_id}/txplans/{case_id}/attachments/

Allowed without an Okta bearer token, following the user-mgmt authn convention.

files-service validates the short-lived, single-use upload session token sent in the query string (SFDC only).

Only POST and only this exact path are open; other file-mgmt authn paths stay denied.

### 2. Message attachment APIs (apis/orchestration.rego, apis/file.rego)
DELETE /shared/v1/org/{org}/orchestration/patients/{p}/txplans/{c}/attachments/{id}/ returned 403. Orchestration forwards the call through the gateway, with the caller's token, to DELETE /file-mgmt/v1/org/{org}/files/attachment/{id}/, so both paths have an attachment rule:

/shared/v1/org/{org}/orchestration/patients/{p}/txplans/{c}/attachments/{id}/ → api.orchestration.<operation>

/file-mgmt/v1/org/{org}/files/attachment/{id}/ → api.files.<operation>

The rules apply to every method and require that method's own permission (DELETE → api.<service>.delete). files-service only lets the uploader soft-delete their own unsent attachment.

### 3. Path pinning
New helper pathEndsAt(n) (package-functions/_pathEndsAt.rego): all three rules match only their exact path, with an optional trailing slash. Deeper sub-paths do not match the new rules.

## Tests
file_test.rego:

The upload POST is allowed without a token, with or without a trailing slash.

Denied: GET on the upload route, another authn path, and extra segments after attachments/.

The attachment DELETE is allowed with a token and denied without one.

orchestration_test.rego: the attachment DELETE is allowed with a token and denied without one.

_pathEndsAt_test.rego: helper cases.

## Before release
- Role permissions: the SFDC/widget role must hold api.orchestration.delete and api.files.delete in the user-service role data. Without them, the widget's DELETE still returns 403.
- Tests: run make test with a valid test_data.json token. CI does not run opa test.
- Access logs (DevOps): mask the upload token query parameter in gateway, ALB and OPA decision logs for the upload route.



## Comments
Mohamed Hajamohideen
December 2, 2026 at 1:16 AM
Update on https://github.com/uLabSystems/opa-access-policies/pull/20: review changes pushed (commit 284a4df).

What changed
The orchestration and file-mgmt attachment rules now apply to every method and require the method's own permission, instead of letting a DELETE through with the create permission:
- /shared/v1/org/{org}/orchestration/patients/{p}/txplans/{c}/attachments/{id}/ → api.orchestration.<operation>
- /file-mgmt/v1/org/{org}/files/attachment/{id}/ → api.files.<operation>
The open upload route (POST /file-mgmt/v1/authn/.../attachments/) and the path pinning are unchanged.

Action needed for the widget's DELETE
A DELETE now requires api.orchestration.delete and api.files.delete. The SFDC/widget role must be given both permissions in the user-service role data; otherwise the clean-up call will still return 403. files-service still only lets the uploader soft-delete their own unsent attachment.

Still open
- Tests have not been run (no OPA CLI locally, and CI doesn't run opa test). Please run make test with a valid test_data.json token before merging.






Mohamed Hajamohideen
December 1, 2026 at 1:14 PM
Update on https://github.com/uLabSystems/opa-access-policies/pull/20: after code review, the three new rules now match only their exact path (commit 1e09217).

What changed
- New helper pathEndsAt(n) (package-functions/_pathEndsAt.rego): the path must have exactly n segments, with or without a trailing slash.
- Open upload POST (no Okta token): only /file-mgmt/v1/authn/org/{org}/patients/{p}/txplans/{c}/attachments/.
- Orchestration attachment DELETE: only /shared/v1/org/{org}/orchestration/patients/{p}/txplans/{c}/attachments/{id}/.
- file-mgmt attachment DELETE: only /file-mgmt/v1/org/{org}/files/attachment/{id}/.
Deeper sub-paths no longer match. A future route added under attachments/ won't automatically be open without a token or allowed with only the create permission; it will need its own rule.

Tests added
- Upload POST is allowed without a trailing slash and denied with extra segments after attachments/.
- file-mgmt attachment DELETE is denied without a token.
- Unit tests for pathEndsAt: exact length and trailing slash are allowed; extra or missing segments are denied.

Still open
- Tests have not been run: there is no OPA CLI locally, and CI doesn't run opa test. Please run make test with a valid test_data.json token before merging.
- The upload session token is sent in the query string, so it will appear in OPA decision logs and Envoy access logs. The risk is limited (single use, 180 s). Moving it to a header would be a change in files-service #165 / orchestration-service #188, not in OPA.





Mohamed Hajamohideen
December 1, 2026 at 12:56 PM
OPA changes for SFDC direct attachment upload are up for review: https://github.com/uLabSystems/opa-access-policies/pull/20 (branch feature-udc-6077-sfdc-attachment-opa-rules → develop).

1. Open route for upload
POST /file-mgmt/v1/authn/org/{org_id}/patients/{patient_id}/txplans/{case_id}/attachments/ is allowed without an Okta bearer token, the same way the user-mgmt authn routes are. files-service checks the short-lived session token in the query string. The rule covers only POST and only this path; other file-mgmt authn paths stay denied.

2. DELETE on an attachment (was 403)
Orchestration forwards the DELETE through the gateway with the caller's token to DELETE /file-mgmt/v1/org/{org}/files/attachment/{id}/, so both calls needed a rule:
- DELETE /shared/v1/org/{org}/orchestration/patients/{p}/txplans/{c}/attachments/{id}/ → needs api.orchestration.create
- DELETE /file-mgmt/v1/org/{org}/files/attachment/{id}/ → needs api.files.create
The widget's role has create, not delete. This is safe because files-service only lets the uploader soft-delete their own attachment while it is still unsent. No role or permission changes are needed.

Before merge
The OPA tests were not run locally. Please run make test with a valid test_data.json token.
The files-service DELETE only works if the user on the widget's token matches the attachment's create_user_id (the uploader recorded from the upload session). Please confirm this holds for SFDC uploads. If it doesn't, OPA lets the call through but files-service returns 404.




Kalaiarasan Rajendran
November 30, 2026 at 9:36 AM
Kumar Albert  SFDC direct attachment upload: DevOps changes

1. Gateway / OPA — new open route
Route: POST /file-mgmt/v1/authn/org/{org_id}/patients/{patient_id}/txplans/{case_id}/attachments/
OPA: allow it without an Okta token. It follows our authn convention (parsed_path[2] == "1authn"); please confirm the existing open-authn rule covers file-mgmt, not only user-mgmt. files-service validates the ?t= itself.
Access logs: strip or mask the t query parameter from gateway and ALB logs for this route (recommended).

2. Add OPA for Delete route
OPA rule for DELETE /shared/v1/org/{org}/orchestration/patients/{p}/txplans/{c}/attachments/{id}/ (currently 403), so the widget can clean up uploads after a failed send.