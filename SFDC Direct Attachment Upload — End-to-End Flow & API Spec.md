# SFDC Direct Attachment Upload — End\-to\-End Flow & API Spec

Salesforce Apex caps a request at \~4 MB, so the message widget inside SFDC cannot send attachments through the Apex proxy. Files are uploaded **directly from the browser to files-service** on an open route, authorised by a **short-lived, single-use upload session** created on an authenticated call to orchestration. Message send, listing and download are unchanged.

## 1. Components

| Component | Role |
| --- | --- |
| **Message widget** (ucloud, in SFDC) | Validates files, hashes them, creates the session, uploads in parallel, sends the message |
| **Gateway / OPA** | Authenticates API 1 (Okta / M2M); lets the open `authn` upload route through without a token |
| **orchestration** (API 1) | Validates the request and case, records the caller's identity, issues the session |
| **Redis** (orchestration's DB 0) | Holds sessions: 180 s TTL, hash-keyed |
| **files-service** (API 2) | Validates each upload against the session, stores it in S3, creates the attachment row |
| **S3** (common data bucket `S3_AWS_BUCKET`) | Objects under `message_attachments/…` |
| **MySQL** `app_attachment` | One row per uploaded file, unlinked until the message is sent |
| **message-service** | Links attachments to the message on send; lists them with download tickets |

## 2. Flow

### Phase 0 — Validation in the widget, when files are picked

| Rule | Limit |
| --- | --- |
| Count | 1–20 files per message |
| Size | 1 byte – 50 MB per file |
| Type (extension) | png, jpg, jpeg, gif, bmp, tif, tiff, pdf, stl, zip, json |
| Name | 1–100 chars of `A–Z a–z 0–9 space . _ - ( )`, no leading dot, no `..` |

- A failing file **stays in the pending list** with a red overlay and a short reason ("Type not allowed", "Over 50 MB", "Empty file", "Rename file", "Over 20 files"); hovering shows the rule.
- The notice lists **only the broken rules**, for example "2 files can't be sent. Remove or fix them: • Allowed types: …". It clears when the files are fixed.
- The file type sent is **derived from the extension** (`.stl → model/stl`, `.jpg → image/jpeg`, …), whatever the browser reports.
- Send is blocked, before any network call, while any file fails a rule.

### Phase 1 — Hashing in the browser

- SHA-256 of each file with native WebCrypto, **one file at a time**: peak extra memory is about one file, roughly 0.2–0.6 s per 50 MB.

### Phase 2 — API 1: create the upload session (orchestration, authenticated)

1. The widget POSTs the declared files (name, type, size, sha256).
2. orchestration checks: the body is a JSON object; 1–20 files; name rule and allowed extension; type in the allow-list; size 1 byte – `MESSAGE_ATTACHMENT_MAX_FILE_SIZE_MB` (default 50 MB); `sha256` is 64 hex characters.
3. It checks the case exists for that patient under the path's org.
4. It records the caller's identity: token claims `scp`, `cid`, `ulab_userId`, plus the SFDC headers `X-Client-App`, `X-User-Id`, `X-User-Email`, `X-User-Role`. The bearer token itself is never stored.
5. It generates a token of **256 random bits** (`secrets.token_urlsafe(32)`). Redis stores **only **`sha256(token)`, so a Redis dump yields no usable token.
6. It writes the session plus one `pending` state per file, each expiring after **180 s**.
7. It returns `upload_path`: the path only, with the token in `?t=` (the same parameter name as the download ticket). The widget prefixes its own API base, so no host is taken from the request.

### Phase 3 — API 2: upload each file (files-service, open route, in parallel)

1. The widget checks `upload_path` starts with its own expected path, otherwise it sends nothing.
2. It sends one multipart POST per file (`attachment` field), with **no Authorization header**.
3. **Before the body is read** (ASGI `DirectUploadBodyLimit`): `Content-Length` must be present and between 1 and max size + 64 KB, otherwise `400 E124`.
4. **Session checks**: a token is present; a session exists for `sha256(token)` (not expired or invalid); the org, patient and case in the path equal the session's; the index is in range; `Content-Length` is within the declared size + 64 KB.
5. **Content checks**: name, size and type equal what was declared; then the **SHA-256 of the received bytes** equals the declared hash.
6. **Atomic claim**: `SET …:f:{i}:claim NX` with the session's remaining TTL. Only the first request for a file proceeds. Then the state must be `pending`, and is set to `uploading`.
7. **Uploader** = the identity stored in the session: `ulab_userId`, or for an SFDC M2M caller the mapped uLab staff user from `X-User-Id` / `X-User-Email`.
8. **Store**: S3 `put_object` to `S3_AWS_BUCKET` at `message_attachments/{case create_org_id}/{case_id}/{YYYY}/{MM}/{128-bit random hex}.{ext}`; then insert an `app_attachment` row with `obj_Id = NULL` (unlinked), `create_user_id` = uploader, `attachment_type = message_feed`, `status = active`, plus file name, type, bucket and key.
9. The state becomes `done:{attachment_id}`. Once every declared file is done, the session and all its keys are deleted, so the token is used up.
10. On a store failure, the state goes back to `pending` and the claim is released, so the same token can retry within its TTL.

### Phase 4 — Send the message (existing logic)

- The widget collects the attachment ids, in file order. If any upload failed, it shows an error and tries to delete the uploaded ones. This is best effort: the gateway currently returns 403 for DELETE (see follow-ups).
- The widget calls orchestration's v2 messages API, which forwards to message-service.
- message-service does the following in **one transaction**: inserts the message, updates the reply state, and runs `bindAttachments`: `UPDATE app_attachment SET obj_Id = <message> WHERE id IN (ids) AND obj_Id IS NULL AND create_user_id = <sender> AND attachment_type = 'message_feed'`. If fewer rows are updated than ids sent, it returns `attachment_not_found` and **rolls back everything**.
- The sender must be the same uLab user as the uploader. Okta users map by `ulab_userId`. For SFDC, files-service and message-service use **identical** mapping rules: Salesforce id first, then email; active staff users only; case-sensitive id match; newest match wins.

### Phase 5 — List & download (existing logic)

- message-service lists attachments by `obj_Id`, each with a download ticket: HS256 (`aid`, `sub` = viewer, 30 min), signed with `ATTACHMENT_TICKET_SECRET`.
- files-service verifies the ticket and streams the object using the **row's own** bucket and key.

### State per file

```text
Redis (TTL 180 s):  pending ──claim(SET NX)──▶ uploading ──▶ done:{id} ──(all done)──▶ session + keys deleted
                       ▲                            │ store failed
                       └──── reset + claim released ┘

app_attachment:     created (obj_Id NULL, active) ──send──▶ obj_Id = message (final)
                                │
                                └── soft delete by uploader (unsent only) ──▶ status inactive (S3 object kept)
```

## 3. API specifications

### API 1 — Create upload session (orchestration)

`POST /shared/v1/org/{org_id}/orchestration/patients/{patient_id}/txplans/{case_id}/attachments/sessions/`

| Auth | `Authorization: Bearer <Okta user token or SFDC M2M token>`. For SFDC also `X-Client-App`, `X-User-Id` and/or `X-User-Email`, `X-User-Role` |
| --- | --- |
| View | async function view (`@async_api_view`) |

**Request**

```json
{
  "files": [
    { "name": "scan (1).stl", "mime_type": "model/stl", "size_bytes": 1276449,
      "sha256": "88d4266fd4e6338d13b845fcf289579d209c897823b9217da3e161936f031589" }
  ]
}
```

| Field | Rule |
| --- | --- |
| `files` | array, 1–20 items |
| `name` | 1–100 chars `A–Z a–z 0–9 space . _ - ( )`, no leading dot, no `..`, extension in the allow-list |
| `mime_type` | `application/pdf`, `image/gif`, `image/jpg`, `image/jpeg`, `image/png`, `image/bmp`, `image/tiff`, `model/stl`, `application/json`, `application/zip`, `application/x-zip-compressed`, `application/zip-compressed` |
| `size_bytes` | integer, 1 – `MESSAGE_ATTACHMENT_MAX_FILE_SIZE_MB` × 1 MB |
| `sha256` | 64 hex chars (case-insensitive, stored lower-case) |

**Response 200**

```json
{
  "status": "Success",
  "response_code": 200,
  "message": "Upload session created",
  "result": {
    "upload_path": "/file-mgmt/v1/files/authn/org/{org_id}/patients/{patient_id}/txplans/{case_id}/attachments/?t=<token>",
    "expires_at": "2026-11-30T10:03:00+00:00",
    "files": [ { "index": 0, "name": "scan (1).stl" } ]
  }
}
```

**Errors**

| Status | Code | When |
| --- | --- | --- |
| 400 | `ORCS_E118` | body not a JSON object, or any file breaks a rule. The exact file and reason are logged. |
| 404 | `ORCS_E101` | case not found for that patient in that org |
| 401 / 403 | (gateway) | missing or invalid token, OPA denial |
| 500 | `E_5000` | system failure (e.g. Redis unavailable) |

### API 2 — Upload one file (files-service, open route)

`POST /file-mgmt/v1/files/authn/org/{org_id}/patients/{patient_id}/txplans/{case_id}/attachments/?t=<token>&index=<n>`

| Auth | **none**. The `t` query parameter (the upload token) is the only credential. |
| --- | --- |
| Body | `multipart/form-data`, field `attachment` = the file, its part type equal to the declared `mime_type` |
| `index` | zero-based position of the file in API 1's `files` |
| Size | `Content-Length` required, at most declared size + 64 KB |

**Response 200**

```json
{
  "status": "Success",
  "response_code": 200,
  "message": "Uploaded attachment successfully",
  "result": { "attachment_id": 5965594, "file_name": "scan (1).stl", "mime_type": "model/stl", "size_bytes": 1276449 }
}
```

**Errors**: all refusals return the same response:

```json
{ "status": "Failed", "response_code": 400,
  "errors": [ { "error_code": "E124", "error_message": "Error: The upload could not be accepted" } ] }
```

| Logged reason (server only) | Cause |
| --- | --- |
| `Content-Length expected 1..N, got …` (before the body is read) | missing, chunked, zero or oversized body |
| `an upload token is required` / `the upload token is invalid or has expired` | no or unknown or expired token |
| `path does not match the session: …` | org, patient or case differ from the session |
| `index expected 0..N, got …` | bad index |
| `(file i) name/size/type expected …, got …` | file differs from what was declared |
| `(file i) sha256 expected …, got …` | bytes differ from what was declared |
| `(file i) already claimed … / already uploaded or uploading` | duplicate, concurrent or replayed upload |
| `(file i) the uploader could not be identified` / `E117–E119` | SFDC user missing or not mapped |
| `(file i) E400: …` + `S3 upload failed for <bucket>/<key>: …` | S3 refused (credentials, bucket) |

### API 3 — Send message (existing)

`POST /shared/v1/org/{org_id}/orchestration/patients/{patient_id}/txplans/{case_id}/v2/messages/` (authenticated)

```json
{ "message": "Scans attached", "intent": "message", "send_to": "CRB Team",
  "subject": "optional", "reply_to_id": null, "attachment_ids": [5965594, 5965595] }
```

- **200**: the message was created and the attachments linked.
- **Errors** (passed through from message-service): `content_required`, `invalid_recipient`, `recipient_not_allowed`, `attachment_not_found` (send rolled back), `ORCS_E100` (missing `message`).

### API 4/5 — List & download (existing, unchanged)

- List: `GET /shared/v2/org/{org}/patients/{p}/txplans/{c}/messages`. Each attachment has `download_path` with a `?t=<ticket>`.
- Download: `GET <download_path>`. files-service verifies the ticket and streams from S3.

## 4. Redis layout (orchestration's DB 0)

| Key | Value | TTL |
| --- | --- | --- |
| `upload:sess:{sha256(token)}` | JSON `{org, patient, case, identity{claims, headers}, files[{name, size_bytes, mime_type, sha256}]}` | 180 s |
| `upload:sess:{hash}:f:{i}` | `pending` / `uploading` / `done:{attachment_id}` | 180 s |
| `upload:sess:{hash}:f:{i}:claim` | `1` (SET NX) | remaining session TTL |

- orchestration reuses Celery's Redis client (`REDIS_ENDPOINT`).
- files-service has its own client: `REDIS_HOST` / `REDIS_PORT` / `REDIS_PROTOCOL`, `CELERY_REDIS_USER` / `CELERY_REDIS_PASSWORD`, DB 0, with `ssl_cert_reqs=none` for ElastiCache, matching orchestration.

## 5. Security summary

- **Token:** 256 random bits; only its hash is stored; 180 s life; used up once all files are stored; each file can be stored once (atomic claim).
- **Content binding:** a leaked token can only upload the **exact bytes** the authenticated user declared (SHA-256), only once.
- **Path binding:** the org, patient and case in the URL must match the session, so a token can't be moved to another case.
- **Uploader** comes from the session, never the request. Only the uploader can link the file to a message.
- **Generic errors on the open route**, with reasons in the logs only.
- **Disk protection:** the body size is bounded before it is read (app) and at the gateway (DevOps).
- **Storage:** common data bucket, server-generated random keys, `message_attachments/` prefix. The open route can't read, list, overwrite or choose keys.

## 6. Configuration & deployment

| Item | Owner |
| --- | --- |
| `MESSAGE_ATTACHMENT_MAX_FILE_SIZE_MB` set equally in orchestration and files-service (default 50) | DevOps |
| files-service: network access to orchestration's Redis plus the `REDIS_*` and `CELERY_REDIS_*` settings | DevOps |
| OPA: the open `authn` rule covers `file-mgmt` | DevOps |
| Gateway CORS: allow the SFDC Lightning origins on the `authn` upload route | DevOps |
| Gateway body-size limit about 51 MB on the `authn` upload route | DevOps |
| Strip the `t` query parameter from gateway / load-balancer access logs (recommended). It covers both upload tokens and download tickets. | DevOps |
| **Deploy order:** orchestration + widget, then files-service (files-service requires `sha256` in sessions) | Release |

## 7. Decisions & known limitations

- Token in the query string (`?t=`, the same name as the download ticket): kept by design. It is short-lived and content-bound.
- 180 s session TTL: kept. Increase if QA shows slow large batches being refused.
- Not done (accepted): extension-to-type cross-check; a specific error for Redis outages; removing an orphaned S3 object when the DB insert fails; `index` Unicode edge cases (return 500).
- Known pre-existing issue: ulab\_foundation `ResponseHandler` drops headers other than `X-*`.

## 8. Follow-ups (backlog)

1. Rate limiting plus newest-wins sessions on API 1 (one open session per user and case).
2. Cleanup job for unlinked and soft-deleted attachments (S3 objects are kept on soft delete).
3. OPA rule for `DELETE …/attachments/{id}/`, so the widget's cleanup works.
4. message-service `bindAttachments`: add a `status = active` filter.
5. `Origin` allow-list on the upload route, once SFDC origins are confirmed.
