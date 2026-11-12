# Conversation foundation — review build 0.3.0 (9)

Implements the first app-side slice of the November 12 briefs, continuing from build 8. Backend source reviewed: `amos-managed-platform` main `63ea766`.

## Working in this slice

- Conversation, Work, and Account navigation. Meeting remains an explicit mode, and the Action Button shortcut enters it. Leaving Meeting ends its session; switching tabs does not silently end capture, and a persistent microphone/Pause strip is visible outside the meeting screen.
- A Conversation shell with a local in-memory draft. Sending is explicitly unavailable. No assistant-mode field or proposed event is sent to the legacy server.
- Authenticated `GET /api/v1/companion/operator-context`, with `Cache-Control: no-store`, cache bypass, one refresh retry on 401, schema validation, and both company IDs checked before rendering.
- Work uses the real selected catalog packages and their existing Mission/Automation status. It distinguishes loading, no selection, no listed work, denied/unavailable, unsupported schema, review required, and truncated results. It does not invent progress, approve, resume, or dispatch work.
- The workflow catalog opens the existing `/workflows` web configuration flow. It explicitly asks the user to check the web company and wait for approval; the app does not optimistically apply a selection. Refresh reads the confirmed result.
- Account switches through `POST /api/v1/auth/switch-tenant`. The request is limited to a known active membership; the returned company and company-user IDs are pinned before saving. Meetings, cards, drafts, and projections clear before switching. Request epochs reject late results after switching or signing out. A stale refresh failure cannot clear credentials that have since changed.
- A reusable static document/page viewer and reference validator are prepared for the future display contract. References are HTTPS and same-origin, with no embedded credentials or nonstandard origin. The WKWebView uses an ephemeral store, disables JavaScript, has no native message bridge, and blocks cross-origin navigation. It is intentionally not wired to guessed `document`/`html` event payloads. Rich JavaScript pages require a reviewed sandbox policy.

## Backend contract still needed

The reviewed main branch has operator context and company switching, but no new `mode.changed`, `message.send`, `response.text.delta`, `activity.*`, `question.*`, or `workflow.*` assistant contract. No production rollout of those features was inferred from a planning document.

Before wiring the next slice, freeze:

1. Capability/revision negotiation; mode create/change semantics; response/turn correlation and text-delta ordering.
2. Typed message acknowledgement, retry/idempotency, attachment references, and cancellation.
3. Durable history and cursor replay, including identity/company binding and snapshot contents.
4. Activity and workflow IDs/statuses, structured questions, and exact decision/receipt correlation.
5. Document/page fetch references, MIME types, expiry, redirects, authenticated fetch and sandbox policy.
6. Per-installation approval registration/challenge/signature ceremony. A meeting `approval.resolve` remains only a room decision record until actual governed execution is linked.

## Not implemented or claimed

No hosted agent loop, new backend endpoint, native workflow write, autonomous job dispatch, model picker, live assistant messaging, streamed reply transcript, conversation history, native signed approvals, notification preferences/deep links, fallback audio upload, or independent TV receiver. Existing meeting protections and unknown-event tolerance remain.

A default microphone does not start on sign-in, relaunch, company switching, or opening the Conversation shell. The document viewer is a prepared component, not a claim of full dynamic-page or attachment support.

## Validation and acceptance

44 tests cover the previous meeting/audio/presentation behavior plus company-scoped context/schema checks, late-result rejection, failure versus empty work, workflow filtering, actual request headers/body, target membership pinning, and viewer URL restrictions. Auth tests use disposable in-memory storage; the production default remains device-only Keychain storage.

UI checks use an isolated preview app with explicitly labeled sample data. Production records, authenticated company switching, keyboard/accessibility across all device sizes, headphones/car/background audio, AirPlay, and live workflow configuration require real-account/device acceptance. No TestFlight upload or backend deployment is part of this PR.

## Sources

- [iPhone brief](https://claude.ai/artifact/WA6bsgYF9K6kerBHnvFRNL#0bb15df4-3449)
- [Principal agent / platform plan](https://claude.ai/artifact/1oEyLhD4MmZaQybkLbZdzZ#4e54b658-32a7)
- Platform `docs/IPHONE_WORKFLOW_HANDOFF_LINCOLN.md`, `src/routes/companion.rs`, `src/routes/auth.rs`, `src/mcp/workflow_workspace.rs` at the reviewed revision.
