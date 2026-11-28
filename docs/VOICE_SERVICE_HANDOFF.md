# Native voice tuning: outstanding dependency

The user wants a serious, natural English voice at a brisk conversational pace. They reported that 1.25× playback sounded less human and that build 15’s gentler 1.15× still sounded weird/slow. The echo/follow-up test passed on the physical iPhone in build 15. Tempo controls are functional; native voice quality is not accepted.

## Verified integration

- Companion `tts_request_body` requests PCM at `speed: 1.0`. `tts_from_env` defaults to `qwen3-tts` and `Ryan`; environment settings can override those defaults. Two separately approved read-only metadata inspections succeeded on 2026-11-28. The refined result identifies Faster Qwen3-TTS and `MODEL.generate_custom_voice_streaming`; `Ryan`/`English` occur in the server source. The effective speaker, checkpoint/model size and installed version remain unverified.
- The platform’s generic voice API supports input, voice, format, and speed. This does not establish how the separate speech cell implements speed.
- `deploy/speech-cell/install-asr.sh` references a TTS process under `/opt/amos/tts` and `http://127.0.0.1:8010/v1/audio/speech`. The checked-in speech-cell directory contains the ASR server/installer, not the TTS server.
- The accessible voice branches and AMOS repository inventory were checked. No current TTS serving implementation/deployment workflow was found. GitHub admin access is confirmed. This Mac has no AWS profile or environment authentication; credentials were not retrieved from GitHub secrets.
- Build 16 identifies AMOS voice versus iPhone fallback in the speaking UI. The user confirmed that the disliked voice is labeled AMOS voice, confirming that this is the native backend audio path. Local tempo processing may also affect naturalness; compare at Standard (1×) during a native audition.

## Needed from the voice-service owner

Put the existing TTS server source and approved deployment path under repository control, with secrets excluded. The approved refined inspection ([run 46141813120](https://github.com/amos-labs/amos-managed-platform/actions/runs/46141813120), reviewed head `d0380c5`) identifies the library/path and confirms a voice lookup, but not actual synthesis kwargs or runtime model configuration. It did not generate audio, retrieve runtime configuration, restart anything or deploy. Six boundary/redaction tests passed, and the deployment job was skipped. Both one-inspection approvals have now been used; there is no approval for another cloud operation or a configuration change.

Confirm the actual model variant, effective speaker, supported request fields, generation parameters and whether rate changes use synthesis or resampling. Call names include NumPy interpolation, but that is not evidence of a pitch/rate defect without the implementation. Missing `.get` keys do not prove a field is unsupported. No passwords or keys should be pasted into chat. Faster Qwen3-TTS upstream documentation: https://github.com/andimarafioti/faster-qwen3-tts . Its current API does not prove which controls are available in the installed deployment.

Qwen’s official SDK accepts style instructions for its 1.7B CustomVoice path; the 0.6B path ignores them. Confirm the deployed variant before introducing an `instruct` field in the wrapper. Reference: https://github.com/QwenLM/Qwen3-TTS/blob/main/qwen_tts/inference/qwen3_tts_model.py

## Concrete audition

At normal phone playback, compare the current English voice with one supported alternative using: “Speak in clear, natural American English at a brisk, steady conversational pace. Use a calm, matter-of-fact professional tone, normal intonation and brief pauses.” Preserve 24 kHz mono signed-16 PCM and the existing framing. Avoid stacking native acceleration with phone acceleration.

Use the same short greeting, business answer, numbers/dates, and two-sentence follow-up for both candidates. Listen for natural pronunciation, final-word completeness, sentence gaps, and sustained streaming continuity. Measure time to first audio and generation speed separately from speaking rate. Do not call a tone/frequency test a natural-voice acceptance or a canned model fixture an intelligence evaluation.

The user accepted build 16’s Hearing you feedback and one complete submission after pausing mid-question. Build 17, with the additional pending-response state fix, is available to the internal Team in TestFlight. These confirmations do not constitute native voice-quality acceptance.
