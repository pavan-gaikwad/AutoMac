# AutoMac latency plan

15 December 2026 · Sessions 1–5 and 6A–6E implemented · Broader visual work pending

See the [behavior spec](specs/low-latency-commands.md) and [validation record](TRACKER.md). The analysis below describes the original pipeline and delivery plan.

**Goal.** Make the first correct change on the Mac as soon as the instruction permits, then finish the rest without unnecessary pauses. A wrong window appearing sooner is a regression. Track first visible progress, final result, and spoken feedback separately.

**Recommendation.** Start with exact local commands and reliable speech finalization. Use the same local parser during speech to prepare work. Trial one early action behind an opt-in setting, bringing an explicitly named, already-running browser window forward. Keep actual navigation, typing and consequential actions behind the completed instruction. Expand early launches only after measuring the cost of corrections.

[Roadmap](ROADMAP.md) · [Tracker](TRACKER.md) · [UI scenarios](UI_TEST_SCENARIOS_SPEC.md)

## What the user would experience

| What AutoMac hears | While the user speaks | At release or Stop & Run |
|---|---|---|
| “Open Safari … and search YouTube for lofi beats” | Resolve Safari locally. In the early-focus trial, bring its existing window forward once and keep listening. | Check Safari is still the intended browser. Open the final search URL once **in Safari**, verify the results, say “Done.” |
| “Open Safari … actually Chrome … search for trains” | Invalidate Safari as soon as the correction arrives. Discard work prepared for Safari. Keep further focus changes on hold. | Use Chrome only. If the correction is unclear, ask which browser. No request for trains goes to Safari. |
| “Open the browser … in a private window” | Resolve the default handler in memory. An unnamed browser is too ambiguous for early focus. | Honor the private-window constraint or ask. Never send the URL through a normal window as a fallback. |
| “Open Chrome … no, never mind” | Cancel pending work. Restore the original window only when AutoMac still owns the focus change. | No launch, navigation, history entry for the abandoned guess, or success speech. |
| “Close this tab … actually, the one on the left” | Preserve the original app, window and tab reference. No key event. | Resolve the corrected target or ask. If the outcome of a close is uncertain, inspect again before any retry. |
| “What apps are open?” | Prepare an app list locally. | Refresh it, answer the question and avoid changing focus. |

A cold start is a different trade-off. Starting a browser can restore tabs, trigger network activity and reveal content. Quitting it cannot undo that. The first trial therefore prepares a cold launch and dispatches it at commit. A later, separately approved trial could launch one named browser during speech, disclose that it may stay running, and never automatically quit it.

## 1. Where time goes today

The following are code paths and **configured waits**, not measured end-to-end times. The defaults assume push-to-talk, OpenRouter with a key, planning and verification enabled. Toggle and typed submission do not pay the key-up delay. Other providers do not use the OpenRouter planner.

| Path | Current sequence and evidence | Opportunity |
|---|---|---|
| Voice handoff | [VoiceRecognitionService.swift](Sources/AutoMacCore/Services/VoiceRecognitionService.swift#L65) already emits partial text. [AppController.swift](Sources/AutoMac/AppController.swift#L220) sleeps **250 ms** after key-up, then reads the latest text and cancels recognition. A final callback can clear `isListening` before this guard runs. | End audio at release, retain the final result and submit exactly once. Use partials before release. |
| Before the first step | [AgentOrchestrator.swift](Sources/AutoMacCore/Orchestration/AgentOrchestrator.swift#L113) builds a keyed provider and collects a system snapshot. The original planner waited for the full JSON plan of up to six steps. Without a planner the loop normally starts in visual mode. | Resolve exact commands **before** provider construction and full context collection. Turning off planning alone does not give local execution. |
| FAST shortcut | [AgentOrchestrator.swift](Sources/AutoMacCore/Orchestration/AgentOrchestrator.swift#L207) skips a visual decision but can still capture a full before image, execute, settle, capture again, then request semantic verification on a final step. | Prove an app switch with app and window identity. When images are necessary, collect only the evidence needed. |
| Capture | [ScreenCaptureService.swift](Sources/AutoMacCore/Services/ScreenCaptureService.swift#L48) discovers shareable content, captures, collects main-actor workspace and Accessibility (AX) data, runs accurate OCR, ranks targets and attempts two JPEG encodes. [MacSystemContextCollector.swift](Sources/AutoMacCore/Services/MacSystemContextCollector.swift#L141) lists app directories on every snapshot. [CandidateActionPlanner.swift](Sources/AutoMacCore/Decision/CandidateActionPlanner.swift#L107) can scan again. | Separate verification from targeting. Reuse stable metadata and do independent work concurrently. |
| Visual click | [OpenRouterDecisionProvider.swift](Sources/AutoMacCore/Decision/OpenRouterDecisionProvider.swift#L284) can make a second request for a box under 48% in each dimension. [AgentOrchestrator.swift](Sources/AutoMacCore/Orchestration/AgentOrchestrator.swift#L533) adds **120 ms** before clicking. [MacActionExecutor.swift](Sources/AutoMacCore/Services/MacActionExecutor.swift#L337) adds **35 ms** before mouse-down and **25 ms** before mouse-up. | Make the click ring nonblocking. Keep input sequencing until correctness is tested. Refine uncertain targets selectively. |
| Typing | [MacActionExecutor.swift](Sources/AutoMacCore/Services/MacActionExecutor.swift#L21) adds **140 ms** for focus, **8 ms per ordinary character** and optionally **60 ms** before Return, plus key handling. | Prefer a direct search URL where equivalent. Test small Unicode batches after proving the correct input is focused. |
| Between actions | [SettingsStore.swift](Sources/AutoMacCore/Orchestration/SettingsStore.swift#L154) defaults to **650 ms**. Visual shortcuts have a 550 ms floor when delay is enabled, nonvisual ones wait 150 ms. [CandidateActionPlanner.swift](Sources/AutoMacCore/Decision/CandidateActionPlanner.swift#L279) represents step-already-done as a 200 ms wait and loading as 1.5 s. The visual loop then sleeps again. | Observe readiness. At defaults, loading consumes **2.15 s** and an already-done step **850 ms** in scheduled sleeps alone. |
| Completion | [ActionVerificationService.swift](Sources/AutoMacCore/Services/ActionVerificationService.swift#L206) checks change and sometimes calls the model. [AgentOrchestrator.swift](Sources/AutoMacCore/Orchestration/AgentOrchestrator.swift#L674) may request an answer for questions. [SpeechFeedbackService.swift](Sources/AutoMacCore/Services/SpeechFeedbackService.swift#L244) already caches audio and starts synthesis asynchronously. | Shorten verification using stronger local evidence. Optimize cold speech separately, since it cannot improve first dispatch. |

**Worked example.** For a successful “Open Safari” planned as a single visual-change shortcut, the default path can collect three system snapshots (initial, before, after), perform two OCR passes, make a planner request and make a verifier request. Only the planner and first capture block dispatch. The 250 ms and 650 ms waits add 900 ms of scheduled delay through verification, even before counting the variable work. With exact local routing and a verified foreground window, the target is zero planner, screenshot, OCR and verifier requests for that command. Neural speech can still make its own request.

## 2. Measure the right outcome

Use one monotonic clock per invocation, spanning voice, controller, orchestrator, executor and feedback. Extend the existing HUD diagnostics. Keep a small in-memory timing history containing stage, duration, route, result and counters only. Do not copy the existing free-text diagnostic log, audio, transcripts, app titles, URLs, keys or screenshots into timing records.

- Record hotkey down, first audio, first partial, first eligible stable prefix, release or submit, final recognition, commit, first dispatch, first observed correct effect, verified completion, HUD result and first audible response. Estimate last voiced audio separately using the existing level stream and validate it against marked test audio. Never infer consent from silence.
- Break down snapshot, planner, shareable-content lookup, capture, AX, OCR, JPEG, decision, zoom, focus, native event, readiness, verification, retries and speech. Record overlapping spans on a timeline. Count requests, bytes, full captures, retries and cache hits. Show approval time separately and retain the user's full elapsed time.
- For focus use the intended foreground window. For searches record browser navigation and usable results separately. For clicks use the intended UI state. A dispatch, click ring, spinner, unrelated title change or a wrong early switch does not count. If evidence is unavailable, mark it unknown. A question uses time to answer. A satisfied request uses time to confirmed no-op.
- Report median and p95 by command, input mode, warm/cold target and route. For early work keep the signed difference from release, the share already correct at release, and elapsed time from first stable prefix. Also track wrong early actions, corrections, failed restores, dropped final words, false completions, duplicate actions and steps after cancellation. Include failures and timeouts in the report, separately from successful latencies.

### Proposed targets to calibrate after the baseline

| Cohort | Initial target | Guardrail |
|---|---|---|
| Already-running, unambiguous app, early focus off | Release to observed correct window ≤300 ms median, ≤600 ms p95. Committed text to dispatch ≤50 ms p95. | Zero planning or screenshot calls. Measure cold launch separately. |
| Eligible named browser, early focus on | Correct window visible before release in ≥80% of cases with ≥600 ms of speech left after eligibility. | At most one speculative switch. Report coverage across **all** voice commands too. |
| Default visual tasks | Reduce p95 release-to-first-correct-effect by ≥25% and median verified completion time by ≥30% versus the same baseline. | No decrease in task success or click accuracy on matched cases. |
| All routes | Zero unapproved external actions during partial speech, wrong-target input, duplicate irreversible actions, false successes or post-cancel actions in the regression suite. | Any such failure blocks rollout regardless of speed. |

Use the signed release build on the same Mac with fixed display, permissions, settings, browser profile and model. Compare paired runs with feature off/on in alternating order. Start with ten runs per case to find bottlenecks. Use at least 50 per key cohort for a preliminary p95, report sample sizes, and repeat borderline results. Separate recorded transcript replays, real microphone trials, deterministic local test pages and live-network runs. Use disposable tabs and test data. Verify timestamps against observed UI transitions in a sample. No current performance figures are inferred from test-suite duration or model descriptions.

## 3. Delivery sequence

Each session ends with a usable UI change, positive and negative tests, and a comparison against the baseline. The first five sessions follow the approved trial scope. Later sessions still require review. Sessions 1–5 form the shortest route to safe partial execution. Sessions 6–8 can be prioritized using recorded timings.

### Session 1 — Make latency visible

Add the timeline above to the HUD's existing step details. Pass the same invocation ID from [AppController](Sources/AutoMac/AppController.swift) through [AgentOrchestrator](Sources/AutoMacCore/Orchestration/AgentOrchestrator.swift). Mark native dispatch inside the executor, since entry into `execute` precedes focus work. Mark actual playback separately from the call to speak. Add counters to the shared HTTP client and capture pipeline. Keep measurements passive and avoid extra model calls.

**UI exit.** Compare voice and typed “Open Safari”, then a search plus click and an informational question. Save the anonymized baseline by route. A denied action has no effect timestamp. See LAT-01–03.

### Session 2 — Finish speech promptly and cancel reliably

1. Give every listening session a unique ID. Distinguish starting, listening, finishing, committed and cancelled. Tag recognizer callbacks, delayed tasks, manual submissions, approval continuations and the active run. Ignore stale IDs after every suspension and immediately before changing state or dispatching input.
2. On key-up or Stop & Run, stop recording and end audio immediately. Accept an already-buffered final or the first final callback without paying a fixed delay. Start with a 250 ms maximum grace period for ordinary partials, tune from observed final-word accuracy, and allow a bounded longer wait for unstable endings. With no trustworthy final, offer the transcript for review. Never execute a truncated correction or a consequential action on timeout.
3. Handle a final before release, release during permission startup, recognizer failure, duplicate stops, and a new press while finishing. Only the user's release or stop commits a voice command. Typed submission supersedes voice. Cancellation clears pending proposals, speech and approvals.
4. Fix hazards before allowing overlapping work. Today `run` clears shared step arrays and cancels the old task, while older awaits can return and write by index. Several sleeps swallow cancellation. Guard writes by run and step ID, check between click, typing and Return, and release any key or button already held. A dispatched OS action may still finish. Observe its result without replaying it.

**UI exit.** The last word survives rapid release in both voice modes. A new command cannot inherit the old transcript, approval, click, completion or speech. See LAT-04–07.

### Session 3 — Route simple finished commands locally

Add a small, conservative whole-command matcher ahead of provider construction. Return an existing [PlannedStep](Sources/AutoMacCore/Models/AgentModels.swift#L103) or decline. Share the existing shortcut execution, confirmation, history and completion logic. Keep the single execution loop. Candidate extraction is useful for suggestions but a substring match alone is insufficient authority to act.

- First support exact app focus/open and a short list of explicit aliases mapped to unique bundle identities. Reuse running processes. For cold launches, resolve the intended application precisely and measure native launch versus the current `open -a`. Defer missing API key errors until a model is actually needed.
- Add unambiguous HTTP(S) navigation and supported direct site searches after full input. Build query parameters safely, including literal `&`, `+`, Unicode and fragments. Reject ambiguous hosts, unsupported schemes, questions, negations, dictation, uncertain modifiers and unmatched tails. Fall back to the existing planner or direct provider with the complete instruction when appropriate. Ask for clarification on unresolved conflicts.
- Carry the explicit browser identity through execution and verification. [MacActionExecutor](Sources/AutoMacCore/Services/MacActionExecutor.swift#L92) currently routes searches through the default handler. Focusing Safari first does not make it the default. Test with Chrome as default. Do not collapse requests that specify a profile, private window, particular tab or in-page search into ordinary URL opens.
- Verify exact foreground app and usable intended window locally. An already-satisfied target is a verified no-op. For navigation, check expected destination and page state when observable. If that requires images, use the existing verification path until session 6. Opening a URL successfully does not prove results loaded. Keep confirmation settings and shell restrictions on every route.
- For a supported compound instruction after commit, dispatch the certain first step and plan only the unresolved work. Supply the full original goal, constraints and verified progress. Do not split arbitrary text at “and”. When the remainder could change the first step, plan the whole goal first.

**UI exit.** “Open Safari” works with no model key and no capture. “Search YouTube for lo-fi” opens once. “How do I open Safari?” produces no launch. See LAT-08–12.

### Session 4 — Prepare during speech without changing the desktop

Consume partial transcript revisions inside the active listening session. Reuse the local matcher in prefix mode. Resolve aliases, running apps, default browser and intended search templates locally. Cache static hardware and installed app data with invalidation on changes and a refresh on misses. Refresh volatile window, display and app state at commit. Keep partials out of OpenRouter, recent goals, screenshots and speech output. Preserve the current system speech-recognition policy, which requests on-device recognition when supported.

For the trial, consider a prefix stable when the same complete verb and unique app remain across two distinct recognition updates for at least 200 ms. Later words can extend it. A changed target, negation, quoted command, question, condition, unsupported qualifier or uncertainty invalidates it immediately. Do not treat elapsed time alone as confidence. Show a quiet “Preparing Safari” hint while listening. In a diagnostic trial, count what would have fired and compare it with the final intent without actually switching.

**UI exit.** The hint changes or disappears when the user revises the command. No desktop change or speculative model request occurs. Inspect false matches and coverage before enabling session 5. See LAT-13–15.

### Session 5 — Let one reversible action start early

Offer an opt-in “Focus browser while speaking” trial. Preparation remains available when it is off. Allow only a positive, stable, explicit focus/open request for a named browser already running with one eligible visible window. Skip hidden or minimized windows, conflicting windows, uncertain workspace transitions and unavailable identity or user-interaction signals. Respect Confirm Every Action by preparing only. Do not use the broad `isPotentiallyDestructive` flag to allow early execution. It also returns false for closing tabs and editing the clipboard.

| Event | Required behavior |
|---|---|
| Eligible prefix | Remember original app, process, window, target window and interaction state **before** the switch. Recheck eligibility immediately before dispatch. Keep listening. Show “Safari focused · Listening”. No success speech. |
| Same prefix repeats | Keep one pending or completed action per session. Never call `run(goal:)` for each revision. Do not key deduplication on newly generated plan UUIDs. |
| Final instruction agrees | Join any in-flight focus request, verify exact state, consume the matching step once, refresh context and execute the remainder. If already foreground, do nothing. |
| Correction or recognizer rewrite | Invalidate the pending action, discard stale context and block any second speculative switch. A clear replacement at commit goes directly to the correct target. If the corrected action depends on “this”, use the preserved original reference or ask. |
| Cancel, unrelated final goal, or late activation | Restore the prior window only if the app changed focus, its exact target is still active, the original window still exists and there was no intervening user interaction. Observe an already-issued activation for a bounded interval. Never close a tab, quit an app or send Undo as compensation. |
| User took control or ownership is uncertain | Leave focus alone. Pause dependent input and clarify if needed. Report a failed restore quietly. Do not fight a manual switch. |

Use the activation observer in [TargetAppTracker](Sources/AutoMacCore/Services/TargetAppTracker.swift#L18) plus exact window checks. Its normal resolver permits substring and foreground fallbacks and activation of all windows. Those are unsuitable for speculative focus. Track manual activity without recording input contents. If reliable detection would need new permissions, keep preparation only pending a separate decision.

**UI exit.** With Safari running, say “Open Safari and search YouTube for jazz”, then repeat with “actually Chrome” and with cancellation. Confirm one early focus at most, one final search in the correct browser, no abandoned navigation and no duplicate Done. See LAT-16–21.

### Session 6 — Replace blanket waits with evidence

The [shortcut expansion](SHORTCUTS.md) implements 6A–6E for local links, apps, folders, Settings and searches. See the [measurement record](TRACKER.md#shortcut-expansion) for scope and limitations. The broader visual, typing and tab checks below remain separate.

- Introduce action-specific checks with immediate observation, bounded event waits, and a timed fallback for unsupported apps. Subscribe before dispatch to avoid missing fast changes. Focus needs the correct app/window, typing needs the expected editable field, navigation needs the intended URL or page evidence, and a tab close needs removal of the intended tab in the original window. Use AX or browser evidence only when available. Treat generic pixel change as a hint.
- Separate readiness for the next step from proof of completion. Never type just because a browser is frontmost. Respect user-configured pacing with a fixed-delay compatibility option. Do not stack another settle delay on explicit waits. Represent “already done” as progress without an input event. Make the ring asynchronous and keep the existing click-through overlay.
- Return distinct outcomes for verified success, proven no effect and unknown. Today missing captures can leave executor success intact, and a verifier HTTP failure can accept unrelated screen change. If verification is enabled, escalate uncertain outcomes to a fresh observation or semantic check. Only repeat when no effect is proven and repeat is safe. Never replay a close, send, submit, note creation or similar effect on a timeout. Honor explicit verification-off behavior without displaying a false verified badge.
- Add a lightweight clean frame plus relevant window metadata for before/after comparisons. Skip OCR, overlays and deep AX when the verifier only reads clean images and identity. Avoid a before frame altogether when a native proof suffices. Preserve visual fallback when no reliable native proof exists.

**UI exit.** Fast transitions advance immediately. Slow pages wait until usable. A delayed close affects only one disposable tab even with a verifier outage. See LAT-22–25.

### Session 7 — Reduce the cost of visual work

Split frame acquisition, evidence and target enrichment. Overlap independent OCR and AX work on the same display and observation, keeping AppKit access on the main actor. Bound AX traversal time and avoid per-node work after cancellation. Reuse an immediately preceding verification frame only if the same run, app, window, display geometry and content are still valid. Re-rank targets for the next instruction. Recapture after input, scrolling, navigation, layout changes or uncertain freshness. Never click stale coordinates.

Reuse a single JPEG when there are no overlays. Defer clean encoding when neither zoom nor verification needs it. Evaluate faster OCR on large labels with accurate fallback for dense or low-confidence screens. Compare Jev's current second pass against skipping refinement only for large, isolated, well-supported targets. Retain refinement for small, ambiguous or adjacent controls. Measure click accuracy and request counts together. Test batched Unicode entry only in known editable fields, preserving selection, emoji and Return semantics. Avoid clipboard replacement.

**UI exit.** Search and click through a test page with a modal, a small target and a moving result. Fewer redundant calls and captures, no lost text or accuracy regression. See LAT-26–28.

### Session 8 — Bound remote delays and tune feedback

Keep the shared [HTTP client](Sources/AutoMacCore/Decision/DecisionProvider.swift#L29). Its current request timeout is 22 seconds, resource timeout 32 seconds, with one eligible retry after 400 ms. These are transport settings, not an interaction budget. Measure time to first byte and full response by role. Set separate planner, decision, refinement and verification deadlines from observed tails. Include retries in one remaining budget. Cancel late work and ignore its response. Fall back once from a slow planner to the existing decision route when safe. If the decision itself times out, stop with an actionable error. A verifier timeout means unknown.

Compare shortened planner context and fewer irrelevant choices against the same prompts and screen fixtures. Preserve named targets, machine context, safety constraints and prior verification failures. For complex goals that clearly need visual grounding, trial a local clean capture concurrently with planning **after commit** and discard it if stale. Count wasted captures. Avoid racing paid models by default. Resolve credentials once per run when needed. Keep the selected provider and model unchanged unless comparisons justify a separate decision.

Use fresh local state for supported questions. Retain the existing “Done.” cache. If cold speech dominates perceived completion, measure native playback or optional prefetch of the fixed phrase only. Do not speak a prediction or delay action dispatch for audio.

**UI exit.** Simulated slow or failed services produce bounded, understandable outcomes. Normal questions still receive answers and ordinary actions produce a single “Done.” See LAT-29–31.

## 4. Release and decision gates

- Start with the measurement baseline and existing behavior as control. Add routing, adaptive waiting and early focus as independently reversible experiments. Compare one change at a time. Keep a way to return to committed-only execution immediately.
- Use the fakes in [AgentOrchestratorTests.swift](Tests/AutoMacTests/AgentOrchestratorTests.swift) and the mock HTTP tests in [DecisionProviderTests.swift](Tests/AutoMacTests/DecisionProviderTests.swift). Add a controllable clock, scripted transcript revisions, fake focus events and counted captures. Assert ordering and counts without wall-clock sleeps. Distinguish a proven failed close from lost verification in the existing retry tests.
- Run the full Swift suite, rebuild the signed app and complete the mapped [UI scenarios](UI_TEST_SCENARIOS_SPEC.md) each session. Record results, timing distributions and failures in the tracker. Roll back a route if it triggers unintended actions or degrades correctness. Keep speculation off if its eligible coverage or lead time is too small to justify interruptions.
- **Decisions for the behavior spec.** Recommended starting points are opt-in focus of an existing named browser only, guarded restoration on correction or cancellation, local preparation only before commit, and review of incomplete speech when recognition times out. Early cold launch, partial cloud planning, new permissions and a change to existing pacing preferences require separate decisions. These recommendations are not approved defaults.
