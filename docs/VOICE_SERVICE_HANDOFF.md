# Native voice: reviewed server and prepared rollout

The user wants a natural, serious English voice with a brisk conversational pace. Build15 passed the physical echo/immediate-follow-up test; build16 passed Hearing you/complete paused-question acceptance. The disliked voice is labeled AMOS voice, identifying the native backend path. Build17 remains available to the internal TestFlight Team. Local playback time stretching may also affect naturalness; use Standard (1×) for the first native audition.

## Verified deployed implementation

The user's deployed-code review request was completed through the existing reviewed read-only diagnostic. [Source run46142672149](https://github.com/amos-labs/amos-managed-platform/actions/runs/46142672149) retrieved the actual server source (SHA256 `35da6cf4571826eec00a469af28bbebc1502deaca953605821bbd7c1ebcbd21d`) behind a credential-syntax guard. It uses Faster Qwen3-TTS streaming CustomVoice, defaults to Ryan, does not pass a delivery instruction and ignores numeric speed. Its NumPy interpolation performs sample-rate conversion, not speaking-rate acceleration.

[Capability run46142839101](https://github.com/amos-labs/amos-managed-platform/actions/runs/46142839101) confirmed the loaded model directory is **0.6B CustomVoice**, which ignores style instructions, while the installed streaming API exposes `instruct`. [Capacity run46143039416](https://github.com/amos-labs/amos-managed-platform/actions/runs/46143039416) confirmed an active voice unit on the existing NVIDIA L4 with roughly15GiB free VRAM and34GB free disk. No1.7B TTS asset was staged in the research bucket. These are feasibility observations, not a real1.7B load benchmark.

## Candidate fix

[PR1337](https://github.com/amos-labs/amos-managed-platform/pull/1337) brings the serving implementation under version control and prepares the official pinned1.7B CustomVoice model. It requests natural American English, calm confident professional delivery, brisk conversational pace, clear articulation, natural intonation and short pauses. It keeps native pitch, the known Ryan default, existing streaming budget/framing and24kHz mono signed-16 PCM. It adds a complete-utterance warmup, exact-head CI checks, model/source integrity guards, synthetic before/after WAVs and automatic rollback if the voice restart/health/audio checks fail.

Twenty-one local and hosted native contract/release tests pass, using a fake model and numerical waveforms. Full repository checks remain required. The user explicitly approved the protected workflow and voice-only rollout of reviewed head`f0c83219cb09af5478fd57ce6feb2e924dfc53ce` once required tests pass and no REWORK findings remain. No release has been dispatched yet; no new model generation, hardware provisioning, paid voice provider or native quality acceptance is claimed.

The earlier diagnostic-only [PR1335](https://github.com/amos-labs/amos-managed-platform/pull/1335) is closed as completed without merge. Meeting answer/private-note filtering remains separate [PR1333](https://github.com/amos-labs/amos-managed-platform/pull/1333), with its full CI/gate passed and no deployment yet.

## Live acceptance after rollout

Listen to the same short business answer and numbers/dates in the before/after WAVs. At Standard(1×) on iPhone, test a real Meeting reply, a Conversation reply, interruption and one immediate follow-up. Check serious but natural tone, speaking pace, pronunciation, last-word completeness, gaps and first-audio latency separately. Do not claim the voice is resolved until it is heard and accepted. Upstream code: https://github.com/andimarafioti/faster-qwen3-tts/blob/main/faster_qwen3_tts/model.py . Official checkpoint: https://huggingface.co/Qwen/Qwen3-TTS-12Hz-1.7B-CustomVoice .
