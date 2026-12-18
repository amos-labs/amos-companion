# Build 34 · faster follow-ups and speech checks

The ordinary final-question timer is 550 ms. A final result delivered after the microphone already measured a quiet interval uses a 320 ms timer. The app gives unfinished phrases more time. Active speech, a new run of words, or input resuming during the history check can postpone sending. These timers exclude the time it takes the system to transcribe and the platform to authorize the turn.

The microphone continues running during playback. The next fresh input buffer after a reply can restore **Speak now**. Silence on a working input counts. Old buffers from speaker playback do not. A sustained pause can ask the on-device recognizer to publish its buffered results without ending the session. This does not send raw audio or authorize a command. The app still waits for shared deletions and both account checks. It preserves an unsent draft when verification fails.

## Device acceptance

1. In Conversation, choose **Ryan** and **Natural · 1×**. Confirm the speaking label identifies the server voice. A local iPhone fallback tests a different voice. Saved speed overrides remain in effect until changed.
2. Ask “Which device should I use?” Stay silent through playback. At **Speak now**, immediately ask “What about tomorrow?” Expect exactly one outgoing message per question and no echo of the assistant. Repeat at a lower volume and in a room with fan noise.
3. Ask “Could you help me with the…” Pause for about a second, then finish “proposal for Friday?” Verify that one request contains the end of the question. Repeat with “Can you check my calendar for Friday?” Stop recording partway through a draft and confirm it stays unsent.
4. Try a response containing “device”, “devices” and “your device’s microphone”. Listen for unusual laughs, filler, abrupt changes in volume and dropped final syllables. Repeat with a headset. Check the same sequence in Meeting after addressing AMOS.
5. Repeat with two accounts simultaneously. Test a failed sync and a revoked workspace. Verify the app keeps input blocked as appropriate. Confirm approval readback and explicit decisions are unchanged.

The server's Companion speech profile requires separate platform and speech-cell releases. An app archive alone cannot change the server's Ryan settings. Simulators and synthetic recordings cannot confirm the acoustics of a particular iPhone.

# Build 33 voice recovery

In Conversation, tap the speaker beside the company name to turn spoken replies on or off, change the next voice, or select a speed. Natural (1×) bypasses time stretching. Existing saved speeds are respected. Account → Voice still offers finer adjustments.

A typed message can connect without starting the audio engine. If live playback cannot start, the app requests the saved speech for that reply once. If the service cannot supply the audio, the iPhone can read the answer. After partial playback, replay requires a tap. **Play again** requests audio only. It never repeats the original message or action.

The platform changes for pronunciation and opening laughter are separate from this build. They affect the speech text supplied to the synthesizer. They do not change the underlying voice model or guarantee that the model never adds a sound.

## Physical iPhone checks

1. On a fresh install, type “Hello” before granting mic access. Verify the answer stays visible and spoken replies work without a recording prompt. Repeat after pausing the mic.
2. Tap the mic and allow access. Wait for **Speak now**, then ask “When is Friday?” Verify **Hearing you**, a single request and a complete answer. Stay quiet during playback and confirm there is no echo turn.
3. Ask “What about next Friday?” on the next **Speak now**. Compare the written opening with the first sound. Try “Read this aloud exactly. AMOS uses the iOS API on GitHub and TestFlight.” Compare Natural and Brisk with the same voice.
4. Test with a second account on another phone at the same time. Check speaker, wired or Bluetooth headset, and built-in microphone separately. After changing routes, restart recording explicitly. Verify denying permission offers **Open Settings** and a temporary input failure offers **Retry microphone**.
5. For a failure, record the build, iOS version, route, selected voice, playback source label, and a short nonsensitive example. Omit private messages, recordings and credentials.

# Build 26 integration

Build 26 retains the five voices below and includes the speech startup/finalization fixes merged in [PR #8](https://github.com/amos-labs/amos-companion/pull/8). Switching from playback-only audio to microphone capture stops the old engine before reconfiguring the audio session. Confirmed transcript spans advance finalization; a bounded timeout sends the latest recognized words, while genuine input failures preserve the draft for an explicit Send. Echo filtering, follow-up feedback, output source labels and pitch-preserving speed controls remain in place.

The new optional Home/Work/Coding context integration changes the hosted assistant context, not the voice renderer or the selected voice. See [the backend integration notes](BACKEND_INTEGRATION_2026-12.md). No server configuration or private voice-cell rollout is part of this app work. Build 24 is available on TestFlight; build 26 is a separate review candidate.

# Original voices — build 24

The backend added **Amos** and **Ames**, original synthetic reference voices, and exposed **Ryan** as an explicit choice. [Platform PR #1364](https://github.com/amos-labs/amos-managed-platform/pull/1364) implements their renderers and rejects a private speech cell that returns the wrong original-voice identity. [Companion PR #6](https://github.com/amos-labs/amos-companion/pull/6) already merged the five-choice picker; build 24 packages it with request-contract regression coverage. George and Bella keep their existing IDs and renderers.

Choose a voice in **Account → Voice**. It applies to new requests in both Meeting and Conversation. Existing George/Bella preferences are retained on upgrade; new installs use Amos. The speed slider ranges from 0.75× to 1.5×. **Use voice default** removes the saved speed override: Amos uses 1.15×, and Ames, Ryan, Bella and George use 1×. Playback preserves pitch. The output status distinguishes the requested AMOS voice from an iPhone voice fallback; the fallback is not the original voice.

## Backend readiness

The latest verified production platform deployment includes PR #1364 (successful ECS deployment in [run 48074369450](https://github.com/amos-labs/amos-managed-platform/actions/runs/48074369450)). The private speech cell has a separate activation procedure in [its original-voices README](https://github.com/amos-labs/amos-managed-platform/blob/6834ac55af217a5b80f7f497bd4eb6d84d7e73a9/deploy/kokoro/original-voices/README.md). Platform deployment alone does not prove the private cell's selected voice, naturalness, pronunciation or latency. No private-cell rollout or server configuration change is part of this app update.

Before distributing build 24, confirm both originals through the existing authenticated production session: select Amos, ask a short question and a longer multi-sentence question, then repeat with Ames. Check the Speaking source says AMOS voice and names the selection. Confirm intelligibility, completion, pace, echo rejection, immediate follow-up acknowledgment and interruption; then smoke-test the three retained voices. Simulator tests cover request routing and playback behavior, not perceived voice quality. Do not treat an iPhone fallback as a successful original-voice check.

All 129 tests passed locally on the iOS 26.5 simulator with Xcode 27.2. This covers the full existing echo, recognition, audio-delivery and continuity suite, plus five-voice HTTP/live/outbox contracts and upgrade preference retention. Build 24 was signed and uploaded after PR #7 merged; Apple confirmed TestFlight availability on December 8. Signing and upload evidence remain in release artifacts rather than committed binaries. Physical listening acceptance remains separate.

# Historical voice release notes

The following sections preserve the evidence and rollout state at the time each earlier build was prepared.

# Build21: confirmed Apex voices (prepared, not live)

Account now offers George · British and Bella · American, matching the two
ApexCoach2 presets confirmed by the user. New requests in Meeting and Conversation
carry the selected voice; queued requests and every fallback piece of one reply
retain their original accent. Natural1× preserves native pitch/timing, and local
Apple fallback uses the matching language when hosted speech is unavailable.

Backend dependency: [platform PR1341](https://github.com/amos-labs/amos-managed-platform/pull/1341)
stages the pinned offline Kokoro runtime, native1.18 delivery and curated UK/US
medical-word pronunciation. Deploy that voice cell, then the optional platform
protocol before distributing build21. The protected workflow requires human
review of its exact head. No new voice service has been activated yet.

Validation:94 simulator tests pass, including persisted preference, Conversation
resume/message choice, queued Meeting accent capture, and existing audio/echo/ASR
regressions. Physical-device sound and deployed-cell acceptance remain pending.
The current live voice remains Qwen natural-fast-v2. Platform cutoff PR1339 has
already merged/deployed successfully; the historical notes below describe its
prior review state.

# Voice release and remaining device acceptance

## Current native service

[Voice-only release46157224551](https://github.com/amos-labs/amos-managed-platform/actions/runs/46157224551) deployed `natural-fast-v2`, source SHA256 `4f6a9411e8f54dedf578a6dd367c9c0facd0b2ec8ac56d34763510e7bdca2ac6`, using the existing1.7B model pinned to revision `0c0e3051f131929182e2c023b9537f8b1c68adfe`. Configured speaker Ryan is verified. It requests fast fluent professional American English, connected phrasing, crisp pronunciation and minimal pauses. Native pitch/sample timing remain; use Natural1× in Account for listening. The server accepts up to4000 characters with explicit oversize rejection and word/phrase generation near180 characters, instead of silently taking400. `AMOS` is provided to speech as the proper name `Amos`.

The identical short phrase took5.28→4.48seconds (15.2% shorter), with first-audio0.210→0.211seconds on the cell. The509-character paragraph took24.64seconds and reached its final five words. Its baseline took19.92seconds because the old server clipped its input; that is not a pace comparison. ASR recognized the full candidate paragraph except singular “document” versus expected plural “documents”; phonetic correctness is not established by ASR. All four synthetic WAVs passed format/size/SHA checks. Previous1.7B source and original0.6B model/source backups remain; restart/health/audio/pace/completeness failure would have restored the predecessor.

Fresh CI passed38 native tests,2172 library tests (10 skipped),all8 integration shards,format/Clippy/Quality. Terminal human-only REVIEW concerns the unchanged reviewed workflow, voice downtime and listening acceptance; no REWORK. The existing voice-only authorization and continuing user correction request were recorded truthfully; no platform PR was merged or platform deployed. No model download, IAM/bucket/role change, new hardware/provider/dependency or raw credential forwarding occurred.

[Controlled word audit46157839757](https://github.com/amos-labs/amos-managed-platform/actions/runs/46157839757) confirmed profile1b7/v2 and recognized “Please review the long proposal and confirm who has responsibility for the final recommendation.” exactly, in5.12seconds of synthetic audio. It used existing TTS and same-cell ASR, entirely in memory. This is separate from iPhone recognition and does not prove the user's difficult word is correctly pronounced. The user said the written text showed “lung” and described the difficult word as “the longest word”; exact45-letter-word confirmation has been requested.

## iPhone input and cutoff handling

Build19 is available to the existing TestFlight Team. Its88 local/hosted tests cover a one-character recognition drift in an otherwise matching5+word speaker-echo phrase, without changing user text, explicit stop/wake, different questions, fresh follow-up or later quotation. It addresses a possible false-interruption cause; the actual phone cutoff is not reproduced.

Build20 removes `.fastResults` from the progressive preset, retaining volatile live captions and capture timestamps. The shipped progressive preset was verified to contain that flag, and Apple documents it as faster but less accurate because it uses a smaller context window. It then finalizes provisional recognition before automatic request submission in both modes. It calls Apple's non-finishing finalization API, waits for final result delivery, then reads the latest text. Already-final speech avoids extra finalization. Epoch/microphone/cancellation checks prevent stale submission; an unconfirmed Conversation draft remains available for explicit Send. Manual Send still accepts visible words deliberately. It preserves normal “lung” and does not apply a global word replacement. All92 local simulator tests passed, including real corrected-draft submission ordering, error/manual recovery and cancellation; hosted CI/publication status is tracked in app PR3. Actual microphone accuracy still requires physical testing.

See Apple’s [reporting options](https://developer.apple.com/documentation/speech/speechtranscriber/reportingoption) and [preset table](https://developer.apple.com/documentation/speech/speechtranscriber/preset). Apple documents that [finalize(through:)](https://developer.apple.com/documentation/speech/speechanalyzer/finalize%28through%3A%29) publishes finalized results while analysis continues, and the app may still need to consume those result-stream records after the call returns. [SpeechTranscriber.Result](https://developer.apple.com/documentation/speech/speechtranscriber/result) exposes finalization progress. No room audio is uploaded for this input change.

## Remaining platform review and acceptance

Separate draft [PR1339](https://github.com/amos-labs/amos-managed-platform/pull/1339) prevents the platform from sending a long live sentence as one request that its shared mouth clips at400. It streams~180-character word-safe pieces with byte-for-byte text concatenation. Source CI46155235323 passed2174 library tests (10 skipped),including both new regressions,all8 integration shards,format/Clippy/Quality; receipt-only final verification is in progress. It is not merged/deployed; platform rollout remains outside the voice-only approval. Unusually long single uninterrupted tokens are a documented residual limitation.

Meeting answer/private-marker fixes remain separate PR1333, CI/gate passed but not deployed. TTS changes do not change the reasoning model. Listen to native-v2 controls and test real Meeting/Conversation/interruption/immediate follow-up at Natural1×. Test the user's actual phrase and difficult word. Sound naturalness, rare-word pronunciation and actual-device acceptance remain pending.
