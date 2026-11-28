# Native voice rollout and listening acceptance

The native voice upgrade is deployed and healthy. [Voice-only release 46151574558](https://github.com/amos-labs/amos-managed-platform/actions/runs/46151574558) passed live source/model identity, warmup, health and two non-silent PCM checks. **Human listening and real-device acceptance remain pending.** No managed-platform PR was merged or platform service deployed.

## Reviewed source and change

The original serving source SHA-256 `35da6cf4571826eec00a469af28bbebc1502deaca953605821bbd7c1ebcbd21d` used Faster Qwen3-TTS with 0.6B CustomVoice, default Ryan, no style instruction and ignored numeric speed. Its interpolation was sample-rate conversion, not a pacing control. The 0.6B checkpoint ignores delivery instructions. Source/capability/capacity inspections are documented in backend [PR1337](https://github.com/amos-labs/amos-managed-platform/pull/1337).

The deployed server SHA-256 `5cafe1e3d63050d3cb265d6c7b1c98f354290cde7c703bcef567c40aa1c045ca` loads official 1.7B CustomVoice revision `0c0e3051f131929182e2c023b9537f8b1c68adfe` on the existing L4. Profile `natural-brisk-v1` requests natural American English, calm confident professional delivery, brisk pace and short pauses. Ryan/default mapping, native pitch and 24 kHz mono signed-16 PCM remain. Full-utterance warmup precedes serving. The original source and model remain available for rollback.

The user approved the protected workflow and voice-only rollout after required tests/no REWORK. The first attempt stopped before activation on a model-file 403; old voice stayed healthy. Corrected exact-file, short-lived GET transport succeeded without IAM/bucket/role policy changes or raw credential forwarding. Four fixed synthetic WAVs returned through bounded SSM reads and passed size/hash checks. Backend PR1337 remains draft/unmerged.

## Observed metrics and app playback

The same synthetic phrases took 7.52→6.00 seconds and 7.44→6.80 seconds: 20.2% and 8.6% shorter at native 1×. New first-audio times were 0.211/0.210 seconds versus 0.177/0.177 before, measured on the voice cell; app/network/language-model delay is excluded. Compared with the old app Brisk 1.15×, the second phrase is slightly longer (6.80 versus 6.47 seconds), so do not claim every phrase is faster than accelerated playback.

Build 0.3.0 (18) defaults Natural · 1×, migrates prior automatic Brisk once, preserves explicit Fast and subsequent user Brisk choices, and bypasses PCM time-pitch/downloaded rate processing at 1×. Optional extra speeds remain in Account. Its 86 local tests and hosted CI passed; signed production archive verified. Publication status is tracked in the app PR and TestFlight.

Fresh backend corrected-source CI passed 28 voice/transport/rollback tests, 2,172 library tests (10 skipped), all eight integration shards, Clippy and Quality. Exact-head receipt verification reused identical passing code evidence. The terminal human-only REVIEW covers the disclosed workflow, brief outage and listening acceptance; no REWORK remains. Synthetic tests do not establish perceived quality. Meeting answer/private-note filtering is separate [PR1333](https://github.com/amos-labs/amos-managed-platform/pull/1333), CI/gate green but not deployed; this TTS upgrade does not change the assistant reasoning model.

## Listening acceptance

At Natural · 1× on the iPhone, test a Meeting reply, a Conversation reply, interruption and an immediate follow-up. Compare the synthetic before/after business answer and dates/numbers. Judge serious but natural tone, pace, pronunciation, complete endings, gaps and first-audio latency separately. The user confirmed earlier build15 echo/immediate-follow-up and build16 Hearing you/complete paused-question behavior, but build18/new native voice still needs this listening check.

[Streaming implementation](https://github.com/andimarafioti/faster-qwen3-tts/blob/main/faster_qwen3_tts/model.py). [Official checkpoint](https://huggingface.co/Qwen/Qwen3-TTS-12Hz-1.7B-CustomVoice).
