# Responsive Mac commands

@id: LOW_LATENCY
@status: review
@delivery: implemented
@priority: high
@depends: []
@source_files:
- Sources/AutoMac/AppController.swift
- Sources/AutoMac/Views/FloatingHUDView.swift
- Sources/AutoMac/Views/SettingsView.swift
- Sources/AutoMacCore/Orchestration/AgentOrchestrator.swift
- Sources/AutoMacCore/Orchestration/SettingsStore.swift
- Sources/AutoMacCore/Services/CommandTiming.swift
- Sources/AutoMacCore/Services/VoiceRecognitionService.swift
- Sources/AutoMacCore/Services/BrowserPreparation.swift
- Sources/AutoMacCore/Services/MacActionExecutor.swift
- Sources/AutoMacCore/Services/TargetAppTracker.swift
- Sources/AutoMacCore/Services/MacSystemContextCollector.swift
- Sources/AutoMacCore/Services/ScreenCaptureService.swift
- Sources/AutoMacCore/Services/SpeechFeedbackService.swift
- Sources/AutoMacCore/Decision/LocalCommand.swift
- Sources/AutoMacCore/Decision/DecisionProvider.swift
- Sources/AutoMacCore/Decision/OpenRouterDecisionProvider.swift
- Sources/AutoMacCore/Models/MacShortcut.swift
- Sources/AutoMacCore/Services/CompletionSummaryService.swift
- Sources/AutoMacCore/Decision/CandidateActionPlanner.swift
- Sources/AutoMac/FloatingHUDController.swift
- Sources/AutoMacCore/Services/AccessibilityInspector.swift
- Sources/AutoMacCore/Services/DestinationEvidence.swift
- Sources/AutoMacCore/Services/ActionVerificationService.swift
- Sources/AutoMacCore/Decision/ShortcutCatalog.swift
- Sources/AutoMacCore/Decision/TaskPlannerService.swift
- Sources/AutoMacCore/Decision/CommandRouting.swift
- Sources/AutoMacCore/Services/YouTubePlayback.swift

## Overview

The user approved sessions 1–5 and the [shortcut expansion 6A–6E](../SHORTCUTS.md) of the [latency plan](../LATENCY_PLAN.md) on 15 December 2026. Follow its recommended trial settings. The user can inspect timing, finish a command once, run exact commands locally, and optionally bring a named browser forward while talking.

## Goals

Reduce time to the first correct visible effect. Preserve corrections, explicit approval and the user's control of focus. Measure against the proposed targets in the plan without treating them as observed performance.

## App-wide routing strategy

The user established this design direction for all AutoMac commands. The [tracker](../TRACKER.md#app-wide-routing) records implementation and validation coverage. Apply the order independently to each step, including target resolution, execution, verification and feedback.

1. **Use native macOS capabilities first.** Resolve the complete request and target from local state, including a still-valid prior target for follow-ups. Prefer a deterministic API, Accessibility action, workspace operation or supported shortcut. If the desired state is already proven, finish without input. Answer locally observable questions from fresh state. Skip model setup and screenshots when native evidence suffices.
2. **Use a fast decision model for a bounded choice.** When local rules cannot select a target or action, give the decision model only the relevant candidates and necessary evidence. Examples include choosing a visible search result and assessing an uncertain page. Validate the selection and carry out the action natively. A missing exact phrase alone does not justify an LLM call.
3. **Use a general LLM only for the unresolved work that requires it.** Examples include decomposing a complex request, interpreting language beyond the available choices or summarizing a document. Skip a decision call when it cannot supply the needed output. Reapply native routing to each resulting step. Do not rerun confirmed work or use a generative model for routine “Done.” feedback.

A missing capability, an ambiguous target and an unconfirmed effect require different responses. A model can help choose among viable actions. It cannot supply missing permissions, invent an absent target, override a denial or justify replaying an action with unknown effect. Preserve user settings, target constraints, cancellation and approval at every stage. Measure time to first correct effect, requests by role, captures, wrong targets and duplicate effects. Distinguish a native action selected by a model from an entirely local command.

For example, “pause it” after YouTube playback refers to the same video when its identity is still established. Check the player state before issuing a pause. An unrelated Music action, a blind toggle and a change in screen pixels do not establish that the requested video paused. The user allows bringing the verified Firefox window forward if its player is inaccessible in the background.

## Non-goals

No early launch, navigation, remote planning or typing. No new permission requirements. Adaptive waiting applies to local destinations only. Broader visual workflow and provider tuning remain separate.

## Requirements

### Inspect one command from input through feedback
@req: LOW_LATENCY.timing

**Accepts** a typed, push-to-talk or toggle invocation. **Returns** a bounded in-memory timing history accessible from the HUD, with route, milestones, stage durations, requests, bytes, captures, retries, approval wait, result and available playback and effect evidence. Use signed offsets for early events. Keep timing data free of command and screen contents.
**Errors** Missing evidence remains unknown. Denial or cancellation never fabricates an effect.

### Commit once
@req: LOW_LATENCY.commit

Speech authorization and recognition callbacks must accept delivery off the main thread. Share the authorization bridge with setup and Settings. Resume startup on the main actor, recheck the current session before starting audio and treat denied or restricted access as a failed start.

**Accepts** partial and final recognition, release, stop, cancel and replacement. **Returns** one final goal only after release or Stop & Run, immediately when the final is available. End audio at release and allow 250 ms for ordinary finalization or a bounded extension for unstable endings. A newer invocation owns the HUD, approval, action and speech.
**Errors** On timeout, offer uncertain text for review. Silence, failed startup, cancellation and stale callbacks execute nothing. Release already held keys and buttons, then stop further input.

### Route exact finished commands
@req: LOW_LATENCY.local

**Accepts** complete positive commands for unique installed applications, HTTP(S) addresses and supported site searches, including explicit browsers and a supported next visual step. **Returns** one approved, correctly targeted action per step. Confirm foreground app and usable window locally without requiring a model key or screenshot. Preserve named browser, search text, verified progress and full goal constraints for remaining work. Keep existing confirmation, shell, history and feedback policies.
**Errors** Ambiguous or incomplete commands require clarification or normal planning without a guessed first step. Never silently downgrade private or profile requirements. A failed launch or inconclusive destination check cannot justify a duplicate navigation or verified success.

### Prepare privately
@req: LOW_LATENCY.prepare

**Accepts** revisions during an active voice session. **Returns** a local hint for recognized targets and counts stable predictions separately from actual actions. Require two distinct updates with the same complete intent spanning at least 200 ms for early eligibility. Refresh volatile context at commit.
**Errors** Changed, negated, quoted, conditional and uncertain prefixes invalidate the guess. No history, model calls, screenshots or feedback speech from guesses.

### Trial early browser focus
@req: LOW_LATENCY.focus

**Accepts** opt-in and a stable explicit request for a named running browser with one eligible visible window and reliable focus and interaction evidence. **Returns** at most one early activation, ongoing listening and reconciliation at commit. Approval-every-time disables activation. A matching final goal consumes the observed focus once.
**Errors** Skip ineligible windows. On cancellation or unrelated correction, restore the original window only while AutoMac still owns the change and the user has not intervened. A clear replacement goes to the corrected target at commit. Observe late activation briefly. With unclear ownership or references, avoid switching or dependent input and request clarification.

## Constraints and examples

- LAT-01–03. Approve after a pause to see the approval interval. Deny to see no dispatch.
- LAT-04–07. A final arriving before release waits for release. An unfinished “actually” remains editable. Cancel mid-text to prevent Return.
- LAT-08–12. “Open Safari” with no key focuses Safari. “How do I open Safari?” never launches it. “Search YouTube for C++ & café” preserves the query. Private browsing never falls back to an ordinary URL.
- LAT-13–15. “Open Sa … Safari … actually Chrome” revises the hint without a model call.
- LAT-16–21. “Open Safari and search YouTube for jazz” can focus Safari early and search once after release. “Actually Chrome” redirects at commit. Cancel after a manual switch leaves the user's chosen window alone.

## Acceptance criteria

The positive and negative checks in [LAT-01–21](../UI_TEST_SCENARIOS_SPEC.md) pass. Report automated, simulated and live measurements separately. Do not enable the trial by default.

## Open questions

None for sessions 1–5, 6A–6E or the routing and Firefox follow-up requirements below. The later experiments in the plan are excluded.

## Validation details for sessions 1–5

The local-routing control provides the original planner route for comparisons. Keep the planner and popup regression on that control. Test local routing separately with the default browser different from the named browser. When a search is followed by a supported visual step, keep that step within the chosen browser and refuse duplicate navigation. An explicitly named app with terminal sentence punctuation still resolves as an app. Preserve punctuation in literal queries. Reuse installed app names for candidate selection, including Utilities. The HUD shows up to 100 recent timing records and aggregates by route. A stop gesture in AutoMac itself may be excluded from the aggregate interaction count only when it is the sole matching event. Always defer when focus ownership is unclear. No new permissions.

## HUD and evidence refinements

Show setup guidance when a command needs the missing service. Listening and local app commands must not repeatedly read credentials to redraw the HUD. Keep timing details, approval buttons, and review text visible as content changes. Show the action once in the approval card. Distinguish a local verified no-op from an early switch. Show prediction coverage and the count of correct early effects in the in-memory history. A search URL alone is navigation evidence. Confirm readiness separately before claiming search results. A typed replacement cannot inherit an ambiguous focus change.

The plan’s “actually Chrome … search for trains” example uses AutoMac's existing Google web search shortcut for an unqualified search. An explicit named browser remains authoritative. “Open the browser” resolves the current default only at commit. If a browser target is unresolved, ask instead of selecting an alternative. A search requires a loaded document with matching query evidence or semantic verification. When no proof is available, report uncertainty. Trial switching is restricted to an eligible original and target window, with no observed intervening input.

Use a deterministic, zero-network control with identical mock execution to check routing overhead. Separately measure confirmed foreground no-ops only when the selected app is already active. These checks cannot establish microphone or cloud latency.

Before each native input sequence, verify its intended process is still current. If focus moves during typing, stop before any remaining characters or Return. Do not launch a queued process for an already cancelled run. An OS request already sent may finish. A recognized early browser target must still match the committed action before the trial records a correct effect.

## Approved shortcut expansion · sessions 6A–6E

The [shortcut audit](../SHORTCUTS.md) defines the selected vocabulary. The following requirements apply to completed commands with local routing enabled. Retain confirmation, cancellation, correction, explicit constraints and early-focus eligibility. Never execute a guessed prefix. Keep only fixed route labels and measurements in timing history. Preserve the control route when local routing is disabled.

### 6A · Destination evidence
@req: LOW_LATENCY.destination

**Accepts** a local navigation and the intended browser. **Returns** an immediate native check after dispatch, followed by bounded cancellable observation when needed. Default to adaptive pacing and offer fixed pacing using the configured delay. Avoid pre-dispatch screenshots, OCR and model setup on local navigation. Bind checks to the current window and browser. Compare HTTP(S) hosts and schemes case-insensitively, normalize default ports and empty roots, preserve other path, port, fragment and query semantics. Allow reordering distinct search parameters, extracting the correct site key or Maps path value. Require a loaded matching document and usable title or fresh semantic evidence. Search readiness requires query evidence. With ambiguous native evidence a single clean final frame may be used for semantic verification with the configured provider. Skip this when unavailable.
**Errors** A stale title, wrong origin, login wall, loading state, focus loss, generic pixel change or missing proof cannot advance a dependent click or give a verified badge. Never repeat dispatch. On uncertainty say “I couldn’t confirm the page loaded.” Keep the reason in the step. Verification off leaves a single dispatch unverified and still requires readiness before dependent input.

### 6B · Apps and discoverability
@req: LOW_LATENCY.catalog

**Accepts** exact running or installed names, explicit aliases such as Whats App and VS Code and app qualifiers. **Returns** one unique app or a clarification for an unavailable alias or collision. Include user Applications and refresh on directory changes. No fuzzy matching. Offer a searchable “What can I say?” list in Settings with current availability, examples, aliases and local versus planner routes. Share names with parsing and planning.
**Errors** Never activate from browsing help, a partial alias, a missing alias or ambiguous identity. Resolve app versus site collisions with an explicit qualifier.

### 6C · Finder locations
@req: LOW_LATENCY.folder

**Accepts** Home, Applications, Downloads, Documents or Desktop with an exact open or show-in-Finder command. **Returns** one native open of the existing directory or an already-visible result. Check the focused Finder document against the canonical requested directory when verifying. Record a folder route.
**Errors** No guessed paths, files, partial compound commands or blind retries. Missing or wrong Finder evidence cannot count as confirmation.

### 6D · System Settings
@req: LOW_LATENCY.pane

**Accepts** an explicit request to open a supported Settings pane. **Returns** one specific deep link with a distinct pane route and verification against the active pane when enabled. Only navigate. Keep Accessibility and Screen Recording permission destinations explicit.
**Errors** Unsupported pane names require review. Do not substitute General, change settings or accept an unrelated pane title.

### 6E · Site commands
@req: LOW_LATENCY.sites

**Accepts** named homepages and searches for Google, YouTube, GitHub, Reddit, Wikipedia, Google Maps, Amazon, Stack Overflow, LinkedIn and X/Twitter with catalog aliases. **Returns** the correct site and query for “Search SITE for QUERY”, “Find QUERY on SITE” and “Search for QUERY on SITE”. Preserve a browser prefix or suffix. Handle named sites before generic Google searches. Preserve quoted literal text, Unicode and reserved characters. Keep supported visual continuations gated on readiness.
**Errors** Do not silently substitute Google for an explicit unsupported site or change browsers. Conflicting browser qualifiers, restricted contexts and uncertain suffixes require review or safe fallback. Gmail account selection and AI prompt submission are excluded from local search. No implicit Gmail search from Mail.

### Acceptance and validation

Run [SC-01–13](../UI_TEST_SCENARIOS_SPEC.md) with separate labels for automated, simulated and live evidence. Include negative fixtures for missing or duplicate targets, disabled verification, cancellation and denials. Report any live cases still outstanding. The old negative test for an unambiguous trailing “in Safari” now becomes a positive browser selection test. Conflicting qualifiers remain negative.

### Verification and discovery safeguards

Use an observation budget of 1.25 seconds with checks about 80 ms apart when evidence is pending. Bound individual Accessibility searches too. Prefer the loaded web area's identity and title. A changed window, contradictory document, user input or lost focus invalidates the observation. Use one clean image of the active browser window for semantic fallback and require strong affirmative evidence (at least 0.85). Recheck ownership after capture and after verification. A custom fixed pause precedes observation. A completed local action needs no further model setup unless visual work remains. A Settings link must preserve the x-apple.systempreferences scheme. Check Accessibility permissions separately from the identically named general Accessibility page. Show human-readable pane names in confirmation.

For exact aliases, inspect the full spoken name before removing an optional “app” qualifier. Recheck availability when opening the shortcut list. Share planner examples and key spellings with the catalog. Cache compiled command patterns to reduce repeated parsing overhead. Keep explicit unsupported browser or site restrictions out of generic search text.

## Native-first routing delivery

### R1 · Select the least expensive capable route
@req: LOW_LATENCY.routing

**Accepts** a complete voice or typed command. **Returns** the existing deterministic shortcut when available. Answer exact open-app, foreground-app and macOS-version questions from the Mac. Send a bounded single visual instruction directly to the configured decision provider. Use the planner for unresolved multi-part or language-heavy goals and the answer model directly for explicit screen reading or summary requests. An unambiguous search, first-result selection and request to summarize it can reuse the existing local search and visual continuation, followed by a fresh answer. Resolve supported planned app and destination steps through native mechanisms too. Preserve explicit browser and provider choices, local routing off as the planner control, and the planner off setting. Show route and model-role counts in existing HUD diagnostics. Keep routine completion speech deterministic.
**Errors** When a bounded decision cannot be decoded before any action, allow one enabled planning fallback without looping. Never use fallback to bypass denials, a refusal, a missing permission or a cancelled run. A failed verification after input is not proof of no effect. Stop rather than repeat the action or switch to a different mechanism for the same effect. Never claim a failed answer as Done. Preserve the existing user-controlled settings and do not send data to another provider automatically.

### R2 · Pause the intended Firefox YouTube video
@req: LOW_LATENCY.player

**Accepts** an exact committed pause or resume request for YouTube in Firefox, or a follow-up such as “pause it” referring to that player. **Returns** native control through macOS Accessibility. Remember the observed Firefox process, window and YouTube video in memory after a successful playback request. Recheck the identity and state immediately before acting. For a direct YouTube request a unique verified player may establish the target. A bare follow-up without remembered context requires an unambiguous current player. A user switching to another app does not erase the remembered video. Prefer the player button in the background. If unavailable before dispatch, the user permits raising only the verified Firefox window and reacquiring its controls. Honor confirmation before raising or pressing. Verify the requested state by observing the opposite button. An already satisfied command needs no input. Show the native media route and examples in the UI.
**Errors** No blind media toggle, Music or Spotify substitution, generic key injection, stale click or repeated press. Ambiguity, changed video, unavailable permission, user takeover or unconfirmed state must stop with a concise explanation. Keep video identity out of persisted settings and timing reports. Do not present an Apple Music candidate for video requests. No new permissions or extensions. Other players, inactive tab switching, seeking and global media-key support are separate work.

#### Firefox player discovery regression

For “Pause the YouTube video”, distinguish missing Accessibility permission, a missing Firefox window, an unverified or changed video, ambiguous targets, inaccessible playback controls, interruption and an unconfirmed press. Do not conflate all failures with a missing player. Resolve the selected document within each candidate window, allowing Firefox's own Accessibility representation and a bounded wait for its tree. A direct request may identify one verified player across multiple windows. Never rely on title alone, other tabs, untrusted page content or a conflicting URL. Preserve the remembered identity for follow-ups. Limit read-only development diagnostics to permission status, counts, roles, matching evidence flags, timings and player state. Never log page text, URLs or video IDs, request permissions, change focus or press a control during diagnosis.

### R3 · UI acceptance

Use RT-01–10 and YT-01–10 in the [UI test spec](../UI_TEST_SCENARIOS_SPEC.md). Exercise each increment through the HUD. Keep simulated outcomes distinct from real browser verification. The previous unverified close retry fixtures now require one attempted close and a stop.

### Routing refinements

Recognize exact system output volume requests locally, using a native operation that reads back the setting, and do not interpret a video or app-specific request as a system volume change. A request to find and play a video on an external site needs navigation and selection unless an existing local continuation covers it. Keep explicit app and browser identities through planned destinations. Refuse a contradictory or unavailable explicit browser instead of using the default handler. A disabled shell action stops the command. Keep the existing planner control testable with local routing disabled. Never use Music commands to satisfy a YouTube request.

Use the selected provider for single visual choices. The existing OpenRouter planner and screen answer service remain specific to OpenRouter. With other providers use the selected provider for screen questions. Accept a substantive spoken answer or terminal summary from that provider, rejecting empty replies, generic completion signals and echoes of the question. Only require a remote verifier where the configured route supports one. Do not accept a failed semantic verification as successful based on changed pixels. A request for a summary after a visual selection requires fresh post-selection evidence from the intended browser. Keep the player target scoped to the approved command and invalidate it on a new playback request or when the saved identity no longer matches. Defer ambiguous pause or resume phrases and never execute a negated command.
