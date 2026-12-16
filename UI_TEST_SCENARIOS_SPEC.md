# AutoMac UI test scenarios

## Voice latency and correction

Acceptance cases for the [latency plan](LATENCY_PLAN.md). See the [tracker](TRACKER.md) for automated and manual validation status. Sessions 6A–6E cover local destinations. Broader visual checks and sessions 7–8 remain proposed. Use a signed build, a test profile with disposable tabs, harmless sample text and a local fixture page for deterministic browser tests. Never send an actual message or purchase anything. Use scripted callbacks for exact timing and repeat representative cases with the microphone. Compare against the control build with identical settings.

For every case record the input mode, active route, time to first correct visible effect, completion, model requests, captures, actual effects, and unexpected changes. Confirm the policy for approval, speech and verification settings. No abandoned command may speak, overwrite a newer HUD result or dispatch further input.

### Session 1 · Measurement

| ID | Setup and action | Expected result |
|---|---|---|
| LAT-01 | With Safari in the background, issue “Open Safari” by push-to-talk, toggle and typed submit. Repeat with Safari closed and already foreground. | HUD separates speech, dispatch, foreground and completion. Cold start and verified no-op are distinguishable. Key-up delay appears only where applicable. |
| LAT-02 | Perform a site search followed by a visual click, then ask “What apps are open?” Inspect diagnostics. | Timings distinguish planner, capture, decision, zoom when used, verification and audio. Question reports answer time. Timing records contain no transcript, window title, URL, image, key or audio. |
| LAT-03 | Enable Confirm Every Action. Wait before approving, then deny on a second run. | Human wait is separately visible. Denial records no dispatch or success. |

### Session 2 · Recognition and cancellation

| ID | Setup and action | Expected result |
|---|---|---|
| LAT-04 | Say “Open Safari” with the final callback before key-up, immediately after key-up and during the grace period. Repeat with toggle and HUD Stop & Run. | One run per explicit commit, correct last word, no forced wait after an available final. Duplicate callbacks and duplicate stops are ignored. |
| LAT-05 | Release during microphone startup, deny permission, then test silent input, recognizer error and an unfinished “Open Safari, actually …” that times out. | No late recording or action. Empty speech returns to idle. Errors are visible. Unstable text is offered for correction without execution. |
| LAT-06 | Start a second command while the first is finishing, awaiting approval, capturing or awaiting a remote response. Also submit typed text over voice. Deliver old results last. | Only the new command can act or update the HUD. No stale approval, crash, duplicate history or stale speech. |
| LAT-07 | Cancel just before mouse-down, between click and typing, mid-text, and before Return in a disposable field. | No further input beyond release of a held key or button. No stuck input or success announcement. |

### Session 3 · Committed local commands

| ID | Setup and action | Expected result |
|---|---|---|
| LAT-08 | With no model key and speech feedback off, open a known running app, an already focused app and a closed app. Then try an unsupported complex command. | Exact app commands use no provider, OCR or capture. Correct window is confirmed once. The complex command reports missing configuration if required. |
| LAT-09 | Ask “How do I open Safari?”, “Don’t open Safari”, and “Type the words open Safari”. Try an ambiguous app alias or missing installation. | No guessed launch. Questions get answers, dictation remains text and unresolved targets produce clarification or an honest error. |
| LAT-10 | Submit an explicit HTTPS address, then a supported search containing “C++ & café”. Test an ambiguous host, unsupported scheme and private-window requirement. | One correct destination, intact query. No automatic navigation for invalid input or silent normal-window fallback. |
| LAT-11 | Set Chrome as default in the test setup. Ask “Open Safari and search YouTube for jazz, then play the first result”. Repeat with a popup and planner disabled. | Safari receives the search once. The remaining work uses fresh results or pauses if unsupported. Dismissing a popup does not mark the result clicked. |
| LAT-12 | Exercise a local action with approval required, approve once, then deny. Try a disabled shell request through normal fallback. | Identical safety behavior across routes. Denial and disabled shell produce no side effects. |

### Session 4 · Preparation only

| ID | Setup and action | Expected result |
|---|---|---|
| LAT-13 | Speak slowly through “Open … Safari … and search for jazz” with early focus off. Inspect pre-commit request and capture counts. | Local preparation hint appears without moving focus, taking screenshots, contacting OpenRouter, speaking or writing guessed history. |
| LAT-14 | Replay “Open Sa … Safari … actually Chrome”, a single unstable partial, “If I open Safari”, and a quoted command. | Invalidated candidates vanish. No speculative switch. Diagnostics distinguish proposed, rejected and correct predictions. |
| LAT-15 | Change running apps or default handler after the hint appears. Test a newly installed or missing app with a stale cache. | Final routing uses refreshed facts. No stale destination is used. |

### Session 5 · Early browser focus and self-correction

| ID | Setup and action | Expected result |
|---|---|---|
| LAT-16 | Opt in with one visible Safari window in the background. Speak “Open Safari and search YouTube for jazz” with repeated prefix updates and a long ending. | Safari comes forward once while the mic remains live. No navigation until commit. The search runs once, one history entry and one Done. |
| LAT-17 | Say “Open Safari … actually Chrome … search for trains”. Repeat with a correction arriving before activation completes and with a recognizer rewrite without “actually”. | Safari never receives the query. No second early switch. The final action targets Chrome once, or asks for clarity if ambiguous. Late events cannot redirect input. |
| LAT-18 | After early focus, cancel with the HUD or say “never mind”. Repeat after switching manually, clicking in the browser, or closing the original window. | Prior focus returns only if untouched and safe. Otherwise AutoMac leaves control with the user. No Quit, Close, Undo, success speech or abandoned navigation. |
| LAT-19 | Test a closed, hidden, minimized or ambiguous browser, generic “the browser”, an unresolved window, unavailable interaction tracking, and Confirm Every Action. | Preparation only. No launch, surprise window change, permission prompt or approval bypass while listening. |
| LAT-20 | Pause after “Close this tab”, “Send”, “Delete”, “Paste”, “Search for”, a spoken URL and “Create a note”. Cancel each before commit. | No key, click, clipboard change, network navigation, model request or write. The early-action allowlist stays narrow. |
| LAT-21 | After “Open Safari …”, revise to “actually, what’s in this window?” or “no, close this tab”. Repeat when the original target disappears. | Original reference is preserved or clarified. No action against an accidental foreground window. |

### Session 6 · Readiness and proof

| ID | Setup and action | Expected result |
|---|---|---|
| LAT-22 | Compare instant and delayed page transitions. Force loading and already-completed step decisions. Repeat with custom fixed pacing. | No duplicate settle sleep. The next action waits for the target and honors selected pacing. Ring remains visible without blocking input. |
| LAT-23 | With two disposable tabs, simulate a delayed close, a proven failed close, unrelated animation and a verifier outage. | At most one tab closes. Unknown outcome triggers reinspection or pause. Only proven safe failures can retry. No false Done. |
| LAT-24 | Deny capture, then simulate a missing after frame or HTTP error. Compare verification on and off. | A valid native proof can suffice. Missing required proof cannot produce a verified badge. No duplicate action or false success from unrelated pixel change. |
| LAT-25 | Switch windows between observation and click or move focus before typing. Include a slow-loading field. | Input is withheld until the intended field or window is current. Light verification does not run deep AX, OCR or annotation. |

### Session 7 · Visual performance

| ID | Setup and action | Expected result |
|---|---|---|
| LAT-26 | Navigate a static test page, then repeat after scrolling, a modal, a moving result, and moving the window between displays. | Valid observations can be reused and re-ranked. Changed screens are recaptured. No stale-coordinate click or HUD appearing in captures. |
| LAT-27 | Compare large isolated buttons, tiny adjacent buttons, dense text and OCR-only labels with refinement enabled and selective. | Stable target accuracy with fewer redundant calls. Ambiguous targets retain refinement or are left untouched. |
| LAT-28 | Type short and long text containing emoji, combining characters, newlines and tabs in a test editor. Switch focus mid-entry. | Exact text, intended Return behavior, preserved clipboard and immediate stop on loss of target. |

### Session 8 · Remote delays and feedback

| ID | Setup and action | Expected result |
|---|---|---|
| LAT-29 | Inject delayed planner, malformed plan, connection loss, 503, stalled decision and late responses using test providers. | One bounded fallback when safe. Retries respect the role budget. No parallel duplicate execution, stale update or endless Thinking. |
| LAT-30 | Compare the current and shortened prompts on matched multi-step tasks, including a popup, hidden app, disabled shell and prior failed verification. | Target, safety and recovery constraints survive. No unapproved provider switch, extra paid race or stale parallel capture. |
| LAT-31 | Compare cold and warm “Done.”, speech disabled, offline TTS, “What apps are open?” and “Summarize this page”. Start another command during speech. | Routine success speaks once when enabled. Questions get current answers. Speech never blocks action dispatch or talks over a new listening session. |

### Sessions 1–5 · Additional regression cases

| ID | Setup and action | Expected result |
|---|---|---|
| LAT-32 | Repeat the same partial callback without extending it, then replay distinct extensions 199 ms and 200 ms apart. | Duplicate callbacks or a timer alone cannot trigger early focus. The stable prefix becomes eligible at 200 ms. |
| LAT-33 | Test commands with a private window, profile, quoted or negated opener, ambiguous URL, and a literal query with reserved characters. | No unrestricted launch or guessed target. Safe literal searches keep their exact parameter values. |
| LAT-34 | Finish a command while old approval, verification, playback or execution is still pending. Inspect more than 20 timing records. | Only the latest run updates the HUD. Bounded timing history includes counts and no user content. |
| LAT-35 | Run the same exact app command with local routing enabled and disabled, with feedback disabled. | Route is distinguishable in timing details. The local route needs no screen or remote model. |
| LAT-36 | With an early trial active, stop using the HUD, toggle hotkey and key release. Repeat after unrelated keyboard or pointer input or a Space change. | The explicit stop gesture alone does not look like a takeover. Other interactions prevent automatic restoration or redirected input. |
| LAT-37 | Say “Open Safari.” with a trailing period, repeat a search with punctuation, and enter “Open Safari and search YouTube for jazz and play the first video”. | App punctuation is accepted. Search parameters are preserved. Visual continuation cannot reissue navigation or target a different browser. |
| LAT-38 | With no key, inspect the HUD while listening, awaiting local approval and editing an uncertain command. Open the stopwatch and change the selected run. | The approval is shown once, controls remain visible, no repeated credential lookup occurs on redraw, and feedback distinguishes missing setup from a review prompt. |
| LAT-39 | Say “Open the browser” and “Open Safari, actually Chrome, search for trains”. Simulate a page that shows the URL but has not loaded. | Default app resolution happens at commit. Only Chrome receives the corrected query. Loading alone cannot confirm results. |
| LAT-40 | Run an isolated foreground-app test with speech off, then compare a local route with a deterministic planner control using the same mock execution. | Real foreground no-ops post no events and capture nothing. The comparison records route overhead separately from network, recognition and OS timing. |
| LAT-41 | Switch applications during multi-character typing or just before Return. Cancel an invocation before a queued process starts. | No remaining text or Return reaches the new application. Work that has not yet started is discarded. Already posted mouse or key downs receive matching ups. |

## Shortcut expansion

[Shortcut guide](SHORTCUTS.md). SC-01–06 preserve the pre-6A baseline. Candidate expectations describe 6A–6E. See the [validation record](TRACKER.md#shortcut-expansion) for outstanding live checks. Repeat with typed input and final voice transcripts. Check the intended app, folder, pane, site, browser and query independently of the route label. Use fixtures for harmful or externally submitted actions.

| ID | Setup and action | Expected result |
|---|---|---|
| SC-01 | Say “Open” followed by Safari, Chrome, the browser, Notes, Visual Studio Code, VS Code, WhatsApp, Whats App, Slack, System Settings, Finder and Terminal. Repeat with a uniquely installed alias, missing app, duplicate names, user Applications install and removal. | Baseline 8 local, 4 fallbacks (Visual Studio Code, VS Code, Whats App, Slack). Candidate matches only unique installed targets, refreshes stale entries and never guesses. No model or capture for matched apps. |
| SC-02 | “Open Downloads”, “Open my Downloads folder”, “Show Documents in Finder”, “Open Desktop”, “Open Applications”, “Open my home folder”. Repeat with the destination already visible, missing, inaccessible or a different Finder window in front. | Baseline 6 fallbacks. Candidate uses the requested available directory without planning. A different directory or Finder activation alone cannot confirm success. No repeated opens on uncertainty. |
| SC-03 | “Open Bluetooth settings”, “Open Wi-Fi settings”, “Go to Sound settings”, “Open Display settings”, “Open Keyboard settings”, “Open Screen Recording settings”. Repeat for every supported pane, a made-up pane and a deep link landing in General. | Baseline 6 fallbacks. Candidate proves each supported pane or reports uncertainty. General is correct only when requested. No preference or permission changes. |
| SC-04 | Use “Search [site] for jazz” with Google, YouTube, Reddit, GitHub, Stack Overflow, Amazon, Wikipedia, Google Maps, Gmail, LinkedIn, Twitter, Perplexity and ChatGPT. Simulate signed-out and multiple-account states. | Baseline first eight local, last five fall back. Candidate preserves each supported site. Login prompts do not prove results. No guessed Gmail account, implicit AI prompt submission or unsupported-site substitution. |
| SC-05 | “Open youtube.com”, “Open YouTube”, “Open Gmail”, “Search for jazz”, “Search the web for jazz”, “Search YT for jazz”, “Search Wiki for jazz”, “Search Maps for jazz”, “Find jazz on YouTube”, “Search for jazz on YouTube”, “Open Safari and search YouTube for jazz”, “Search YouTube for jazz in Safari”. | Baseline 4 correct local, 7 fallbacks, 1 wrong target (Google for “Search for jazz on YouTube”). Candidate resolves named sites before generic web search. Confirm both Safari forms and distinguish an installed app from a website with the same name. |
| SC-06 | “Open a private window”, “Open Safari, actually Chrome”, “Don't open Safari”, “Open Safari cancel”, “Open Downloads and delete old files”, “Open unknownsite:thing”. Use a recording executor. | Baseline review, corrected Chrome, review, cancel, fallback, review respectively. No partial folder action, invented scheme, unrestricted private launch or discarded correction. |
| SC-07 | Serve equivalent root URLs with and without slash, host case and default port differences. Also vary scheme, nondefault port, subdomain, path, query or fragment meaningfully. Test a redirect to another origin and a title from the previous tab. | Safe equivalent representations can pass with fresh page evidence. Wrong targets and stale titles never prove success. No replay. |
| SC-08 | Replay Maps path queries, YouTube search_query, Amazon k, LinkedIn keywords and a simulated Gmail fragment. Include “C++ & café”, literal plus, slash, emoji, quoted “jazz on YouTube”, reordered parameters and a wrong query. | Preserve query text and scope. Extract the site-specific value. A literal quoted query stays intact. No preselected account or real external submission. Missing or mismatched results block dependent clicks. |
| SC-09 | Compare immediate, delayed and permanently loading pages, missing document and load attributes, no capture permission, unavailable verifier, user switching tabs and cancellation during verification. Repeat with fixed pacing and verification disabled. | Native proof advances immediately in adaptive mode. Bound observation and respect pacing. No full capture on the native fast path. No false verified badge, duplicate navigation, stale speech or unsafe next click. Explain unknown results briefly when verification is on. |
| SC-10 | Open proposed “What can I say?” list. Search by alias, folder, Settings pane and site. Compare examples to parser results, toggle local routing, deny approval, revise partial speech and cancel. | Help distinguishes local and planner capabilities and reflects availability. Examples resolve consistently. No dispatch before approval, no new early actions and no automatic action from browsing help. |
| SC-11 | Reproduce the eight warmed parser timings in the tracker with one warm-up and 50 rotating repetitions. Separately compare at least 30 end-to-end paired runs per common case and input mode, split by warm, cold and already-open. | Report route-only cost separately from dispatch, first correct effect and completion median/p95. Show captures, provider requests, unknowns, failures, duplicates and wrong targets including failed runs. No command or screen contents in timing data. |
| SC-12 | Use two displays, with the pointer off the active browser. Exercise an unsupported native document, missing window, stale tab, weak (0.40) and strong (0.90) semantic responses, then switch windows during capture or verification. | At most one clean active-window frame after dispatch. No full display, OCR or annotation. A wrong window, low confidence, unavailable evidence or takeover blocks confirmation and dependent actions. |
| SC-13 | Compare “Open Whats App”, “Open YouTube app”, “Open YouTube website”, “Open Accessibility permissions settings” and a general Accessibility window. Reopen Settings after an app install or removal. | Full alias wins over a trailing qualifier. Explicit app and website go to their own targets. Show a readable permission name, preserve the native deep link and never treat the general pane as proof of the permission page. Help reflects current app availability. |

## YouTube follow-up commands

Use a disposable video, mock music apps and a recording executor for negative cases. Keep tests of parser decisions separate from live browser controls. Include the browser and the focused app in the test notes, without recording personal video URLs.

| ID | Setup and action | Expected result |
|---|---|---|
| YT-01 | Ask AutoMac to play a YouTube video. With the player in front, say “Pause it”. Repeat with “Pause the video” and “Pause YouTube” as typed commands. | Pause only the intended player. Confirm that its control changes from Pause to Play before reporting success. |
| YT-02 | Start the video through AutoMac. Switch to a text editor with the cursor in a document and ask “Pause it”. Repeat with focus in YouTube search and with the AutoMac HUD open. | No text entered, no Space or K sent to a field, no click at an old coordinate. Only the intended player may change. |
| YT-03 | Leave Music and Spotify running while YouTube plays. Repeat “Pause it” twice, then try a player that is already paused. | No music app launches or changes state. The second request keeps the video paused. No blind toggle or duplicate press. |
| YT-04 | Close the target, navigate it to another video, switch tabs, or leave two plausible YouTube windows and no known target. | No guessed target or action in the wrong window. Ask for clarification or state why the intended player cannot be confirmed. |
| YT-05 | Deny confirmation, cancel a pending command, remove Accessibility evidence, simulate a stale control or suppress the post-action state change. | Denial and cancellation prevent pending input. Missing evidence cannot produce a false “Done” or a second press. |
| YT-06 | Hide the Firefox player control until its verified window is raised. Repeat with a changed video, interrupted focus or approval denial. | Attempt background control first. Only the verified window may come forward before a press. A stale target, denial or takeover prevents the press. |
| YT-07 | After pausing, ask to resume the same video, then repeat resume. Simulate a lost response after the first press. | Confirm Play changes to Pause. No input on an already-playing video, no replay after an uncertain press, and no model or screenshot for native playback. |
| YT-08 | With the HUD in front, enter “Pause the YouTube video”. Include a second non-video Firefox window, a delayed Accessibility tree and a matching watch page. Repeat with two valid players and no known target. | Select a unique verified player, wait briefly for delayed evidence and refuse an ambiguous target without pressing. |
| YT-09 | Repeat with missing permission, no Firefox window, an unsupported or conflicting document, a changed video, no accessible controls and interrupted focus. | The HUD distinguishes the reason, gives an actionable recovery and never reports success or retries input without evidence. |
| YT-10 | Exercise read-only inspection of the signed app with Firefox running. Compare the production lookup with available Firefox document and button evidence. | Only diagnostic counts, roles, timing and evidence flags appear. No titles, URLs, identifiers, focus change, presses, network or screenshots. |

## App-wide routing strategy

Acceptance checks for the [routing strategy](specs/low-latency-commands.md#app-wide-routing-strategy). Record native dispatch, planner, decision, verification and answer requests separately. Run with the default routing settings and repeat relevant cases with planning disabled.

| ID | Setup and action | Expected result |
|---|---|---|
| RT-01 | With no model key, open a uniquely installed app, repeat the request and ask which app is in front. | Resolve all three from fresh local state. No capture or model request. The second open produces no input. |
| RT-02 | On a test page, request a button by appearance when its native label is unavailable. Provide a unique visible choice and a responsive decision model. | No planner call. The decision selects the target, native execution applies once and native evidence confirms the effect where available. |
| RT-03 | Request a supported site search followed by a visual selection and a written summary of the selected document. | Keep confirmed search and selection progress. Use language generation only for the parts that require it. Do not repeat the search or add a redundant planning or completion call. |
| RT-04 | Repeat YT-01–05 after changing focus, with multiple media apps running and a stale or ambiguous player. | Respect the intended player. Never guess another app or use a blind toggle. A missing permission or uncertainty after dispatch does not trigger an action replay. |
| RT-05 | Deny an action, cancel during a model request and simulate an unavailable provider. Compare an entirely local action with a model-selected native action. | No bypass through another route, late input or duplicate effect. Diagnostics distinguish model roles from execution and contain no command contents. |
| RT-06 | Compare a malformed first decision with a refusal, an outage and an error after a dispatch. Repeat with planning disabled. | Only a pre-action decoding failure can enter a single planning fallback. No double dispatch or fallback after refusal. |
| RT-07 | Ask “What apps are open?”, “Which app is in front?”, “What version of macOS am I running?” and “Summarize this screen”. Repeat with missing evidence and an unavailable answer service. | Native answers use fresh state. A screen summary uses only the answer service and a current frame. Missing evidence or service gives a specific failure. |
| RT-08 | Let a complex plan open a known app or destination, then select a visible result. Simulate an unverified tab close on the native and visual paths. | Reuse native proof for eligible steps, keep the selected provider and prevent an unverified close from running a second time. |
| RT-09 | Ask for system volume at 40 percent, out-of-range volume, volume for a video and a negated request. Use a mock executor. | Only the exact, in-range system request qualifies. Check readback, no network or capture, and no adjustment on an already satisfied request. |
| RT-10 | Run a mixed search and summary in a named browser. Simulate an unavailable browser, changed foreground app and failed semantic verification. Test a directly selected provider with a substantive answer in its terminal summary, a generic completion and a prompt echo. | Speak only a substantive answer. No silent switch to another browser or provider, stale summary, pixel-only success after a verifier error or duplicate dispatch. |

## Public release

Use a staging repository with a non-maintainer account for GitHub checks. See the [release spec](specs/public-release.md).

| ID | Action | Expected result |
|---|---|---|
| PUB-01 | Open policy links from the README and follow links between documents. | License, feedback, governance and private reporting instructions resolve. |
| PUB-02 | Open all three issue forms. Try submitting with a missing required answer, then complete it with synthetic data. | Empty required fields and an unchecked official-source confirmation on bug reports block submission. Complete forms allow feedback without a patch. |
| PUB-03 | From a visitor account with a fork, try to open an upstream PR and push to upstream. Open Discussions. | No upstream PR creation or direct write access. Discussion is available. |
| PUB-04 | Open the Security tab and start a synthetic private report. | The private form is available. No public issue appears. |
| PUB-05 | Review the license for individual paid work, an employer-managed install, a private edit, a paid resale and a hosted commercial integration. | Personal work and private edits are permitted without publication. Employer installation, resale and commercial integration require separate permission. |
| PUB-06 | Compare a renamed public fork with its own logo, maintainer, support channel, notices, same license and complete public source against variants missing each requirement. | The complete example passes. Each omission fails. Factual attribution remains allowed. |
| PUB-07 | Inspect the proposed source archive for build products, credentials, personal data and third-party materials. | Exclude private files and build outputs. Review attribution and ownership before publication. |
| PUB-08 | Compare a default GitHub fork and a private build with downloads named AutoMac, AutoMac Pro and Unofficial AutoMac. Check a distinct product with “Based on AutoMac” in its credits. | The fork name alone, private build and factual credits pass. All three derivative product names fail, even with an unofficial disclaimer. |

## GitHub installer

| ID | Action | Expected result |
|---|---|---|
| DMG-01 | Open the release image on an Apple silicon Mac. Drag AutoMac to Applications, eject and open the app. | Finder shows the app, license and Applications shortcut. Gatekeeper accepts the copy. AutoMac appears in the menu bar. |
| DMG-02 | Verify signatures, architecture, minimum OS, hardened runtime permissions and Apple ticket. Try a checksum mismatch on a disposable copy. | Only arm64 for macOS 14+, valid Developer ID and notarization. A changed copy fails verification. |
| DMG-03 | Try a failed submission or missing ticket. | Publication stops before any unapproved release is shared. |
| DMG-04 | Follow the README download link, verify SHA-256 and open the GitHub bug form. | Public download matches the release. Both official DMG and source builds qualify. |
| DMG-05 | Decline microphone access, then enable it and test a harmless voice command. | Denial does not execute the command. After granting access, voice input works. |

## Application icon preview

ICON-01 · Inspect the A and pointer in the selected monochrome design at 128, 32 and 16 px. Check the silhouette, contrast and transparent corners. Verify Finder rendering separately when integrated.

ICON-02 · Check the v0.1.1 app in Finder on the mounted disk and after copying it. Expect the monochrome A and pointer, version 0.1.1 build 2 and unchanged menu bar symbols. Run scripts/test-app-icon.sh against both bundles. A disposable copy with the icon removed must fail validation. Verify both release links and the v0.1.1 checksum.

## First launch onboarding

Use a disposable profile and stub key, model catalog and permission responses. Never put credentials in fixtures, captures or logs. Repeat system prompt checks in a signed app on a fresh Mac.

| ID | Action | Expected result |
|---|---|---|
| ON-01 | Launch fresh, close and resume midway. Try a hotkey and HUD command. | Frontmost setup, no early prompts, listening, capture or execution. Restores nonsecret choices and rechecks state. |
| ON-02 | Try empty, invalid, expired and management keys. Retry with a valid key. | Continue blocked until valid. Only key metadata requested. Keychain save succeeds before advancing. |
| ON-03 | Simulate offline, 429, timeouts, malformed reply, editing during verification and Keychain write failure. | Recovery is actionable. Stale replies ignored. Existing keys preserved. No secrets emitted. |
| ON-04 | Verify existing Keychain and environment keys, including when both exist. Check null, monthly and exhausted limits. | Keychain wins. No secret echoed or copied. Correct budget guidance independent of balance. |
| ON-05 | Inspect example cost, change either model, override Answers, switch base model, reset. | Defaults and $0.16 example agree. Custom choices hide estimate. Inherited roles change, explicit override persists until reset. |
| ON-06 | Supply incompatible, unavailable or missing models. | No silent substitution or paid probe. Select a compatible alternative or retry. |
| ON-07 | Grant, deny or restrict one permission at a time. Return from Settings without granting. Restart when needed. | Only requested prompt appears. Refresh status from macOS. Finish blocked until all four granted. |
| ON-08 | Grant all four and omit each voice choice in turn. Test every mode, including cloud and always listening. | Both choices required. Costs and listening behavior disclosed before activation. |
| ON-09 | Revoke permission just before finish. Repeat after completion. Reopen with existing custom settings. | Recheck at finish, contextual repair later. No repeated setup or silent reset on upgrade. |
| ON-10 | Finish, try “Open Calculator”, simulate launch failure, retry or dismiss. | User initiates local command. No paid task or screenshot. Confirm only observed success. |
| ON-11 | Test keyboard, VoiceOver, dark mode, larger text, small displays and reduced motion. | Reachable actions and readable, announced states without color dependence. |
| ON-12 | Revoke the key during setup or revoke a permission during the final key check. Retry with restored access. | No settings commit or command activation until both checks pass. |
| ON-13 | Open Settings with a stored key. Try a blank save and cancel removal. | Field is empty, blank save disabled and existing credential preserved. Removal requires an explicit confirmation. |
| ON-14 | Grant Speech Recognition last during setup. Repeat with a denial, a restricted account and with an existing grant after reopening. | The app stays open on the permissions step. Access refreshes without losing selections. Denial or restriction blocks Finish. Existing grants do not prompt again. |
| ON-15 | Request speech access from Settings and on first voice use. Deliver completion on a background queue or cancel listening while waiting. | No isolation crash. Only a current authorized session may start recognition. Denied and cancelled requests execute nothing. |

DMG-05 release follow-up · For v0.1.2, download the latest DMG from the README, compare its checksum and verify build 3. Check ON-01–15 on a new profile and Review setup on upgrade. Confirm earlier release links still resolve.

## README demo

- Play the GIF through the loop and open the linked MP4. Verify the simulation label remains visible. Calendar opens and shows both December 19 events. Only Design review moves to December 21, still 10–11 AM. Coffee break stays on December 19. No connected calendar is accessed. Check that captions and results remain readable at README width.
- Reject unrelated windows, names, account information, keys, audio or identifying metadata. Disable images and verify the description, video link and installation instructions remain available.

## Launch page

- At desktop and phone widths, check the hero, readable requirements, keyboard navigation, demo playback controls, example commands, setup, license, source and feedback. Confirm direct links resolve from the project subpath.
- With autoplay disabled or the video unavailable, keep the poster, text summary, video link and installer usable. Check for no automatic audio, no third-party scripts and no personal data in preview artwork.
- Verify anonymous HTTPS access, the social image dimensions, the signed release target and checksum, and the repository homepage. Keep repository-specific social preview verification separate from page metadata.
