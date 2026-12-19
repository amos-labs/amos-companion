# AMOS Companion

This [private repository](https://github.com/amos-labs/amos-companion) contains the iPhone source. The [platform repository](https://github.com/amos-labs/amos-managed-platform) contains the backend. Keep signed builds and signing credentials out of Git.

Native iPhone app for iOS 26 and later. Version **0.4.0 (34)** uses [the AMOS platform](https://app.amoslabs.com).

## Build 34 · Voice conversations

A complete question can send sooner after a pause. An unfinished phrase still has time to continue. After a spoken reply, **Speak now** returns once the microphone delivers fresh audio and the echo guard clears. A reply can still appear as text when audio playback fails.

To hear Ryan, open **Conversation** and tap the speaker icon. Turn on **Spoken replies**, choose **Ryan** for the next reply and set **Speaking speed** to **Natural · 1×**. In a private conversation, the server voice picker is hidden. Check the label under **Speaking** to distinguish the AMOS voice from the iPhone fallback.

- [Build 34 source](https://github.com/amos-labs/amos-companion/commit/e1233629d4de7daafac3a770eedb25c7c1a3667b) passed [190 hosted tests](https://github.com/amos-labs/amos-companion/actions/runs/50512288031).
- See the [two-phone demo](DEMO_RUNBOOK.md) for a short test and the [voice handoff](docs/VOICE_SERVICE_HANDOFF.md) for timing, recognition and playback details.
- [Platform PR #1403](https://github.com/amos-labs/amos-managed-platform/pull/1403) contains the Companion speech settings and the separate Ryan gateway release. When activated, the gateway will change Ryan only for requests that opt in to the Companion speech profile.

## Build 32 · Conversation and microphone

Conversation and Meeting now ignore punctuation-only speech updates. A late comma or ellipsis can no longer replace the question you just asked. This builds on the new microphone and reading controls in build 31.

Select **Tap to speak** and wait for **Speak now**. The green mic and moving meter show live input. **Hearing you** shows a live transcript. Pause to send, or tap **Edit** to stop capture and move the words into an empty draft. Decision prompts stay on their existing confirmation path. After an answer, look for **Speak now** again. In Meeting, follow the prompt under the orb to see when a wake phrase is needed.

Use the keyboard-down button or tap the transcript to hide the keyboard without losing a draft. The latest line stays in view as a reply grows. Scroll up to read at your own pace and tap **Latest** to catch up.

For device acceptance, try a question with a mid-sentence pause, a follow-up immediately after playback, and a quiet room during the reply. Verify the live meter, the ready cue, one send per question, and no speaker echo. Repeat with a headset. With the keyboard up, hide it and confirm the draft survives. Send a message asking for a long list and scroll back while AMOS answers.

## Earlier releases

Build 26 includes the speech startup, finalization and search fixes from [PR #8](https://github.com/amos-labs/amos-companion/pull/8), plus support for the backend's Home, Work and Coding journals. Enable **Account → Continue desktop conversations**, then select a mode in Conversation. Home remains personal history linked to the selected company; the Coding tab still reviews workstation jobs. Each journal keeps its own draft, model, search and Clear Context boundary.

**Account → Recall across Home, Work and Coding** optionally lets AMOS recall the other journals for this same account/company, using the deployed `shared_context` contract. It starts off, never includes Private, and changes pause listening and replace the live session before the next input. Disabling shared conversations clears this extra opt-in. Existing company/user/origin pins remain. See [backend integration notes](docs/BACKEND_INTEGRATION_2026-12.md) for the exact contract and acceptance checks. Build 26 has not been uploaded to TestFlight.

### Released voice picker

Build 24 packages the merged [original voice picker (PR #6)](https://github.com/amos-labs/amos-companion/pull/6): **Amos**, **Ames**, **Ryan**, **Bella · American**, and **George · British** in Account → Voice. Amos is the default for a new installation; an existing selection survives the upgrade. Both Meeting and Conversation send the exact backend voice ID, including live requests, queued Meeting turns and stored reply speech. The speed slider preserves explicit preferences; Use voice default resets only speed (Amos 1.15×, others 1×), with pitch-preserving playback. See [the voice handoff](docs/VOICE_SERVICE_HANDOFF.md) for service readiness and listening checks. All 129 simulator tests pass, including all five voice IDs across HTTP/session creation, stored speech, live Conversation requests and queued Meeting turns. Build 24 was uploaded and Apple confirmed TestFlight availability on December 8.

Build 23 completes the iPhone implementation for the [operator continuity handoff](https://github.com/amos-labs/amos-agent-cli/blob/5aa5cd43d58b97bf389368928df1a85049ea1db6/docs/iphone-continuity-handoff.md): company/personal shared history, Included/Frontier model switching, search and amendments, Clear Context versus Forget, on-device private conversations, worker reports, browser or deliberately confirmed voice recovery decisions, and generic Done/Blocked Live Activities. Enable **Account → Continue desktop conversations** for the current account/company. It is off by default and requires the matching backend routes and OAuth consent.

All 126 local simulator tests pass, including scoped HTTP contracts, transactional SQLite/FTS deletion, reconnect ordering, revocation, stale account responses, worker-key signatures and duplicate voice callbacks. Synthetic Conversation, worker card and inactive privacy screens were rendered and inspected. See [implementation, setup and remaining device/release gates](docs/OPERATOR_CONTINUITY.md). Backend PR #1349 is merged and deployed; build 23 was signed and uploaded to the existing internal TestFlight Team. Live continuity acceptance and physical cellular/voice/push checks remain pending. The historical PR validation notes are retained in the continuity document.

### Prior voice releases

Build22 gives stored reply speech a dedicated 90-second request budget, covering the platform's bounded 75-second voice queue/synthesis budget plus network margin. Other protected downloads remain at60 seconds. Session/response UUIDs and part ranges are validated before sending the bearer token; the existing origin and redirect guards remain. Written completion waits for expected live audio instead of starting duplicate synthesis. Preparing voice remains visible and cancellable; lost completion has one bounded recovery. Speaking identifies the captured George/Bella server voice or explicitly says iPhone voice · fallback. Voice, speech, echo, pace, approval and company-switching behavior otherwise stay intact. All100 local simulator tests passed with the repository's signed simulator entitlements. Full hosted validation and TestFlight distribution are separate release steps.

The matching platform fix is [PR1344](https://github.com/amos-labs/amos-managed-platform/pull/1344): two independent synthesis slots, bounded/cancellable admission, scoped waits and complete British phrase boundaries at unchanged native1.18. The user preferred the before/after candidate sample; production upgrade and physical-phone acceptance remain separate checks. Build22 is the released TestFlight build. The guarded server voice rollout was completed separately in platform PR1352; perceived sound remains a device listening check.

Build20 disables the recognizer’s lower-accuracy fast-results mode while retaining live captions, then finalizes provisional on-device recognition before automatic Conversation/Meeting request submission while keeping capture running. It waits for final-result delivery and reads the latest text afterward; a failed finalization retains the Conversation draft for explicit Send. Already-final speech and immediate stop/wake behavior remain. Pausing or changing scope cancels the old submission. All92 local simulator tests pass, including a provisional “lungest”→final “longest” correction and a legitimate “lung” that stays unchanged. This fixes premature submission, not every possible recognition or pronunciation error; physical acceptance remains required.

Build19 tolerates one single-character recognition difference inside an otherwise matching speaker-echo phrase of at least five words. This can prevent a leaked “long” being heard as “lung” from falsely interrupting AMOS. Short speech, explicit wake/stop, different questions and speech after the echo window remain available. All88 local simulator tests passed. The exact reported phone cutoff and written-text-versus-pronunciation error are not yet reproduced; physical acceptance remains required.

Build18 retains original native playback timing for the professional/brisk server voice in backend PR1337. Natural1× is the default; older automatic Brisk/invalid values migrate once, explicit Fast is retained, and a new Brisk choice is respected afterward. At1× the PCM time-pitch unit and downloaded-audio speed effect are bypassed. All86 local app tests pass. Build18 is available to the existing TestFlight Team. Native v1 passed live health/audio checks, but the user rejected its pace; native-fast-v2 is now deployed and passed live pace/completeness checks; perceived sound still requires listening.

Build 17 preserves a newer follow-up’s Thinking state when the interrupted older reply finishes. A genuine rejection still clears busy state and shows its notice. It retains build 16’s hearing acknowledgment, complete-turn timing, rendering and voice-source labels.

Build 16 adds immediate Hearing you feedback, one foreground haptic per accepted voice turn, a pinned live transcript, and a Send action for the recognized speech. Turn submission waits through speech and short hesitations instead of committing on a 400 ms detector gap. Assistant replies render inline Markdown/bullets and hide known private interruption markers; stored event data stays unchanged. The speaking status identifies AMOS voice versus iPhone fallback. All 82 local tests pass. Native voice naturalness is still unresolved; see docs/VOICE_SERVICE_HANDOFF.md.

Build 15 narrows acoustic-tail filtering: a fresh question immediately after output is accepted, including a 100 ms capture/playback boundary tolerance, while matching speaker echo remains rejected. It retains build 14’s 1.15× Brisk default and all prior voice fixes.

Build 14 rejects delayed speaker echo using capture timestamps shared with the recognizer. It filters output fragments before turn assembly in both modes and uses accepted transcripts for barge-in. Brisk is eased to 1.15× for a more natural pace; actual perceived voice quality and acoustic echo rejection still need a phone check. All 76 simulator tests pass, including delayed echo, allowed follow-ups and interruptions, and offline PCM duration/pitch. See the build 14 acceptance checklist.

Build 13 adds a shared speaking pace preference under Account → Voice, defaulting to Brisk (1.25×). Standard and Fast (1.5×) are available. All 70 simulator tests pass, including offline rendering of the actual PCM player graph at all three rates to verify shorter output with preserved pitch. Phone streaming cadence and acoustics remain acceptance checks.

Build 12 fixes a silent Conversation path after microphone pause: each live audio frame prepares output again before it can be marked delivered. Replacing an older Conversation generation no longer echoes an interruption that can cancel the new server reply; Meeting's existing notifications remain unchanged. An empty stored speech response now triggers the existing system-voice fallback. All 68 simulator tests pass. Acoustic behavior still needs a physical-phone check. Meeting answer-quality changes are a separate backend revision and are not included in this iPhone binary.

Build 11 combines the Conversation integration with the Coding review feature merged in PR #2. A single tab bar contains Conversation, Work, Coding, and Account. Coding requests use the shared refresh flow and origin guard; account/company changes invalidate in-flight requests and recreate the review screen so previous lists and details cannot remain visible. The signed archive builds and passes deep/strict signature verification. All 63 tests passed on an iOS 26.5 simulator with Xcode 26.6; real-account Coding sync and combined phone acceptance remain separate checks.

Conversation now implements the November 14 contract: typed messages, streamed replies, voice, scoped replay, files, display cards, and browser-consented signed approvals. Work and Account retain real company context and explicit switching. The backend company allowlist was corrected on November 15. After reinstalling build 10 over an older build 9, the user confirmed a live Conversation reply. Broader demo acceptance is still pending. See [integration scope, verification, and the rollout blocker](docs/CONVERSATION_FOUNDATION.md).

## Run

Open `AMOSMeetingCompanion.xcodeproj` and select the **AMOSMeetingCompanion** scheme. Run on an iPhone with iOS 26. Use a real AMOS company email/password. Multi-company accounts receive the platform's company list and sign in again with the selected tenant. There are no example companies, fabricated replies, provider keys, or built-in account credentials.

The simulator can exercise sign-in and UI, but cannot establish that SpeechAnalyzer, microphone pickup, echo cancellation, or acoustic interruption works on an iPhone. It may report on-device transcription unavailable. A physical iPhone is required for the spoken demo.

Choose Open Meeting mode, then tap Start to authorize microphone and speech recognition and install the English on-device model if needed. Once the company session is ready, AMOS shows Listening. The first addressed recognition result shows Hearing you and gives a light foreground haptic; Thinking confirms submission. Say a leading “AMOS” or “Hey AMOS,” or tap the word and then ask a question. Replies are real platform PCM, not synthesized locally from response text. The follow-up window defaults to eight seconds. The screen stays awake while capturing. Pause releases the microphone. System interruptions pause and require an explicit Resume.

In Meeting, a silent platform reply reports a voice-service problem. Conversation can fall back to on-device speech of the actual response text. Sign out is available on Start. During a Debug session, triple-tap the word for connection counters and End meeting. No debug transcript, token, audio, or approval sentence is logged.

## Existing Meeting behavior

- Production HTTPS sign-in and explicit tenant selection using the private backend's actual response schema.
- Rotating refresh tokens serialized through an actor; this-device-only, after-first-unlock Keychain storage; identity pinning across refresh.
- Authenticated session creation and same-host WSS with bearer headers. Credentials never appear in URLs.
- Actual server envelopes, including the omission of outbound identity fields from inbound frames and the snapshot's `approval` key.
- Ordered outbound events, UUID duplicate rejection, sequence acknowledgements, protected text-only retry outbox, heartbeat, reconnect, and authoritative snapshot reconciliation. An explicitly paused microphone cannot be restarted by a reconnect.
- iOS 26 SpeechAnalyzer, SpeechTranscriber, SpeechDetector, English asset installation, audio conversion, optional company term hints, stable following spans, addressed partial spans, and debounced turn commits.
- Leading wake phrase / tap addressing. No wake from a mid-sentence AMOS mention. No continuous audio uploads.
- Shared playAndRecord/default audio session, preferred echo-cancelled input where available, immediate local playback stop from detected speech on the echo-cancelled path, tap interruption, and stop phrases.
- Real 24 kHz mono signed-16-bit little-endian PCM, 100 ms chunks; generation filtering; indexed queueing; played-chunk acknowledgements; 400 ms gap stop; 25-second cap. Interrupted audio is not replayed on reconnect.
- Platform approval cards with exact ID/scope, server-confirmed dismissal, retry after three seconds, and no client-side mission dispatch.
- Background audio, route rebuild, call/Siri interruption handling, idle timer, and battery/thermal warnings.
- Local Live Activity and Dynamic Island, Pause and version-bound approval intents, plus a Start shortcut for the Action Button. Live Activity requires the device's system permission.

## Build and signing

The shared scheme builds the app, its Live Activity extension, and unit tests. Simulator builds use ad-hoc signing with simulator-only entitlements so Keychain works; do not disable code signing when testing sign-in. Xcode’s default DerivedData directory is suitable. If Documents file-provider metadata causes a resource-fork signing error, use a DerivedData path under /private/tmp rather than the Documents workspace. No package installation is needed. Backend URL is `AMOS_PLATFORM_URL` in the app target's build settings, expanded through `Configuration/Info.plist`; only HTTPS is accepted. The bundle identifier is `com.amoslabs.meetingcompanion`, and the extension is `.activity`.

The current signed Release archive is `AMOSMeetingCompanion-0.3.0-12.xcarchive`, beside this project. Both targets use the explicitly approved Nuvola Networks LLC team (65M4R87855). Build 5 was also provisioned and installed on the connected iPhone. Older archives remain historical artifacts.

Build 0.3.0 (11) was uploaded to App Store Connect under Nuvola Networks LLC on November 21, 2026. Apple accepted it, completed processing, and App Store Connect confirms access for the existing Team internal group (two testers). `Configuration/ExportOptions.plist` remains an export-only configuration; the upload used separate temporary options.

## Validation

The build 23 app and widget compile for the simulator; 126 tests pass. The continuity additions and current device-signing limitations are recorded in [the continuity notes](docs/OPERATOR_CONTINUITY.md). The earlier 63-test baseline covers deployed server payload decoding, HTTP request/auth header construction, error mapping, HTTPS/WSS origin pinning, snapshots, approval versions, paused reconnect, wake phrases, event ordering/deduplication, protected-outbox serialization, PCM ordering, old-generation rejection, and malformed/capped chunks, and an actual device-only Keychain write/read/delete in the signed simulator test host.

Physical-device verification (October 28, 2026): the signed-in iPhone created a production companion session, received initial WebSocket 404s, connected after bounded retries, received server frames, and reached `Listening` with the microphone active in build 5. Real audible Qwen replies, background/lock behavior, Live Activity intents, acoustic interruption, and latency remain demo acceptance checks. See `DEMO_RUNBOOK.md`.

## Historical Meeting dependencies and remaining scope

For the current Conversation contract and production test blocker, use [the integration notes](docs/CONVERSATION_FOUNDATION.md). The following describes the older Meeting path.

Reviewed private `amos-labs/amos-managed-platform` commit `dafbf87` (October 28, 2026), particularly `src/routes/companion.rs`, `src/services/companion.rs`, `src/routes/auth.rs`, and the example session client. Private backend source and credentials are not included in this project bundle.

The platform must have its Qwen and Qwen3-TTS cells configured and healthy. Current backend code can otherwise return a placeholder text answer and silent PCM. It also records approval decisions in the companion session but does **not** launch the approved mission. The iPhone deliberately does not invent mission execution or say that the work started.

The following were outside the original Meeting demo: the bounded fallback-audio upload; optional Foundation Models classifier; remote APNs Done/Blocked updates and notification-consent flow (worker outcome registration and private widgets are now implemented in build 23); restoration of a microphone session after process death; and later room-screen/camera/dock/motion phases. The app never uploads continuous meeting audio. It pauses if on-device recognition fails rather than silently substituting server transcription. Abandoned text outboxes are deleted at launch; the microphone never resumes automatically after relaunch.

Local Live Activities work without APNs credentials. Build 23 registers the worker outcome push-to-start token when continuity is enabled; real APNs delivery still requires matching backend team/bundle credentials and a Push Notifications-enabled signing profile. Token revocation needs a backend endpoint; see the continuity release gates. Backend APNs secrets were not read or changed.

## AMOS assets

The mark and icon are from the public `amos-labs/amos-agent` source at `e37981c4be1bcd0aee2e1f33148c03079650321f`. Its Apache 2.0 license is included as `AMOS-Source-LICENSE`. Swift implementation was created for this app. Company authority, facts, shared memory, and mission execution remain on the managed platform.

## Start connection fixes (builds 4 and 5)

The app icon is RGB PNG without an alpha channel; the compiled 1024px rendition was checked as opaque.

The backend stores companion sessions in process-local memory. A socket reaching another worker can receive a 404. Build 4 retries the same authenticated session with bounded backoff (at most twelve consecutive missing-session responses), preserving event IDs and sequences. Persistent authorization failure refreshes only once. Protected-buffer and permanent server failures have distinct messages. The connected phone reproduced three initial 404s before opening its socket. No backend or infrastructure deployment was changed; durable session storage or affinity remains a platform concern.

Build 5 fixes the next transition: `session.ready` clears the disconnected flag, so an initially retried connection shows Listening and accepts addressed turns. A local Pause remains paused. Two regression tests cover both cases; all 24 tests passed. Device diagnostics confirmed `AMOS ready: state=Listening microphone=true`. Debug-only startup logging records bounded stage/status information without credentials, transcript text, or audio. The current signed archive is `AMOSMeetingCompanion-0.2.0-5.xcarchive`.

## Action Button (build 6)

After installing build 6, open AMOS once. On a supported iPhone, open Settings → Action Button → Shortcut → Choose a Shortcut, then choose AMOS Companion → Start AMOS Meeting. Press and hold the Action Button to open AMOS and start. iOS may require unlocking the phone; normal microphone and speech permissions still apply. Apple setup guide: https://support.apple.com/en-gb/guide/shortcuts/apdfea15680b/ios

The shortcut retains one explicit Start request while the app launches and restores sign-in. Repeated requests during startup coalesce. If signed out, AMOS shows sign-in and asks the user to run Start again after signing in; signing in alone does not start the microphone. A paused meeting resumes; an already-open meeting is not duplicated or ended. The Start intent belongs only to the app target, preventing a no-op widget implementation from being selected.

All 27 tests passed, including three shortcut startup-routing tests. Compiled intent metadata confirms the shortcut is discoverable, opens the app, and requires authentication. The signed build 6 archive was created successfully. Physical Action Button assignment/activation still needs verification on a supported iPhone; the connected iPhone 14 does not have that button. The user reported working backend speech on October 29. Voice quality and synthesis speed are being handled by the backend developer.

## Interaction and volume improvements (build 7)

The status orb contains a live waveform driven by local microphone levels while listening and decoded reply-audio levels during playback. Thinking rotates the surrounding rings. Reduce Motion freezes motion, and background views pause animation. Metering is ephemeral; audio and transcript content are not logged for animation.

An addressed partial transcription immediately shows Hearing you with “I heard you. Go ahead.” and one light haptic per addressed turn. This acknowledgement means the on-device recognizer detected the wake phrase/tap, not that the backend completed a request. Thinking shows “Working on your request.” after turn.commit. Leading “Hey, AMOS” punctuation is accepted; mid-sentence mentions remain ignored. A wake phrase alone opens the question window instead of submitting a stand-alone wake-only request.

After playback, the screen returns to Listening and stays quiet. The platform's existing follow-up window remains available without prompting “Your turn.” Speech recognized inside that window receives the same acknowledgement. End-of-question debounce is 700 ms (previously 950 ms); detector-reported quiet uses 400 ms. Actual recognition, network, model, and TTS latency still require hardware measurement.

Quiet PCM receives at most 2x gain (about +6 dB). A per-chunk peak check keeps output within 0.92 of full scale and gain recovers gradually after louder chunks. Silence remains silence. System media volume, route, speaker limitations, and backend source level still determine room loudness. No system-volume override, pitch/rate change, backend deployment, or replacement voice was introduced.

All 32 tests passed. Shared status-view rendering was visually inspected in an isolated simulator preview. The signed build 7 archive is ready for distribution. New volume, wake responsiveness, echo/barge-in, and acoustic performance have not yet been verified on a physical phone with the newly working backend voice. Voice pacing/quality remains the backend developer's work.

## Screen options and presentation (build 8)

The top-left Options menu includes Show on a screen and, when a card is present, Hide current card. Show on a screen explains AirPlay Screen Mirroring and HDMI connection and opens a full-screen presentation. This version mirrors the iPhone through iOS; it does not implement its own TV-discovery picker, separate external-display scene, or paired browser receiver. Presentation controls remain visible on the mirrored screen.

The app consumes the current backend display.present payload (display_id, block, title, text) for markdown/text and decision blocks, and display.clear for the matching card or a null clear. One card is visible at a time. Body text is rendered as noninteractive plain text; URLs and HTML are not executed. Unsupported blocks, malformed IDs, and oversized payloads are ignored. Approval decisions remain in the meeting's existing approval UI; presentation has no new approval or mission-dispatch authority.

Cards are hidden on disconnect, meeting end, new session, and sign-out; a late clear for an older card does not remove the latest one. Local Hide removes only the local presentation and does not claim a backend acknowledgement. Charts, images, and file rendering are not available in this version and require additional agreed backend payloads/renderers. The screen-options UI makes this limitation explicit.

All 36 tests passed, including card replacement, typed content, matching/stale/null clear, local hide, and malformed/unsupported content. The signed build 8 archive is ready for Organizer distribution. Physical TV/projector mirroring and live show/clear commands still require hardware acceptance; no screen connection is claimed from simulator testing.

## Coding reviews

After signing in and choosing the same company used by the desktop harness,
open the **Coding** tab. It lists synced coding jobs and shows each job's
provider, status, summary, check results and any opted-in patch as plain text.
Pull to refresh or use Refresh. No meeting or microphone is needed, and this
screen does not execute, merge or publish code.

The client uses authenticated `GET /api/v1/coding-jobs` and
`GET /api/v1/coding-jobs/{id}`. Requests reuse the existing company authentication
and refresh flow; job identifiers must be 12 lowercase hexadecimal characters.
Empty, loading, unavailable and authorization-error states are explicit. These
routes must be deployed on the platform before live review works.

Five Coding request-contract tests cover listing, detail decoding, invalid identifiers,
denied access and mismatched response identifiers. The
[initial simulator verification](https://github.com/amos-labs/amos-companion/actions/runs/44815935509)
built the app and widget and passed all 41 XCTest tests with zero failures using
Xcode 26.6. Simulator tests verify build compatibility and the mocked API contract;
they do not establish live account synchronization, physical-phone interaction,
or microphone and audio behavior. Those require separate device acceptance.
Simulator CI does not distribute a TestFlight build.

Pull requests that change app, test or build files run `.github/workflows/ios-simulator.yml`
on GitHub's `macos-26` runner with Xcode 26.6. The workflow chooses an installed
iOS 26 iPhone simulator and runs the shared `AMOSMeetingCompanion` scheme with
ad-hoc simulator signing, retaining the existing test Keychain entitlements. It
has read-only repository permissions, no release-signing secrets, and no archive,
upload or deployment step. The test app's platform URL is an invalid CI-only host.
Runner/Xcode availability follows the
[official runner image inventory](https://github.com/actions/runner-images/blob/main/images/macos/macos-26-arm64-Readme.md);
the command uses Apple's documented
[xcodebuild test destination interface](https://developer.apple.com/library/archive/technotes/tn2339/_index.html).

Build 13 adds a shared Speaking speed preference under Account → Voice. Brisk (1.25×) is the default; Standard and Fast (1.5×) are available for both modes. Pitch-independent PCM rendering is regression-tested. Physical-device pacing and stream continuity still need acceptance.
