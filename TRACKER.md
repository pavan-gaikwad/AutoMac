# AutoMac tracker

16 December 2026 · [Roadmap](ROADMAP.md) · [Latency plan](LATENCY_PLAN.md) · [Behavior spec](specs/low-latency-commands.md) · [UI scenarios](UI_TEST_SCENARIOS_SPEC.md)

## Launch page · 16 December 2026

Built the site from main /docs. The initial GitHub Pages deployment inherited an unavailable custom domain. Withheld the website link pending verification. Checked desktop and phone layouts, keyboard navigation to setup, the local assets, the poster and the direct MP4 fallback. Verified the public v0.1.2 DMG against its published SHA-256. GitHub confirmed the custom repository social image. No app or installer changes.

## README demo · 16 December 2026

Published an 18-second Calendar simulation in the README. The looping GIF links to the MP4. Both show a sample design review moving from December 19 to December 21 at 10 AM.

## Public release · 16 December 2026

[Release policy](specs/public-release.md) · [AutoMac Community License 1.0](LICENSE) · [Official repository](https://github.com/pavan-gaikwad/AutoMac)

- PUB-01–04 · Issue forms cover bugs, feature requests and improvements. Verified public source access, Issues and Discussions enabled, pull requests disabled, private vulnerability reporting enabled and only the owner listed as a collaborator. Confirmed all three forms in the GitHub chooser and the required official-source checkbox in the bug form. No live issue submitted. Separate visitor write tests pending.
- PUB-05–08 · Reviewed permitted use and branding examples against the license. No external legal review. No external Swift packages declared. Build products and local credentials excluded from the source release.
- All 114 Swift tests passed from a clean source archive. Live application checks below remain partial.

## Application status

**Sessions 1–5, 6A–6E, native routing and Firefox YouTube follow-ups implemented. Live validation remains partial.** The signed release bundle was updated in place and relaunched. Local routing defaults to on. Early browser focus defaults to off and also requires local routing, Confirm Every Action off and adequate window and interaction evidence.

| Session | Implemented | Evidence and remaining checks |
|---|---|---|
| 1 · HUD timing | Stopwatch, last 100 in-memory traces, stage breakdown, counters, median/p95 by route and prediction counts | Timing report tests, rendered HUD and controlled measurements below. Full voice and live network distributions pending. |
| 2 · Speech | End audio immediately, accept final before or after release, offer uncertain text for review, isolate cancelled runs | Scripted result ordering, silence, timeout, late execution and stale approval tests. Live microphone, permission transitions and mid-input cancellation pending. |
| 3 · Local commands | Exact app focus and launch, HTTP(S), direct search, explicit browser routing, supported first-result continuation | App no-op, approval and denial, no provider path, query encoding, correction and missing verification tested. Real cold launch, browser page verification and visual continuation pending. |
| 4 · Preparation | Local hints, stable prefix and correction tracking, cached installed apps and machine identity | Scripted recognition revisions include duplicated and changed text. Real utterance coverage pending. |
| 5 · Early focus | Single opt-in activation, ownership checks, correction and guarded restoration | Simulated windows cover delayed activation, approval mode, interrupted focus, changed input, missing window and opt-out. Live microphone-driven switches and actual Spaces remain unverified. |
| 6A–6E | Adaptive destination checks, local commands and searchable help | See [shortcut expansion](#shortcut-expansion). |
| App-wide routing | Native status, system volume and Firefox playback, direct decision and screen-answer routes, selective planning | See [routing checks](#app-wide-routing). |
| Remaining 6, 7–8 | Proposed | Review broader readiness, visual capture and network budgets after live baselines. |

## Validation record

- The starting suite passed 34 tests. The final release suite passed 51 tests with no failures. The original planner-specific YouTube test explicitly selects the control route. The new tests cover local parsing, timing, voice commit ordering, cancellation and focus ownership. See [LowLatencyTests.swift](Tests/AutoMacTests/LowLatencyTests.swift).
- The release build passed strict signature verification with the same Apple Development identity and bundle ID. AutoMac relaunched from the workspace bundle. No permission settings were changed.
- An isolated AppController and SwiftUI HUD harness linked against the release core rendered approval, review, no-op completion and the stopwatch. Denying an app command recorded no dispatch. Private-window input stopped for clarification. This was an offscreen harness, not a live microphone test.
- **Already-satisfied app command.** With Firefox already frontmost and speech feedback disabled, 50 typed submissions confirmed the existing window with zero failures, dispatches, model calls or captures. Median and p95 from submit to confirmation were 8 and 11 ms in the first batch, then 5 and 7 ms in a second 50-run batch. These numbers exclude launch, switching and speech. HUD timing marks the result state update, not physical display refresh.
- **Controlled routing comparison.** In 50 alternating pairs of “Open Safari” with the same mock executor, speech, verification and settle delay off, the local route measured under 1 ms median and p95 to mock dispatch at millisecond resolution. The zero-network planner fixture with a real system snapshot measured 5 ms median and 6 ms p95. Neither route sent a model request or changed a window. This measures local routing overhead only.
- **Outstanding acceptance work.** Run LAT-01–21 and LAT-32–41 on live voice and browser fixtures where applicable. Measure last-word accuracy, manual takeover, lead time, wrong early switches and correction rates. The targets in the plan remain hypotheses until those runs. LAT-22–31 are for later sessions.

## Shortcut audit

15 December 2026 · [Shortcut inventory](SHORTCUTS.md) · [SC-01–13](UI_TEST_SCENARIOS_SPEC.md#shortcut-expansion)

**Pre-6A baseline.** Read-only probes used the existing SwiftPM debug AutoMacCore module with the production parser, installed app resolver and default browser handler. Of 49 deliberately varied phrases, 20 chose the intended local action, 28 fell back and one routed a YouTube request to Google. Six additional guard cases produced the expected parser outcomes. These results describe this Mac and sample only. No app execution, live speech, screen capture, model calls or live page checks were part of this audit.

Confirmed locally that Foundation compares the example.com root addresses with and without a trailing slash as unequal. The Maps path and Gmail fragment templates yield no first URL query item. These are reproducible risks in the native destination check. The cause of the reported individual warning is unconfirmed.

Parser and target lookup only, in ms. One warm-up per phrase, then 50 samples each with rotating order, monotonic timing, median and nearest-rank p95.

| Phrase | Median | p95 |
|---|---:|---:|
| Open WhatsApp | 0.623 | 0.755 |
| Open Whats App | 1.504 | 1.795 |
| Open Downloads | 1.566 | 1.766 |
| Open Bluetooth settings | 1.563 | 1.841 |
| Search YouTube for jazz | 0.148 | 0.173 |
| Search for jazz on YouTube (wrong target) | 0.150 | 0.176 |
| Open Safari | 0.117 | 0.150 |
| Open youtube.com | 0.141 | 0.175 |


## Shortcut expansion

15 December 2026 · 6A–6E delivered · [Behavior spec](specs/low-latency-commands.md) · [UI cases SC-01–13](UI_TEST_SCENARIOS_SPEC.md#shortcut-expansion)

- **6A** checks the active browser after one dispatch. Adaptive mode skips the fixed pause. Ambiguous native evidence can use one clean browser-window frame. No blind replay. Fixed pacing remains in Safety & Agent.
- **6B** adds explicit aliases, user Applications discovery, compiled pattern reuse and searchable Settings → Shortcuts. Help labels local and planner routes. Early focus remains opt-in with the original eligibility rules.
- **6C–6D** add the five named Finder folders and 13 Settings destinations. The executor preserves the native Settings scheme. Folder and pane evidence are separate from ordinary app activation.
- **6E** adds named websites, site aliases, trailing browser selection, site-first and query-first searches, LinkedIn and X/Twitter. Gmail and AI submissions stay outside local search.

### Validation

The release suite passed 63 tests, including 12 [shortcut expansion tests](Tests/AutoMacTests/ShortcutExpansionTests.swift). Approval, cancellation, focus loss, strong and weak mock verification, takeover during verification, no replay, unsupported inputs, missing aliases and destination identity have automated coverage. The release bundle passed strict signature verification with Apple Development signing. The prior idle copy was relaunched from the same path and the new process completed startup. No permissions were changed.

Replayed the same SC-01–05 sample using the actual installed-app resolver and default handler. **42/49 intended local routes**, comprising 9/12 apps, 6/6 Finder, 6/6 Settings, 10/13 site searches and 11/12 alternate phrases. Zero observed wrong targets. Two VS Code forms requested review. Slack, opening Gmail and the three excluded searches fell back. All six SC-06 guard cases kept their original outcomes. This sample measures parser choices only.

| Warmed debug lookup · same rotating sample | Median ms | p95 ms |
|---|---:|---:|
| Open WhatsApp | 0.189 | 0.240 |
| Open Whats App | 0.330 | 0.411 |
| Open Downloads | 0.012 | 0.015 |
| Open Bluetooth settings | 0.016 | 0.020 |
| Search YouTube for jazz | 0.049 | 0.060 |
| Search for jazz on YouTube | 0.051 | 0.063 |
| Open Safari | 0.028 | 0.034 |
| Open youtube.com | 0.035 | 0.047 |

The isolated SwiftUI harness rendered the Shortcuts view with a search field, examples and route labels. Five typed AppController submissions reached approval and were denied with zero dispatches, model calls or screenshots. Full Settings window interaction and live search filtering were not exercised. Live microphone, browser, Finder, Settings, multiple displays and network verification remain pending. The test runner lacked Accessibility and Screen Recording access. These checks do not establish real-world latency or a live success rate.

### Controlled pacing check

Used eight isolated orchestrators concurrently in 30 batches, with paired typed adaptive and fixed configurations for each of four local routes. The fixture acknowledged dispatch immediately and always returned ready. All 240 runs finished with one step, no requests, no captures and no failures. Median/p95 from submission to simulated effect were 5/12 ms adaptive versus 657/664 ms fixed for folders, 5/12 versus 659/664 for Settings, 5/12 versus 660/664 for addresses and 6/12 versus 660/664 for site searches. This isolates the configured 650 ms wait. It excludes launch, live Accessibility, page loading, actual rendering, speech and network latency.

## YouTube follow-up investigation

Before the routing update, a reported “play a YouTube video” then “pause it” failure exposed a missing local route and missing player identity across commands. A read-only probe of the existing parser and candidate generator used a synthetic Firefox window titled “Example - YouTube”. “Pause it”, “Pause the video”, “Pause YouTube” and “Pause YouTube in Chrome” all fell through to model handling and included Apple Music toggle and next-track candidates. The media shortcut itself chooses running Spotify or defaults to Music. A toggle is classified as nonvisual and lacks player-state verification. The exact action selected in the reported run is unknown. No browser controls or media apps were touched. See [YT-01–05](UI_TEST_SCENARIOS_SPEC.md#youtube-follow-up-commands).

## App-wide routing

Implemented the [routing spec](specs/low-latency-commands.md#app-wide-routing-strategy). See [RT-01–10](UI_TEST_SCENARIOS_SPEC.md#app-wide-routing-strategy) and [YT-01–07](UI_TEST_SCENARIOS_SPEC.md#youtube-follow-up-commands).

- [CommandRouting](Sources/AutoMacCore/Decision/CommandRouting.swift) handles local Mac state, screen answers, single visual choices and planning separately. [AgentOrchestrator](Sources/AutoMacCore/Orchestration/AgentOrchestrator.swift) reuses supported native steps inside plans. A malformed first decision can use one enabled planning fallback. Unverified input stops without replay. The stopwatch separates model roles.
- The user approved raising only the verified Firefox window if the player control is hidden. The local shortcut checks the process, window, video and playback state. It tries the background button first, then reacquires the control after any approved focus change. It never switches tabs. The same checks apply to resume. See the [shortcut guide](SHORTCUTS.md#firefox-playback-and-focus).
- The release suite passed 79 tests including 16 [native routing tests](Tests/AutoMacTests/NativeRoutingTests.swift). Fixtures cover focus changes, hidden and stale controls, no-op and uncertain presses, approval denial, provider choice, missing answers and mixed search, selection and summary. The rebuilt Apple Development bundle passed strict signature verification and relaunched from the existing path. No permissions changed.
- The isolated release AppController harness rendered shortcut help. Three typed status questions completed in 0–4 ms with speech disabled, zero model requests and zero captures. Denying pause, resume and volume at confirmation produced no input or remote work. These timings exclude voice recognition and do not measure browser latency.
- Live Firefox playback and focus remain unverified because the runner lacks Accessibility access. Check a real YouTube watch page with the player selected, then repeat from another app with Music open. Live speech, external providers, volume changes and screen capture remain untested in this round.

## Installer v0.1.0

- DMG-01–03 · Built arm64 from 3d6586c for macOS 14+. Verified the signed image, mounted layout, Applications link, license, copied app signature, hardened runtime, microphone and Apple Events entitlements. A changed image failed checksum verification as expected. Apple accepted the submission. Stapled and validated the ticket. Gatekeeper approved the image and copied app.
- DMG-04–05 · Downloaded both public assets from GitHub. SHA-256 matched the local image. Gatekeeper accepted the downloaded DMG and app copied from it. Bug form accepts official DMG builds. First launch on a clean Mac and live microphone checks remain pending.

## App icon · v0.1.1

ICON-01–02 · Selected the flat monochrome A and cursor. Verified all ten icon sizes in the local build, mounted DMG and copied app. Missing icon failed validation. macOS preview displayed the mark with a light system frame. All 114 Swift tests passed. Apple notarized the image and Gatekeeper accepted both the image and copied app.

## First launch · native implementation

[Spec](specs/onboarding.md) · [ON-01–15](UI_TEST_SCENARIOS_SPEC.md#first-launch-onboarding) · Both planned sessions delivered together for v0.1.2.

- Release build and local Apple Development signature verified. All 123 Swift tests passed including nine onboarding cases. Tests cover key metadata and failure paths, stale submission cancellation, credential changes, draft resume, overrides, unavailable models, review cancellation, individual permission gates, revalidation and local routing.
- Signed native smoke test used an isolated bundle with sample key verification, simulated permissions and the live public OpenRouter catalogs. Checked secure input, both recommended models, advanced controls, disabled Finish at three grants, quit and resume with voice choices preserved, success with four simulated grants and opening the real Calculator app locally. No real key or system grants used.
- Remaining manual checks include Keychain replacement and removal, permission denial on macOS, upgrades and full accessibility testing.

### Speech authorization crash · 16 December 2026

Crash reports showed main-actor assertions in both onboarding and first voice use when macOS returned authorization on a background queue. Shared the queue-independent callback across both paths. All 125 tests passed including background grant, denial, restriction and existing permission cases. Signed local release build resumed step 3 after live key revalidation and showed all four permissions allowed. User confirmed the repaired app works. Fresh macOS prompt and live voice retesting remain separate checks.

### Published v0.1.2 · build 3

[GitHub release](https://github.com/pavan-gaikwad/AutoMac/releases/tag/v0.1.2) from 799545d. All 125 release-mode tests passed from a clean snapshot. Apple notarized the signed DMG. Downloaded the public README asset and checksum without authentication. Verified SHA-256, stapled ticket, Gatekeeper acceptance for image and copied app, arm64 architecture, build version, license and icon. Earlier releases retained.
