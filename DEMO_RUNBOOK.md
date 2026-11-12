# Conversation foundation review — build 0.3.0 (9)

This review build adds Conversation / Work / Account navigation. Conversation sending is not connected yet. For the existing spoken demo, choose **Open Meeting mode** and use the meeting checks below.

Before accepting this foundation, test a real company context, authorization failure, refresh, empty selection, workflow review, and company switch. Start a meeting and verify Pause remains visible when switching tabs. Switch companies or sign out while a context request is in flight; no old draft, card, or work data may reappear. Changes made through web workflow setup must remain unapplied in the phone until confirmed on refresh. Do not present a room approval as an executed Mission.

The static viewer is a prepared component; new document/page events, live assistant messaging/history, signed execution approvals, and cloud notification integration remain pending. See `docs/CONVERSATION_FOUNDATION.md`.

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
