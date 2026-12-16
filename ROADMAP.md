# AutoMac roadmap

Updated 16 December 2026 · [Tracker](TRACKER.md) · [Latency plan](LATENCY_PLAN.md) · [Behavior spec](specs/low-latency-commands.md) · [Shortcut guide and audit](SHORTCUTS.md)

The [AutoMac website](https://pavan-gaikwad.github.io/AutoMac/) and repository share a custom social preview. Keep the download and setup details in sync with each release.

The [Calendar simulation](specs/public-release.md#calendar-example) is available in the README as a looping GIF and an MP4.

[App-wide routing strategy](specs/low-latency-commands.md#app-wide-routing-strategy) applies to every milestone. Use native macOS capabilities first, a decision model when a bounded choice needs help, and a general LLM only for work that requires it.

| Milestone | User-visible result | Status |
|---|---|---|
| 1 · Timing | Inspect a command with the HUD stopwatch and compare recent runs. | Implemented. Initial controlled measurements recorded. |
| 2 · Speech handoff | Release or Stop & Run commits once when the final transcript is available. Uncertain text stays editable. | Implemented. Live microphone validation pending. |
| 3 · Local commands | Open an app without a planner or screenshot. Route explicit browser searches to the named app. | Implemented. Foreground no-op measured. |
| 4 · Preparation | See a local preparation hint while speaking. | Implemented. Prediction coverage needs real speech samples. |
| 5 · Early focus | Optionally bring one named, running browser forward while speaking. | Implemented, off by default. Correction and restore tested with simulated windows. |
| 6 · Readiness, verification and shortcut coverage | Confirm links sooner, then expand local app, Finder, Settings and site commands. | 6A–6E implemented. Live validation pending. |
| Command routing | Let a decision model handle supported choices without a mandatory planning call. Reuse native execution and verification at each step. | [Implemented](TRACKER.md#app-wide-routing). Live provider comparison pending. |
| YouTube follow-up | “Pause it” controls the same video even after focus changes. | Implemented for Firefox. Background control first, verified window raise allowed. [Live validation pending](TRACKER.md#app-wide-routing). |
| 7 · Visual pipeline | Reduce duplicate capture, OCR, zoom and typing work. | Proposed |
| 8 · Remote waits and feedback | Bound model delays and tune cold speech. | Proposed |

The [shortcut guide](SHORTCUTS.md) covers verification, aliases and discovery, Finder locations, Settings panes and site searches. Other session 6 checks for focus, typing and tabs remain in the [latency plan](LATENCY_PLAN.md#session-6--replace-blanket-waits-with-evidence). Review behavior and update the spec before any implementation.

Next validation is a live comparison of typed and voice commands, warm and cold browser starts, corrections and manual intervention. Keep early focus opt-in while measuring benefit and wrong switches. Include [SC-01–13](UI_TEST_SCENARIOS_SPEC.md#shortcut-expansion) and [RT-01–10](UI_TEST_SCENARIOS_SPEC.md#app-wide-routing-strategy) with [YT-01–07](UI_TEST_SCENARIOS_SPEC.md#youtube-follow-up-commands) alongside the existing latency scenarios.

## Public release

[Release policy](specs/public-release.md) · [Published on GitHub](https://github.com/pavan-gaikwad/AutoMac) under AutoMac Community License 1.0. See the tracker for [PUB-01–08](UI_TEST_SCENARIOS_SPEC.md#public-release) checks before publication.

### Apple silicon DMG

[Installer spec](specs/public-release.md#apple-silicon-installer--v010) · [v0.1.0](https://github.com/pavan-gaikwad/AutoMac/releases/tag/v0.1.0) published for Apple silicon on macOS 14+. Apple notarization, public checksum and Gatekeeper checks passed.

### App icon

The selected flat black-and-white A and cursor is bundled in v0.1.1. Menu bar status symbols are unchanged.

### First launch

[Native onboarding](specs/onboarding.md) and the speech authorization crash fix are published in [v0.1.2](https://github.com/pavan-gaikwad/AutoMac/releases/tag/v0.1.2). Continue clean-install testing of the macOS prompt, live speech, upgrades and accessibility.
