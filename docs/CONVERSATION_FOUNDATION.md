# Conversation integration — review build 0.3.0 (10)

Implements the app-side November 13–14 frozen contract in the updated iPhone brief. Backend source reviewed: `amos-managed-platform` main `299432d9b451c9e56e242d6881c28cefcbc4b69a`. This supersedes the build 9 foundation, which deliberately left sending disconnected.

## Implemented

- Separate Conversation sessions (`mode: conversation`) and websocket transport. Typed messages, streamed text, activities, questions, and work cards use actual backend events. Meeting remains an explicit separate mode; opening Conversation never starts the microphone automatically.
- Company/user/origin-scoped, protected local conversation checkpoints with cursor replay. Live audio never advances the durable cursor or replays. User messages are never automatically resent because the server provides no send idempotency guarantee; uncertain delivery is shown as not confirmed.
- Live 24 kHz PCM with generation/index filtering and immediate local interruption. The server receives one interruption signal. Audio generation state resets on reconnect because generations are process-local. Conversation has its own bounded playback queue; Meeting retains its existing limit.
- Stored reply speech parts fetched with authentication and next-part prefetch. Conversation can use on-device speech if platform speech fails or returns silence. Meeting retains its platform-only voice behavior. Microphone transcription is on device; capture requires an explicit tap and pauses for system interruptions.
- Browser OAuth with PKCE, company identity hydration/switching, and a user-presence-protected Ed25519 approval key in device-only Keychain storage. Eligible owner/admin accounts can request an HTTP challenge, sign the exact bound message after system authentication, submit Yes/No, then notify the session. Email sign-in remains usable but does not grant native signed approval capability. No local mission dispatch is inferred from an approval card.
- Supported file attachments up to 10 MB and authenticated generated-file downloads to the iOS share sheet. Session/file paths are validated; redirects cannot move bearer credentials to another origin. PPTX output may be downloaded; PPTX input is not offered.
- Markdown display cards and bounded inline HTML using the frozen `sandboxed_frame` contract. The ephemeral WKWebView disables JavaScript, blocks network content/navigation, has no native bridge, and applies a restrictive CSP. Clearing a displayed card dismisses its viewer.
- Real company operator context, existing workflow web configuration, Work cards, and explicit Account company switching. Old requests, audio, cards, and shares are invalidated when scope changes. Account exposes a copyable Company ID for rollout diagnosis.

## Current live acceptance blocker

On November 14 the user tested build 10 against `https://app.amoslabs.com`. Sending produced the app alert “Conversation is not enabled for this company. Meeting mode is still available.” The app currently maps session-create HTTP 404 to that message, so the alert alone does not distinguish the tenant gate from a missing/stale route. The user confirms that the intended workspace is AMOS Labs. A similar displayed name is not proof of a different workspace, and the app must not silently switch companies.

The successful backend deployment run `43641183625` (revision `299432d…`) sets:

```
AMOS__ASSISTANT__ENABLED=true
AMOS__ASSISTANT__TENANT_IDS=426b4297-73f3-45df-936a-dee3c263fa1b
```

In the reviewed source, session-create returns `404 not_found` with “Conversation mode is not available for this company.” when the authenticated tenant UUID is absent from that allowlist. Confirm the failing response code/body as well as the UUID before treating the gate as the confirmed root cause. The phone's actual UUID is still awaiting confirmation through Account or the sanitized Debug log. If the IDs differ, the backend team must verify the intended workspace and enable its correct UUID. If they match, investigate runtime configuration/routing and the failing authenticated session request. Do not broaden the allowlist or bypass authorization in the client. No backend setting was changed.

## Verification

The 58-test suite covers request bodies/headers, sequence replay, no automatic user-message resend, live events without sequence numbers, late-response isolation, rejection handling, scoped checkpoint storage, structured events, approval challenge identity/decision/expiry binding, HTML contract limits, and existing Meeting/audio/auth behavior. Tests use fake transports or disposable storage where appropriate; these are contract checks, not production service acceptance.

Simulator tests and signed iPhone/archive compilation have passed during integration. The development build was installed on the connected iPhone, but the current production Conversation test is blocked as described above. Secure browser consent/Face ID decisions, a real streamed reply and interruption, file transfers, rendered backend HTML, company-switch/relaunch isolation, and hardware audio/screen mirroring still require live acceptance after session creation works. No TestFlight upload was performed.

## Remaining scope

Native Mission decision answering, remote APNs notifications, an independent TV/projector receiver, and unrestricted interactive web pages are not implemented. Work details remain read-only or link to hosted review/configuration. This build does not establish that every app feature works in production.

## Sources

- [Updated iPhone brief](https://claude.ai/artifact/WA6bsgYF9K6kerBHnvFRNL#0bb15df4-3449)
- [Platform overview](https://claude.ai/artifact/1oEyLhD4MmZaQybkLbZdzZ#4e54b658-32a7)
- Backend `src/routes/companion.rs`, `src/services/assistant.rs`, `src/services/assistant_live.rs`, `src/services/assistant_files.rs`, `src/routes/approvals.rs`, and `src/oauth/mod.rs` at the reviewed revision.
- [Deployment run](https://github.com/amos-labs/amos-managed-platform/actions/runs/43641183625).
