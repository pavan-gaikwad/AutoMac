# First launch · AutoMac

Approved · 16 December 2026 · Implemented for v0.1.2

## Outcome

A new user can connect a personal OpenRouter key, choose models, grant four permissions, choose voice behavior and run “Open Calculator” without searching the menu bar. The setup window opens in front after launch. No introductory carousel. Show three labeled steps, Back and one clear primary action. Require a validated key, valid model selections, all four permissions and explicit voice choices to finish. Quit and resume remains available throughout. No partial setup bypass.

Use a native resizable window with a quiet sidebar, monochrome AutoMac mark, system type, system accent and inline feedback. Support dark mode, keyboard navigation, VoiceOver labels and state announcements, increased text size, reduced motion and scrolling at small window sizes. Distinguish statuses with words and symbols. Use contextual instructions and a real interactive first command, following [Apple’s onboarding guidance](https://developer.apple.com/design/human-interface-guidelines/onboarding).

## 1 · Connect OpenRouter

“AutoMac uses OpenRouter for AI requests. You pay OpenRouter for what you use.” Explain before connecting that cloud requests can send commands, app context and screenshots through OpenRouter to model providers. Explain that local actions with no cloud calls incur no model charge.

- Open [API Keys](https://openrouter.ai/settings/keys) in the default browser. Suggest a dedicated AutoMac key with a $5 monthly limit. This is a suggested spending ceiling, not a subscription, balance, enforced local limit or required payment. The user controls it in OpenRouter. Never require a management key. Return to the same screen with the secure field focused.
- “About $0.16 for 100 example tasks” with expandable assumptions below. Always tie the number to the recommended pair. Give separate links for managing limits and [adding credits](https://openrouter.ai/settings/credits). Do not imply a valid key guarantees funding.
- Secure field and “Verify and continue”. No automatic clipboard reading. A saved Keychain key takes precedence over OPENROUTER_API_KEY. Offer verification without revealing or duplicating either. Never display a saved secret. Send the candidate only as a bearer token to [GET /api/v1/key](https://openrouter.ai/docs/api/api-reference/api-keys/get-current-key) over HTTPS. No paid inference, screenshot, microphone or model calls for setup. Reject management keys. Never log secrets, request headers or response bodies.
- Disable duplicate submissions. Accept only a successful, well-formed current-key response matching the active attempt. Persist a new valid key in macOS Keychain before advancing. Clear temporary input on quit or success. Never replace a working key with a failed candidate. Cancel stale callbacks on editing, closing or changing steps. Recheck saved credentials when resuming unfinished setup.
- Distinguish unauthorized, expired, offline, throttled, unavailable, malformed response and Keychain failure. Explain recovery inline. “Connected” is separate from spending availability. Show the reported limit, cadence and remaining allowance if known. A null limit means no key limit, not unlimited funds. If exhausted, warn that paid calls may fail and offer Manage key and Recheck. A valid key satisfies the key step even without evidence of funds. No forced purchase.

### Ballpark in USD

Rates checked 16 December 2026 on OpenRouter. One **illustrative** task uses one [Gemini Decision 1](https://openrouter.ai/google/gemini-decision-1) call with 5,000 input tokens at $0.10 per million, plus one [Gemini 3.5 Flash Lite](https://openrouter.ai/google/gemini-3.5-flash-lite) call with 2,000 input and 200 billed output tokens at $0.30 and $2.50 per million respectively. Total $0.00050 + $0.00060 + $0.00050 = $0.00160 per example, or $0.16 per 100. This is arithmetic, not measured AutoMac usage. Screenshots, retries, planning, verification, long answers, different models and cloud speech can raise costs. Exclude credit purchase fees, taxes and tools. Review rates before shipping. Hide the estimate for changed selections unless recalculated. [Key limits and reset periods](https://openrouter.ai/docs/api/api-reference/api-keys/create-keys).

## 2 · Choose models

Show the validated key status without the secret. Prefill these two labeled menus for new users. No technical slugs in the default view.

| Picker | Default | What it does |
|---|---|---|
| Actions | Gemini Decision 1 · `google/gemini-decision-1` | Chooses the next action and checks its result using Decisions. |
| Planning and answers | Gemini 3.5 Flash Lite · `google/gemini-3.5-flash-lite` | Plans steps, drafts text, extracts content and answers questions. |

Use compatible choices from the respective Decisions and chat catalogs. Require image support for roles that read screenshots. Advanced settings offer independent planning, answer and extraction overrides. Inherited roles follow the main picker. Preserve explicit overrides until reset. Restore recommended clears overrides. Show effective roles and provider before continuing. No automatic paid probe or silent model substitution. Block unavailable or incompatible picks with a working alternative and retry. Catalog availability does not guarantee account access. Keep the same settings and labels after setup.

## 3 · Permissions and voice

Explain why each access is needed before a person initiates its request. No prompt storm. Show four rows with status and separate controls. Refresh on app activation, after each request, on Check again and immediately before finish. Do not assume opening Settings means access was granted.

| macOS permission | User-facing explanation |
|---|---|
| Accessibility | Click buttons, type and use shortcuts on your behalf. |
| Screen Recording | See the screen for visual tasks. Screenshots may go to the selected providers through OpenRouter. |
| Microphone | Hear commands in the listening mode you choose. |
| Speech Recognition | Turn speech into text. Apple may process audio when on-device recognition is unavailable. |

Use the existing PermissionManager with actionable statuses for granted, pending, denied, restricted and relaunch needed where distinguishable. Offer the matching System Settings pane after denial and “Check again” on return. Save nonsecret drafts before switching apps or relaunching. Explain when an administrator is needed. Block finish on any missing grant, show exactly what remains, allow quitting and resuming. Other app-specific Automation prompts remain contextual.

Require two unselected menus on this screen. Explain the selected mode inline. Offer hold shortcut (recommended), press to start/stop and always listening. Show the configured shortcut, normally Option–Space. Always listening starts only after Finish and must describe ambient microphone use and how to stop it. Offer built-in Mac speech (recommended), OpenRouter voice (response text leaves the Mac, possible extra cost) and silent replies. Map to existing voice mode, speech enabled and speech engine settings. Require explicit selections, not permission-based inference.

## Finish, resume and upgrades

- Before completion, gate hotkeys, HUD commands, target tracking, microphone startup, screen capture and spoken output. Do not let current always-listening defaults trigger prompts before setup. Preserve normal Settings and Quit access for recovery. Suspend setup if a system sheet is active. Never simulate a grant.
- Save nonsecret draft separately from active settings. On Finish recheck all gates, apply choices together and write a versioned completion flag last. Resume at the earliest incomplete step after a crash, key change or relaunch. Closing setup exits the unfinished app without background listening. Explicit Quit remains available.
- Preserve existing installations and custom configurations. Offer returning configured users a voluntary setup review with existing settings intact. Never silently migrate model or speech defaults. Completed users launch normally without a mandatory network check. If access is revoked later, explain how to repair it when relevant. Do not trap users in repeated onboarding.
- Replace the window with a brief first-command exercise, not a fourth gate. Point out the waveform menu. Show the chosen voice trigger and a user-initiated typed “Open Calculator” example using normal local routing. Never auto-execute. Confirm only an observed success. On failure show a retry and a menu bar fallback. Dismiss immediately if desired. No surprise paid test.

## Implementation sessions

1. End-to-end new-install setup with key verification, two model selectors, voice choices, four live grants, quit/resume and a first local command. Test fresh launch, restart, upgrade preservation and blocked states in a signed app.
2. Extend the working flow with independent model overrides, cost details and recovery refinements. Validate accessibility, live provider errors and a clean installation before release. Both sessions must pass their applicable [UI cases](../UI_TEST_SCENARIOS_SPEC.md#first-launch-onboarding). No public rollout before both sessions pass.

## Implementation details

- Deliver both sessions together in one local build. A stored setup draft always takes priority over legacy detection. Recognize a prior configured installation by a Keychain credential or persisted AutoMac preferences together with a usable environment credential. Environment-only fresh installs still verify. Completed launches avoid network and credential checks at startup.
- During required setup, menu bar recovery offers Resume, macOS privacy settings and Quit. After completion full Settings and Review Setup are available. Review pauses voice and commands, initializes from active settings and can be cancelled. An explicitly verified replacement key takes effect immediately, as stated next to the key field. Cancelling review discards uncommitted model and voice choices.
- Use public OpenRouter model metadata, intersect compatible providers with existing suggestions and any configured choices. Fetch on verification and retry. Do not attach the personal credential to catalog requests. Keep a key fingerprint only in memory for the final consistency check.
- The optional example uses local parsing and the native shortcut executor directly, with no provider fallback. Require Calculator to become active before reporting success.
- Align Settings with the setup role names. Leave the existing API key field blank and show only credential source. Disable blank saves, clear a successful replacement and offer explicit confirmed removal for a saved Keychain entry. Review Setup remains the guided path for a verified replacement.
- On the final button press, query the current key again without inference, then sample permissions immediately before committing. Reject changed or revoked keys, and keep setup recoverable if the network is unavailable. A saved draft or existing setup must not start a background request with an unverified environment credential on first launch.

## Speech permission callback recovery

macOS may deliver the speech authorization result on a background queue. The callback may only resume the waiting task with the authorization outcome. Refresh permission state on the main actor after the await, whether granted or denied. Share this behavior with Settings and voice startup. Never prompt again for a determined status. Preserve the existing key, setup draft and system grants on relaunch. A denial must keep Finish unavailable and offer System Settings.
