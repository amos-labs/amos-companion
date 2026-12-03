# Operator continuity and worker recovery — build 23

This is the iPhone implementation for Companion PR #5, version **0.4.0 (23)**. It is opt-in for each platform/account/company. TestFlight 0.3.0 (22) remains the released app; this PR does not upload or merge a release.

## Contract references

- [iPhone handoff, pinned CLI revision](https://github.com/amos-labs/amos-agent-cli/blob/5aa5cd43d58b97bf389368928df1a85049ea1db6/docs/iphone-continuity-handoff.md).
- [Platform PR #1349](https://github.com/amos-labs/amos-managed-platform/pull/1349), reviewed head `bb1d5338aab34218e5abbabbf0e3e3b9574917c8`: continuity routes, linked Companion sessions, worker decisions/challenges/receipts, and ActivityKit token contract.
- The backend PR is **open and unmerged** at implementation verification. Its integration/RLS shards pass, but Lint & Unit Tests and the final gate fail. Simulator contract tests do not establish deployed availability.

## Enable and use

1. Deploy the reviewed continuity backend and its migrations to the staging platform; connect the CLI and daemon as described in the handoff. Enable hosted Conversation for the test company.
2. Use **Sign in with AMOS** in Companion. OAuth metadata is fetched from the same HTTPS origin, and the consent request includes its supported role scopes, including `continuity:sync`. Requesting only the new scope would remove the existing full-role hosted-chat permission. An old grant may need renewed consent.
3. In **Account**, turn on **Continue desktop conversations** for the current account/company. Coding exposes the same switch. Default is off. A missing endpoint shows an unavailable message rather than simulated data.
4. Conversation shows the pinned company or **Personal — linked to [company]** above the composer, with Company/Personal/Private and Included/Frontier selectors. Each shared stream has its own protected draft. Switching model creates a new linked session on the same history and clear cursor.
5. Use the Conversation menu for **Search shared history** and **Clear Context**. Long-press a synced message for **Forget Message**. Clear keeps history/search and worker cards; Forget removes that message locally immediately and syncs a tombstone. Failed deletion sync explicitly says it is removed on this iPhone and waiting to sync.
6. Tap the worker activity banner or open Coding for the recovery card. Browser review opens the configured AMOS origin. Returning refreshes history, the entire decision inbox and worker reports. Worker status is labeled as workstation-reported; an approval or queued instruction does not claim that checks passed or a requested edit is finished.

## History and network behavior

`ContinuityStore` uses protected, backup-excluded SQLite with FTS5 and a durable forget-only outbox. Every key/query is partitioned by `(origin, tenant, user, conversation)`. A persistent installation UUID is held in protected app storage. Event pages and cursor advancement commit in one transaction; event IDs deduplicate, sequences may have gaps, and `Int64` cursors are encoded without a floating-point conversion.

On reconnect, foreground entry and before input, all event pages drain before cached messages/search appear or outbox writes flush. Forget/forgotten events remove plaintext from transcript rows and FTS before rendering, and tombstones prevent a late original from resurrecting it. A locally queued forget is retried with its original event ID and exact JSON bytes. User amendments stay in chronological history with an earlier-message jump; search follows their replacement chain. Assistant revisions on the same turn collapse to the current non-forgotten revision. Forgotten amendments stop overriding the earlier search result.

Live phone turns are sent through linked Companion sessions and journaled by the server. The phone never posts a second copy into `/continuity/events`. It fetches canonical history after a reply and periodically while active. A provisional streaming reply is separate from synced rows. Offline shared turns stay drafts: there is no automatic retry of an uncertain voice or chat submission. The existing session cursor is retained on reconnect; history is checked before another send. Switching companies or streams cancels in-flight work, dismisses scope-bound sheets/imports and rejects late responses from the old scope.

All continuity and linked session/create/socket/speech/file calls carry the pinned tenant and user headers with the scoped bearer. A 401/403 locks cached messages, decisions and outbox retries immediately and asks for reauthentication. Origin and redirect guards remain. The phone never holds `X-AMOS-Worker-Key` and never calls worker receipt/report/guidance write endpoints; a requested draft revision is an ordinary conversation turn for the hosted orchestrator.

## Deliberate voice decisions

**Enable hands-free worker decisions** in Account after browser sign-in. Setup uses the existing user-presence protected primary Ed25519 key to certify a separate worker-only key for **seven days**. The worker key/certificate are platform/membership/installation scoped and stored with `WhenUnlockedThisDeviceOnly`; the general approval key retains Face ID/passcode protection. Disable deletes the worker key and certificate.

Review by voice reads the company, job, disposable isolated PostgreSQL action and exact checks. The app arms a fresh recognizer only after the complete readback and an acoustic-tail delay, then accepts a deliberate approve/decline for at most 30 seconds. An interruption, ambiguity, different card, expiry, app inactivity, company change or duplicate callback cannot issue a second choice. The readback uses the labeled iPhone voice independently of the selected server chat voice.

The submitted choice is bound to the reviewed specification's Python-compatible SHA-256 fingerprint. The app validates all eight challenge lines, account/installation/action/binding/choice and the bounded Unix expiry before signing the exact UTF-8 bytes. Both signature and public key use unpadded base64url. The delegated certificate accompanies the signed choice. Failed/uncertain submissions are never automatically resent; the current card is fetched before reporting a result. Browser review remains available if setup, voice or key access is unavailable.

Receipts distinguish **Approved — waiting for workstation**, **Workstation received approval**, **Isolated test database ran — verifying checks**, and terminal passed/failed/blocked/declined/expired states. Verification means the worker's bound check receipt passed, not independent code review or delivery.

## Private conversations

Private uses Apple's on-device `SystemLanguageModel.default` in ephemeral memory. No hosted session, bearer lookup, continuity API, file upload, worker context or transcript persistence is used for a private turn. Switching accounts clears the private draft. Unsupported devices or an unavailable Apple Intelligence model show an explicit unavailable state with no cloud fallback. The older iPhone 14 cannot exercise this local model path; test on an Apple Intelligence-capable phone with the model installed.

## ActivityKit and signing

The shared `CompanionOutcomeAttributes` type matches the server's push-to-start payload exactly: empty attributes and a content-state `word` of **Blocked** or **Done**. Both the outcome widget and the existing meeting widget display only bounded generic status words. Commands, patch digests, repo/company names, approval sentences and conversation text are absent from Lock Screen activity data. Opening an outcome routes into the unlocked app and refreshes authoritative data.

When continuity is ready, the app observes ActivityKit's push-to-start token stream and registers the token with `POST /api/v1/companion/activity-token` under the pinned account. Activity authorization is checked; registration failure retries on foreground refresh without logging tokens. Disabling continuity/signing out stops observation and ends current worker outcome activities.

**Backend gap:** the existing server stores one token per `(tenant,user)` and has no unsubscribe/revocation endpoint; empty tokens are rejected. The client cannot delete that server registration. The backend must add authenticated unregister/rotation behavior before claiming complete push opt-out or account-switch revocation. Until then, previously registered accounts may still start generic Done/Blocked activities. No private details are included, but stopping the observer alone is not server unsubscribe. Multi-device token delivery also needs backend acceptance against that single-token storage contract.

The app enables Push Notifications in its device entitlements and project capability. Bundle ID remains `com.amoslabs.meetingcompanion`, team `65M4R87855` (Nuvola Networks LLC). Xcode uses the provisioning profile/export method to select the APNs environment. Local signing failed because Xcode has no account and its cached profile lacks Push Notifications. Sign in to the approved team and refresh an enabled profile before a signed device archive/export; verify the distribution entitlement and backend APNs environment together. This implementation does not read or change `.p8` credentials.

## Verification and remaining release gates

**Completed locally:** 126 XCTest tests, zero failures, Xcode 26.6 / iOS 26.5 iPhone 17 Pro simulator. The app and widget build. Tests cover atomic page/cursor rollback and sequence gaps; forget-before-display/search/outbox ordering; raw local plaintext removal; exact retry bytes; amendments/revisions; full scope isolation and stale account responses; pinned live/file/speech headers and large Int64 cursors; immediate auth lockout; private-only engine routing/no hosted fallback; Python Unicode binding compatibility; real device-only simulator Keychain protection; exact challenge/certificate signature verification; readback/ambiguity/card-change/cancellation/duplicate-utterance guards; and worker receipt/privacy labels. Synthetic SwiftUI Conversation, expanded recovery card and inactive privacy cover were rendered and visually checked. Rendering a card submits no choice.

The unsigned physical-device Release archive compiled successfully for arm64, including the widget. Hosted CI is recorded on PR #5. A signed local archive is blocked by Apple account/provisioning setup. No build 23 installation/upload, live continuity approval or cellular performance result is claimed.

Before broader rollout, keep the toggle opt-in and record these checks with app build, platform SHA, conversation/action/job IDs and synthetic content:

| Gate | Acceptance | Status |
| --- | --- | --- |
| Backend | Reviewed PR #1349/migrations and correct OAuth scopes/hosted entitlement deployed to staging | Pending backend owner |
| Device signing | Approved team account, Push profile, signed app + widget, matching APNs environment | Pending Apple setup |
| Desk → cellular phone → desk | Recall the corrected Tuesday draft without a recap, add risks once, approve isolated checks, return to one exchange and actual updated artifact | Pending physical iPhone |
| Network loss | Replay from cursor, drain forget pages before history/search, no duplicate work or auto-resend | Pending live/device run |
| Worker receipts | Approve while workstation offline, remain waiting; daemon resumes to received/applied/verified or failed; exercise decline/expired/changed binding | Pending live/device run |
| Scope and revocation | Company/personal drafts stay isolated; second company cannot see card; 401/403 hides cache and stops retries | Mocked regression pass; real account run pending |
| Hands-free | Primary key setup prompt, audible exact readback, deliberate choice, no approval during interruption/ambiguity, seven-day expiry/disable | Mocked/Keychain pass; physical voice run pending |
| Private | Apple Intelligence-capable phone works offline; unavailable phone never uploads | Mocked regression pass; physical model run pending |
| Push | Physical locked iPhone gets only generic Blocked/Done; unlock fetches card; disabled activities respected | Pending APNs/device run and backend unregister contract |
| Existing voice | George/Bella chat and Meeting remain audible with echo suppression, immediate Hearing you and complete turns | Existing regression pass; physical acoustic check pending |

The primary cellular run belongs to Lincoln. Workstation/daemon/platform/Desktop/Omarchy/site changes belong to the backend team. This PR finishes the iPhone code; it does not silently mark those external acceptance gates complete.
