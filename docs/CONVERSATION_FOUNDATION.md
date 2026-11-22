# Conversation and Coding integration — review build 0.3.0 (11)

Implements the app-side November 13–14 frozen contract in the updated iPhone brief. Backend source reviewed: `amos-managed-platform` main `299432d9b451c9e56e242d6881c28cefcbc4b69a`. This supersedes the build 9 foundation, which deliberately left sending disconnected.

## November 21 integration with Coding reviews

Merged app `main` at `c9100ed` (PR #2) into the Conversation review branch. Resolved the competing room/navigation roots by keeping one `CompanionHomeView` with Conversation, Work, Coding, and Account tabs. Meeting remains explicit inside Conversation, and its active-microphone/Pause strip remains visible on other tabs.

Coding reviews reuse company authentication and refresh. The screen resets on each company/sign-out epoch, requests reject late results even after switching away and back, and no request starts while a company switch is in progress. GETs bypass caches and use the existing same-origin redirect guard. Authorization/not-found failures clear previously displayed review content. Review summaries, checks and patches remain inert, client-reported information; there is no execute, apply, approve or merge control.

Validation: the final combined source passed all 63 XCTest tests on iOS 26.5 with Xcode 26.6 (including both Conversation and Coding contract suites). The app and widget also built into signed archive `AMOSMeetingCompanion-0.3.0-11.xcarchive`, with deep/strict signature verification passing. The earlier November 15 test-runner stalls are historical, not the result of this run. Real-account Coding synchronization, cross-company UI clearing on a physical phone, and voice/interrupt/route acceptance remain live checks. The subsequent TestFlight upload is recorded below.

## TestFlight upload, November 21

At the user's request, the verified build 0.3.0 (11) archive was distribution-signed and uploaded to App Store Connect for Nuvola Networks LLC (65M4R87855). Apple accepted the package on November 21 at 05:29:44 CST; `xcodebuild -exportArchive` returned success and reported processing. After browser sign-in, App Store Connect showed build 0.3.0 (11) processed (Ready to Submit status) and assigned to the existing Team internal group with two testers; the build page confirms that testers in assigned groups have access. Internal TestFlight availability is verified. No external beta-review submission or App Store release was performed. The app source for the uploaded archive is commit `353c514`; the subsequent documentation update does not change the binary.

## Implemented

- Separate Conversation sessions (`mode: conversation`) and websocket transport. Typed messages, streamed text, activities, questions, and work cards use actual backend events. Meeting remains an explicit separate mode; opening Conversation never starts the microphone automatically.
- Company/user/origin-scoped, protected local conversation checkpoints with cursor replay. Live audio never advances the durable cursor or replays. User messages are never automatically resent because the server provides no send idempotency guarantee; uncertain delivery is shown as not confirmed.
- Live 24 kHz PCM with generation/index filtering and immediate local interruption. The server receives one interruption signal. Audio generation state resets on reconnect because generations are process-local. Conversation has its own bounded playback queue; Meeting retains its existing limit.
- Stored reply speech parts fetched with authentication and next-part prefetch. Conversation can use on-device speech if platform speech fails or returns silence. Meeting retains its platform-only voice behavior. Microphone transcription is on device; capture requires an explicit tap and pauses for system interruptions.
- Browser OAuth with PKCE, company identity hydration/switching, and a user-presence-protected Ed25519 approval key in device-only Keychain storage. Eligible owner/admin accounts can request an HTTP challenge, sign the exact bound message after system authentication, submit Yes/No, then notify the session. Email sign-in remains usable but does not grant native signed approval capability. No local mission dispatch is inferred from an approval card.
- Supported file attachments up to 10 MB and authenticated generated-file downloads to the iOS share sheet. Session/file paths are validated; redirects cannot move bearer credentials to another origin. PPTX output may be downloaded; PPTX input is not offered.
- Markdown display cards and bounded inline HTML using the frozen `sandboxed_frame` contract. The ephemeral WKWebView disables JavaScript, blocks network content/navigation, has no native bridge, and applies a restrictive CSP. Clearing a displayed card dismisses its viewer.
- Real company operator context, existing workflow web configuration, Work cards, and explicit Account company switching. Old requests, audio, cards, and shares are invalidated when scope changes. Account exposes a copyable Company ID for rollout diagnosis.

## Production rollout and live acceptance

The November 14 phone test returned the app's company-disabled alert. Reading the sanitized app log confirmed the active company ID as `c0df3e4f-69a0-4840-ae51-3e2e9221cefe`; the deployment at that time enabled only `426b4297-73f3-45df-936a-dee3c263fa1b`. The app maps session-create HTTP 404 to that alert, so a response body is still needed if the problem persists.

On November 15 the backend developer reported adding the phone's company. Successful deployment run `43744025972`, revision `66ce258567e4bb0e81076ea2a63cab1a836f6bba`, confirms both IDs in the rendered task definition:

```
AMOS__ASSISTANT__ENABLED=true
AMOS__ASSISTANT__TENANT_IDS=426b4297-73f3-45df-936a-dee3c263fa1b,c0df3e4f-69a0-4840-ae51-3e2e9221cefe
```

The configuration mismatch has been addressed in a successful deployment. On November 15 the user reported a waiting screen; device inventory then showed that build 9 was installed, rather than the Conversation-enabled build 10. Build 9 intentionally had no live Conversation messaging. A newly compiled Debug build 10 was successfully installed again. After reinstalling build 10, the user repeated the “Say hello in one sentence” test and confirmed “AMOS replies now.” This establishes a successful authenticated Conversation request/reply on the physical phone. It does not establish all voice, approval, file, or reconnect acceptance checks. No backend setting was changed by this app work.

Debug diagnostics now record connection stages (session request/creation, socket opening/resume, message-frame send, event decode failures), numeric transport codes, and restored-state flags without message text or credentials. Saved conversation content was not copied.

## Optional spoken-clip input, November 15

Reviewed `/api/v1/companion/sessions/{session_id}/spoken` in backend revision `66ce258…`. This is an optional alternative to on-device transcription, not a required change to `message.send`. The app continues to send on-device transcripts and does not upload raw speech clips.

A future audio-input implementation must send an authenticated POST with raw 24 kHz mono signed-16-bit little-endian PCM (no WAV header), up to 2,880,000 bytes / 60 seconds. Required headers are `x-sample-rate: 24000`, `x-channels: 1`, and `x-encoding: pcm_s16le`. The route requires an active owned Conversation session and the same company rollout gate. It returns 202 with `{heard: true, text}` when a turn starts, or 200 with `{heard: false, sentence}` when no speech is recognized; invalid audio returns 422 `bad_audio`. A successful clip already starts the turn, so sending its returned transcript again would duplicate the request. The backend source says the raw clip is not retained. This route has not been integrated or live-tested by the iPhone app.

## Verification

The 58-test suite covers request bodies/headers, sequence replay, no automatic user-message resend, live events without sequence numbers, late-response isolation, rejection handling, scoped checkpoint storage, structured events, approval challenge identity/decision/expiry binding, HTML contract limits, and existing Meeting/audio/auth behavior. Tests use fake transports or disposable storage where appropriate; these are contract checks, not production service acceptance.

Simulator tests and signed iPhone/archive compilation have passed during integration. The development build was installed on the connected iPhone, and the previous rollout mismatch has since been corrected in the backend deployment. After reinstalling build 10, the user confirmed a successful production Conversation reply. Secure browser consent/Face ID decisions, a real streamed reply and interruption, file transfers, rendered backend HTML, company-switch/relaunch isolation, and hardware audio/screen mirroring still require live acceptance after session creation works. The November 15 diagnostic additions compile for iPhone and signed Release; the updated archive passes deep/strict signature verification. Re-running the tests on two simulators failed during test-host startup (RPC timeout/deadlock), before tests executed; the 58 passing results above are from November 14, not those failed reruns. No TestFlight upload was performed.

## Remaining scope

Native Mission decision answering, remote APNs notifications, an independent TV/projector receiver, and unrestricted interactive web pages are not implemented. Work details remain read-only or link to hosted review/configuration. This build does not establish that every app feature works in production.

## Sources

- [Updated iPhone brief](https://claude.ai/artifact/WA6bsgYF9K6kerBHnvFRNL#0bb15df4-3449)
- [Platform overview](https://claude.ai/artifact/1oEyLhD4MmZaQybkLbZdzZ#4e54b658-32a7)
- Backend `src/routes/companion.rs`, `src/services/assistant.rs`, `src/services/assistant_live.rs`, `src/services/assistant_files.rs`, `src/routes/approvals.rs`, and `src/oauth/mod.rs` at the reviewed revision.
- [Expanded-allowlist deployment](https://github.com/amos-labs/amos-managed-platform/actions/runs/43744025972).
