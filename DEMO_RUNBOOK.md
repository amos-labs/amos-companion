# AMOS Companion · Build 34 voice test

Start with one iPhone on iOS 26 or later, signed into an AMOS workspace with Conversation enabled. Use the local **0.4.0 (34)** install or check the build in TestFlight once it is available. The changes to how quickly the app sends and listens can be tested before the [platform update](https://github.com/amos-labs/amos-managed-platform/pull/1403). The new Ryan delivery requires separate activation on the voice server.

1. Open **Conversation** and tap the speaker icon. Turn on **Spoken replies**, set **Voice for next reply** to **Ryan**, and set **Speaking speed** to **Natural · 1×**. The server voice picker is hidden in private conversations.
2. Select **Tap to speak**. Allow microphone and speech recognition access if requested. Wait for **Speak now**, then ask “Which device should I use?” Expect **Hearing you**, one question in the transcript, then one reply.
3. Stay quiet during the answer. Confirm it ends cleanly, with no invented laughter or missing words. Check for **AMOS voice · Ryan** during speech. **iPhone voice · fallback** means the phone spoke the reply. Neither voice should appear as a new message from you.
4. As soon as **Speak now** returns, ask “What about the other device?” Then try “Could you help me with the…”, pause for a second and finish “proposal for Friday?” Check that the pause stays inside one request.
5. Type a question. Hide the keyboard and check that your draft survives. Send it, scroll up during a longer answer, then select **Latest** to catch up.

## Two phones

Use separate accounts with Conversation enabled. A TestFlight invitation gives access to the app, and each tester needs their own AMOS sign-in. Choose a different voice on the second phone. Keep them out of earshot, or use headphones. Ask for a long answer on one phone and a short one on the other at the same time. Swap roles and repeat. Check that both hear a complete reply to their own question and that the microphone is ready for a follow-up.

For a problem, record the app build, iOS version, microphone route, voice label and speed. Note whether the delay happened before sending or after playback, and whether text arrived. Use only sample data. Remove private messages and credentials from feedback screenshots. The [voice handoff](docs/VOICE_SERVICE_HANDOFF.md) explains the test limits.

---

# Multi-user voice and source labels — build 0.3.0 (22)

1. Use two signed-in iPhones in companies where Conversation is enabled. Select Natural · 1× and George on one, Bella on the other. Ask for a long reply on the first and a short reply on the second while the first is speaking. Both should receive complete audible replies without repeating the question. A bounded wait under load is allowed.
2. Compare George's sentence/clause flow with the accepted candidate preview; confirm original brisk pace, final words and the long medical-word pronunciation.
3. Stay silent while each reply speaks. There must be no self-created user message. Ask one immediate follow-up, then interrupt a queued reply with a different question; cancelled speech must not play later. Repeat in Meeting with Hey Amos.
4. In Conversation, verify the source caption identifies AMOS voice · George/Bella. If the server audio is unavailable and the iPhone speaks, it must explicitly identify iPhone voice · fallback.
5. Pause capture and send typed text on the same session; verify audible recovery. Switch company and confirm older audio/drafts do not return.

100 local simulator tests pass; these do not establish audible phone quality or real acoustic echo rejection. Platform PR1344 and its reviewed sidecar upgrade must be live before declaring multi-user production acceptance. Distribution remains TestFlight-only.

---

# Final speech before automatic requests — build 0.3.0 (20)

Ask “What is the longest word?” through the Conversation microphone and check the final You message, then try a sentence that really includes “lung.” The app must send the recognizer's final result, rather than an earlier provisional spelling, and must not globally replace one word with another. Repeat in Meeting using Hey Amos. Pause capture while words are settling and confirm no old request is sent. A failed finalization retains the Conversation transcript for reviewed, explicit Send. Check immediate Hearing you feedback, interrupted turns and an immediate follow-up. All92 simulator tests pass; actual on-device acoustic accuracy still needs this test.

The native natural-fast-v2 voice is live and uses original playback at Natural1×. A same-text short control took5.28→4.48seconds; a509-character paragraph reached its final phrase. Current platform long-sentence cutoff fix1339 remains a separate draft pending final review/deployment permission.

---

# Misheard speaker echo — build 0.3.0 (19)

While AMOS speaks, stay silent and check that a slightly misrecognized echo does not cut the answer off. Then interrupt with “Hey Amos stop” and ask a different question. After it finishes, ask a follow-up immediately. All88 simulator tests pass, including the captured-time “long/lung” regression, explicit stop, new speech and later quotation; real acoustic/device acceptance is still pending. This guard does not rewrite user transcripts or fix arbitrary pronunciation.

---

# Natural native playback — build0.3.0(18)

Build18 is available in the existing internal TestFlight Team. Native v1 passed live checks; the user rejected its pace, and the v2 native retune is now live after pace and ASR-completeness checks. On upgrading from the old default Brisk setting, Account→Voice should select Natural1× once. An existing Fast preference remains. Choose Brisk, relaunch and verify that the new choice persists. At Natural1×, listen for original voice timing without the phone's speed effect, then repeat at optional Brisk/Fast. Test Meeting and Conversation replies, interruption and one immediate follow-up.

All86 local tests pass, including real offline PCM duration/pitch and preference migration. The server's naturalness, serious tone and brisk pace are not accepted solely by these tests. Compare the private before/after synthetic WAVs from the native rollout, then listen on the actual iPhone. The backend rollout remains separately reviewed and gated; build18 is available in TestFlight.

---

# Follow-up status ordering — build 0.3.0 (17)

Interrupt an answer with a new question. Hearing you should acknowledge the words, then Thinking must remain visible while that follow-up waits, even if the older response.done arrives in between. A server rejection should show its sentence and clear the pending state. Repeat the build 16 pause/formatting/source-label checks below.

---

# Input acknowledgment and rendering — build 0.3.0 (16)

1. Speak a question. The first accepted words should show Hearing you, one light haptic in the foreground, and the live transcript beside the microphone. Thinking should follow submission. Do not interpret Thinking as a server execution result.
2. Pause briefly after “Could you help me with the…” and continue with “proposal for Friday.” The app should send one complete question, not the fragment. Send can submit the recognized words explicitly. A complete final result normally waits one second of quiet; a hanging connector gets 2.2 seconds; missing-final recognition has a bounded fallback.
3. In a reply with bullets/bold, verify clean formatting. Interrupt it: show Reply stopped, without the server’s private bracketed history note. The stored events and replay cursor must remain intact.
4. During speech, note AMOS voice or iPhone voice beneath the status. This distinguishes native service output from a local fallback when reporting unnatural speech. It does not identify the deployed Qwen speaker/model.
5. Repeat build 15’s no-self-hearing and immediate-follow-up test. The user confirmed that test passed on build 15; build 16 requires a new combined phone check.

Native voice quality remains a separate speech-cell task; no speaker or native synthesis style was changed in this build.

---

# Immediate follow-up acceptance — build 0.3.0 (15)

Build 15 keeps matching-echo rejection during the short ring-out period while accepting a different question that begins immediately after the reply (with 100 ms capture/playback timestamp tolerance). This corrects build 14's broader acoustic-tail guard.

Ask a question, stay silent through the answer, then ask a different follow-up as soon as it finishes. Verify there is no self-created You message, and the follow-up is accepted once. Repeat after Stop and across several turns. This supplements the build 14 acoustic checklist below; all physical-phone acceptance remains separate from simulator rules tests.

---

# Speaker-echo acceptance — build 0.3.0 (14)

The recognizer now receives an explicit input-sample timeline. Playback windows on that same timeline reject delayed loudspeaker transcripts before they can become user messages in either mode. Matching output fragments are filtered even on an echo-cancelled route. Voice activity alone no longer interrupts AMOS; an accepted partial transcript triggers barge-in. Explicit wake/stop remains available on uncancelled input. Capture after the short acoustic tail is accepted even if it quotes a previous reply.

Brisk is now 1.15× rather than 1.25× after the user's report that build 13 sounded less human. Account → Voice retains Standard and Fast. Build 13's persisted 1.25 preference migrates to the gentler Brisk value. PCM time stretching uses more segment overlap; offline tone rendering checks duration and pitch, not perceived human likeness.

1. In Conversation, ask a question, then remain silent through and after the answer. No new You message or self-answer should appear. Repeat for several replies, short and long, and with phone-speaker volume high.
2. Ask a follow-up once after the answer. It should be accepted without repeating. Confirm Stop and “Hey AMOS, …” during playback. On an echo-cancelled route, try a different spoken interruption. Repeat with AirPods and a speaker route change.
3. Repeat in Meeting, including the eight-second follow-up window. Assistant audio must not become a room transcript or a new addressed turn.
4. Compare Standard and Brisk using actual speech. Verify the final word, sentence gaps, microphone-pause recovery, and only one voice source playing. Tone tests cannot establish natural cadence or real acoustic echo rejection.

---

# Speaking pace acceptance — build 0.3.0 (13)

The default is Brisk (1.25×). Account → Voice → Speaking speed also offers Standard (1×) and Fast (1.5×); the preference applies to the next reply in either mode. Streamed PCM uses pitch-independent time stretching, downloaded speech uses rate-enabled playback, and on-device fallback uses a faster synthesis rate (Apple’s synthesis rate is not a linear speed multiplier).

1. In both Conversation and Meeting, hear a complete reply at Brisk. Check the last word, pauses between streamed sentences, Stop, interruption, speaker and AirPods output. Compare Standard and Fast on the next replies.
2. Relaunch and verify the selected pace persists. Toggle spoken replies and verify the preference still applies.
3. Repeat the build 12 microphone-pause/typed-message recovery check below.

Offline rendering verifies that actual PCM output duration decreases at Brisk/Fast while the input tone keeps its frequency. This is not a physical-phone acoustic acceptance or a guarantee that slow server synthesis will keep up with faster playback. Test real streaming cadence on the phone.

Backend/artifact review (Nov 28): platform main remains `6d2aee2` (Nov 23); no newer merged companion API change or other open backend companion PR was found. The refreshed iPhone artifact’s last implementation sections remain the November 14 live-audio/files and signed-approval additions, already supported by the app. The November 15 `/spoken` API is an optional clip-input path; this app keeps on-device transcription. Generated PowerPoint downloads use the existing generic file/share path. No speculative protocol changes were made from the older proposal sections.

---

# Voice recovery acceptance — build 0.3.0 (12)

68 simulator tests pass; they verify the app's output lifecycle and transport behavior, not audible output on an iPhone. Backend Meeting improvements must be verified separately after their deployment.

1. In Conversation with spoken replies enabled, ask a short question using the microphone. Pause the microphone, type another question on the same connection, and verify the second reply is audible.
2. Toggle spoken replies off/on, then ask again. Verify only one voice source plays.
3. Interrupt a reply and ask a follow-up. Verify the new generation plays instead of being cancelled by a notification about the old one.
4. Pause the microphone while keeping the socket open, then receive a reply after a signed approval; audio output should restart without capture resuming.
5. Check quiet mode, media volume, speaker/headphone route and phone-call interruptions. Capture still requires explicit resumption after a system interruption.
6. In Meeting, ask an ordinary question and a follow-up tied to earlier room context. An unavailable answer service must say so after the backend fix; a repeated question is not a successful answer. Check arithmetic, a clear summary, and an unknown company fact. Do not call answer quality accepted from a canned provider fixture.

The prior build acceptance records follow.

---

# Combined app acceptance — build 0.3.0 (11)

Build 11 combines the previously verified Conversation path with PR #2's read-only Coding reviews. All 63 simulator tests pass; the signed iPhone archive and signature verification pass. These checks do not establish real-account Coding sync or physical-phone behavior.

1. Use build 0.3.0 (11). In Account, confirm the intended company and its correct Company ID.
2. In Conversation, send “Say hello in one sentence.” Confirm a single real reply. Check microphone, spoken reply, Stop and explicit Meeting mode using the existing checklist below.
3. In Coding, refresh and open a job intentionally synced from the computer to this account/company. Confirm title, summary, check results and patch; no command or approval should execute.
4. Switch companies while a Coding request/detail is open, then switch back. Old list/detail content must clear immediately and late responses must not reappear. Sign out and confirm the same clearing.
5. While an explicit Meeting session is active, open Coding and verify the visible microphone/Pause strip. Viewing Coding must not start a microphone session.

The sections below retain the prior build 10 and Meeting acceptance records.

---

# Conversation acceptance — build 0.3.0 (10)

Current status: the backend redeployed successfully on November 15 with the phone's confirmed company ID in the Conversation allowlist. The phone was subsequently found running build 9; after build 10 was reinstalled, the user confirmed “AMOS replies now” for the test message. Basic live Conversation request/reply is verified. The remaining live checks below are still pending. See [integration notes](docs/CONVERSATION_FOUNDATION.md).

After backend resolution:

1. Sign in, confirm the intended company and ID, and send “Say hello in one sentence.” Verify one streamed real reply and no microphone permission for typing.
2. Enable spoken replies. Verify platform voice or the explicit Conversation system-voice fallback, speaker volume, text/audio correspondence, Stop, and barge-in without duplicate replies.
3. Tap the microphone; verify immediate hearing/working feedback, transcription, explicit Pause, and silence while waiting for the next request. Test a call/audio-route interruption and explicit resumption.
4. Reconnect during a reply. Stored text must not duplicate, live audio must not replay, and an uncertain user message must not automatically resend. Relaunch, switch companies, and sign out; no other company's conversation or files may appear.
5. Complete secure browser sign-in. On an eligible owner/admin account, verify consent, exact approval scope, Face ID/passcode cancellation, Yes and No, and server-confirmed clearing. A websocket acknowledgement alone must not execute work.
6. Attach a supported small file, receive a real generated file, download/share it, and inspect Markdown and HTML display cards. Verify display.clear closes the viewer and HTML cannot navigate or load remote content.
7. Check Work refresh and hosted workflow review. Native Mission decision answering is still pending. Check external-screen mirroring and microphone/playback routing on actual receiver hardware.

Automated contract tests do not replace these live checks. No TestFlight upload is included. The following sections retain historical Meeting checks; older build numbers describe those earlier acceptance records.

---

# AMOS iPhone demo runbook

## Before presenting

1. Use an iPhone running iOS 26, preferably a 2024 or later model with echo-cancelled input. Put it on a powered stand, use the built-in speaker, and leave Control Center microphone mode on Standard.
2. Use signed build 0.2.0 (8). A development build is installed on the connected iPhone. For TestFlight, distribute the signed build 8 archive through Organizer using the approved Nuvola Networks LLC team.
3. Sign in using the AMOS company account intended for the demo. Choose the correct company if more than one is listed. Do not enter credentials into the old local prototype.
4. Confirm with the backend developer that the production companion route, owned Qwen model, and Qwen3-TTS voice cell are deployed. The endpoint's unauthenticated 401 alone does not establish that voice is configured.
5. Tap Start ahead of the presentation so permissions and the English speech model download are complete. Pause, then Resume when the meeting is ready. A permission failure must leave the mic off.

## Spoken demonstration

- Speak normally around the phone. It should remain on Listening and send stable text without answering every sentence.
- Say “AMOS, where would you start with a Texas course pilot?” Verify a real spoken answer arrives.
- Say “Wait, only consider Texas” while AMOS is speaking. On a device with confirmed echo-cancelled input, local detection should silence playback. Tap the word as the explicit interruption fallback. Verify the correction is transcribed as a new addressed turn.
- Mention AMOS in the middle of a sentence. That mention must not wake the assistant.
- Ask for a specific proposal with a reviewer and date. If the backend sends an approval, verify the exact card, Approve, and Not yet behavior. Approve is a real platform decision, but the current companion backend does not launch a mission; do not present it as completed execution.
- Tap Pause. Verify the orange microphone indicator disappears. Resume only by an explicit tap.
- Lock the phone during a session. Verify the Live Activity word and Pause control on hardware. An incoming call must pause capture without automatic restart.

## Connection and failure checks

With a Debug build, triple-tap the word to inspect event and transcript-span counters; meeting content is not exposed in diagnostics. Disconnect and restore the network. Check that there is one approval card, a locally paused mic remains off, and previous reply audio does not restart. A new turn should work after reconnect.

If no audible reply arrives and the app reports a voice-service problem, check the server's Qwen3-TTS configuration. The app intentionally does not read response text through the system voice to conceal silent server audio. If on-device speech is unavailable, use a supported physical iPhone; the simulator is not the microphone acceptance environment.

## Acceptance record

Automated checks: 36 passing tests, including signed-host Keychain storage and readiness after retry, plus successful simulator/device compilation. Physical-device diagnostics confirmed production session creation, recovery from initial socket 404s, and Listening with the microphone active. Still required before calling the whole demo verified: real audible Qwen response, stand microphone pickup, echo/barge-in behavior, lock-screen controls, and Pause/reconnect checks on an iPhone. No latency or acoustic acceptance bars have been claimed from simulator testing.

## TestFlight preparation

The app and widget use Nuvola Networks LLC (65M4R87855), explicitly approved by the user. The signed build 8 archive is ready for Xcode Organizer distribution to the matching App Store Connect app. Review export-compliance, privacy declarations, beta review access, and usage permission text against the actual deployment before distributing. The app sends account authentication and meeting transcript text to AMOS and receives reply audio; room audio is not continuously uploaded. No upload was performed during this fix.

## Action Button shortcut

On an iPhone with an Action Button, install build 6 and open AMOS once. In Settings → Action Button → Shortcut → Choose a Shortcut, choose AMOS Companion → Start AMOS Meeting. Press and hold the button; unlock if prompted.

Verify a cold launch restores sign-in and reaches Listening, a warm launch starts once, an active session is not duplicated, and a paused session resumes. When signed out, it should show sign-in and require running Start again afterward. First-time speech/microphone prompts still require the user's response. The connected iPhone 14 cannot verify the physical button. The user reported working spoken replies on October 29; voice pacing and quality remain with the backend developer.

## Build 7 interaction acceptance on a phone

- Say “Hey AMOS,” including a short pause before the actual question. Confirm Hearing you, a light foreground haptic, and a responsive microphone waveform as soon as the wake phrase is recognized. Wake alone should not send turn.commit.
- Ask the question. Confirm Thinking / Working on your request, then the speaking waveform during real reply audio.
- After the answer, confirm Listening and silence. Ask a follow-up during the existing eight-second window without repeating the wake phrase. After that window, use “Hey AMOS” or tap again.
- Compare quiet replies with build 6 at the same device media-volume setting and route. Check loud syllables, clicks/pumping, and intelligibility. The app boosts quiet samples by at most 6 dB; backend level and device volume still matter.
- Test barge-in at room volume: extra speaker gain must not make AMOS wake itself. If needed, use tap-to-interrupt while the backend and echo-cancellation path are tuned.
- Enable Reduce Motion and verify the status remains understandable without motion. Pause must still release the microphone and stop playback.

Automated tests and preview rendering do not establish these acoustic acceptance results. No physical-device test of the build 7 changes has been claimed.

## Screen sharing (build 8)

1. Open the top-left Options menu → Show on a screen.
2. For AirPlay, connect the iPhone and receiver to the same Wi-Fi, then use Control Center → Screen Mirroring. A projector can use an Apple TV on its HDMI input. For a cable, use the correct iPhone display adapter/HDMI cable and select that input.
3. Choose Open presentation. Ask AMOS to show something on the screen; the backend's current text/decision card should appear. Ask Clear the screen and verify it disappears.
4. Verify a replacement card and clear order, Close, local Hide current card, and Pause microphone. Approvals are reviewed through the existing meeting UI after closing presentation.
5. End/sign out or disconnect the meeting and verify old content is removed. Connect/disconnect the external display and test microphone/reply routing, since AirPlay or HDMI can affect audio routes.

This is iPhone screen mirroring, including controls, rather than an independent TV canvas. Charts, images, and files are not supported in this build. Hardware casting and live backend display commands have not yet been verified. Consider Focus and notification settings before presenting.
