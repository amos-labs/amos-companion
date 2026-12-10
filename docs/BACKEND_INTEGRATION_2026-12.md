# December backend integration — build 26

This candidate starts from merged Companion PR #8 and the public Apache-2.0 source release. It targets the existing production endpoint and keeps all five voices: Amos, Ames, Ryan, Bella and George.

## Speech and search

PR #8 fixes the playback-only → microphone audio-engine race, tracks final transcript spans, and allows a bounded finalization timeout to submit the latest recognized speech. Genuine input errors still preserve the draft for an explicit Send; cancellation and account changes cannot submit an older request. The existing echo, barge-in, Hearing you feedback and pitch-preserving speed behavior remain. Search now supports multi-word prefix matching in shared history and search within an ordinary local Conversation.

## Home, Work and Coding

[Platform PR #1370](https://github.com/amos-labs/amos-managed-platform/pull/1370) adds a membership-private Coding journal and optional cross-journal recall. The identity response includes `coding_conversation_id`. Companion validates this against the deterministic `amos-continuity-v1/coding/<tenant>/<user>` hash, alongside the existing Work (`company`) and Home (`personal`) IDs. Missing Coding identity remains compatible with older servers; no arbitrary or locally invented journal is sent.

With **Account → Continue desktop conversations** enabled, Conversation offers Work, Home, Coding and Private. Home is personal history linked to the selected company. Each hosted mode has its own protected draft, model choice, search, events and Clear Context boundary. The separate Coding tab remains the workstation review surface.

**Recall across Home, Work and Coding** is an additional, default-off choice scoped to the current origin, tenant and user. When enabled, a continuity-linked session create includes `shared_context: true` with the existing `continuity_id`, `device_id`, exact Int64 `clear_after`, voice and model. Unlinked sessions omit the recall field. Old stored links decode with recall disabled. A policy change discards the live session before another request, preserves the draft, and pauses the microphone; turning shared conversations off also clears the recall preference. Changing company cannot inherit another company's consent or draft.

The server owns bounded recall, historical context handling, superseded/forgotten messages and each journal's cleared boundary. It does not treat remembered conversation as approval. Private remains on-device, has no hosted journal, and sends no continuity or shared-context requests.

## Other backend changes

[Platform PR #1390](https://github.com/amos-labs/amos-managed-platform/pull/1390) broadens Conversation availability when no deployment allowlist is configured and expands the included Qwen route's context. These are server behaviors; Companion retains the existing Included/Frontier choices and authorization errors. No client company allowlist, model identifier, token limit or automatic paid-tier upgrade was added. Marketplace billing, economic-pulse and app-learning endpoints are separate platform surfaces and are not coupled to microphone use.

## Validation and release

The complete local regression suite passes 138 tests, including exact pinned recall requests, backward-compatible identity/link decoding, separate Coding drafts/models/clear boundaries, policy replacement that pauses input, account isolation, Private exclusion and older-server recovery. The pre-existing speech finalization, echo, source, queued-voice and search tests are included. Synthetic Account and Coding conversation screens are rendered for inspection.

The app and widget are version 0.4.0 (26). Xcode 27.2 uses the iOS 27.2 SDK, addressing the SDK warning that Apple sent for the older build 23. Build 24 is already available through TestFlight. Build 26 requires a separate release request; no backend deployment, repository policy change, APNs credential change or TestFlight upload is part of this candidate.

Before device release, select each hosted mode under one company and verify the correct history, draft, selected voice and model. Turn recall on, ask about a harmless fact saved in another mode, turn it off and verify a new session and paused microphone. Repeat a company switch and Private conversation, then check first voice start, a brief hesitation, interrupting a reply and an immediate follow-up on a physical iPhone. Simulator routing and audio-graph tests do not establish acoustic voice quality or real-account model behavior.
