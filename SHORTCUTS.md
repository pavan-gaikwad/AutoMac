# AutoMac shortcut guide and speed audit

15 December 2026 · [Roadmap](ROADMAP.md) · [Measurements](TRACKER.md) · [Validation scenarios](UI_TEST_SCENARIOS_SPEC.md#shortcut-expansion)

## What to say today

Open **Settings → Shortcuts** and search “What can I say?” for available apps, aliases and examples. With local routing enabled, these forms skip the planner. The HUD stopwatch shows local work and counts requests by role. The configured speech service may still use the network. **FAST** on a step means a native shortcut ran. A planner can choose one too, so FAST alone does not tell you whether you waited for a model.

| Goal | Say this | Current limits |
|---|---|---|
| Launch or focus an app | “Open WhatsApp”, “Switch to Notes”, “Bring up Terminal” | Use its exact installed name or an available alias like “Whats App” or “VS Code”. “Please”, “launch” and “focus” also work. |
| Choose a browser | “Open my browser”, “Open Chrome”, “Open Edge” | The default handler or an installed Safari, Chrome, Firefox, Arc, Brave or Edge. The three shortened names also accept Google Chrome, Brave Browser and Microsoft Edge. |
| Open a site | “Open youtube.com”, “Visit https://example.com”, “Open Safari and go to example.com” | Use a domain, HTTP(S) URL or supported name. Say “Open YouTube website” to distinguish an app with the same name. |
| Search the web | “Search for jazz”, “Search the web for jazz” | Unqualified searches go to Google. “Search for jazz on YouTube” targets YouTube. Quote a literal phrase to keep it together. |
| Search a site | “Search YouTube for jazz”, “Open Safari and search GitHub for Swift” | Also try “Find jazz on YouTube” and “Search YouTube for jazz in Safari”. Local sites include Google, YouTube, GitHub, Reddit, Wikipedia, Google Maps, Amazon, Stack Overflow, LinkedIn and X/Twitter. |
| Finder | “Open my Downloads folder”, “Show Documents in Finder” | Home, Desktop, Downloads, Documents and Applications. |
| System Settings | “Open Bluetooth settings”, “Go to Sound settings” | Opens the selected pane. For permission pages say “Open Accessibility permissions settings” or “Open Screen Recording settings”. |
| Mac status | “Which app is in front?”, “What apps are open?”, “What version of macOS am I running?” | Reads current Mac state without a screenshot or model request. |
| Volume | “Set system volume to 40 percent” | Sets system output from 0 to 100 and checks the result. Does not adjust an individual app. |
| Firefox YouTube | “Pause it”, “Pause the video”, “Pause YouTube in Firefox”, “Resume it” | Keep the video selected in its Firefox window. The window can be behind another app. |
| Continue from results | “Open Safari and search YouTube for jazz and play the first video” | Navigation skips planning. The subsequent click still needs visual targeting. |

App activation checks the foreground app and a visible window. Links use native evidence first. If that is inconclusive, AutoMac can send one clean active-window image for verification. To use fixed pacing, turn off “Skip the fixed pause” in Settings → Safety & Agent. Private windows, profiles and explicit tab constraints may require clarification. Do not remove a constraint to make a command faster.

## Firefox playback and focus

After a successful playback request, AutoMac keeps the Firefox window and video identity in memory. It tries the player button in the background first. If the control is hidden it may bring that verified window forward. It checks the requested state before and after pressing, so repeating “Pause it” keeps a paused video paused. A changed or unidentifiable video stops the command. AutoMac never sends a global media key or switches an inactive tab for this shortcut.

This requires Accessibility access and a YouTube watch page with a video ID. Firefox must expose the page identity and a recognizable English player button such as “Pause (k)” or “Play (k)”. If no player is remembered, show the video in Firefox or name YouTube explicitly with a single identifiable Firefox window.

## All 12 shortcut families

The [candidate planner](Sources/AutoMacCore/Decision/CandidateActionPlanner.swift), [shortcut definitions](Sources/AutoMacCore/Models/MacShortcut.swift) and [executor](Sources/AutoMacCore/Services/MacActionExecutor.swift) describe the following capabilities. The table lists planner actions. The local grammar also supports the dedicated Firefox player control and Mac status questions above. Other phrasing can require planning or visual decision-making.

| Family | Native action vocabulary |
|---|---|
| Open app | Launch or focus an app by name |
| Open URL | Open a website |
| Web search | Google query |
| Site search | Ten local sites above. Gmail, Perplexity and ChatGPT remain outside local search. URL builder aliases include YT, GH, Wiki, Maps, Mail and StackOverflow. |
| Browser tabs · 11 | New, close, reopen, next, previous, reload, back, forward, focus address bar, find, private window |
| Windows · 9 | Minimize, close window, new window, hide app, quit app, full screen, tile left, tile right, maximize |
| System · 9 | Volume up, down, set 0–100%, toggle mute, dark mode on, off, toggle, Spotlight, lock screen |
| Media · 3 | Music or Spotify play/pause, next track, previous track. The separate Firefox shortcut targets the video directly. |
| Settings | Wi-Fi, Bluetooth, Sound, Displays, Battery, Appearance, Privacy, Accessibility permission, Screen Recording permission, Keyboard, Notifications, Network and General. Unknown local panes request clarification. |
| Notes | Create an Apple Note with a title and body |
| Editing · 7 | Copy, paste, cut, undo, redo, select all, save |
| Finder folders | Home, Desktop, Downloads, Documents, Applications and paths supplied by the planner |

## Before 6A · Original audit

A read-only probe called the existing [LocalCommand parser](Sources/AutoMacCore/Decision/LocalCommand.swift) with this Mac’s actual app resolver and default URL handler. Firefox was the default. The sample deliberately includes phrasing gaps. It measures routing only and cannot estimate overall user success. No command was executed, screen captured or provider called.

| Sample | Correct local | Other results |
|---|---:|---|
| 12 app and browser requests | 8 | Four fell through. A miss alone cannot distinguish a missing installation from a missing alias. |
| 6 Finder requests | 0 | All fell through. |
| 6 Settings requests | 0 | All fell through, although opening System Settings itself matched as an app. |
| 13 site searches | 8 | Five fell through despite existing URL templates. |
| 12 alternate phrases | 4 | Seven fell through. One chose Google instead of YouTube. |
| **49 total** | **20** | **28 fallbacks, 1 wrong target** |

Six separate checks produced three review requests, one cancellation, one corrected Chrome target and one compound command handed to the normal workflow. Fallback says nothing about whether the later planner or vision step would succeed. The [UI scenarios](UI_TEST_SCENARIOS_SPEC.md#shortcut-expansion) preserve these samples.

### Where latency came from

- **Before dispatch.** An unmatched command can collect the system snapshot and wait for a planner, or go to visual decision-making. A locally recognized URL can also wait for a full [screen capture](Sources/AutoMacCore/Services/ScreenCaptureService.swift) before dispatch when verification is enabled. This includes Accessibility traversal, OCR, annotation and two JPEG encodings. Removing this work from the normal path should improve time to first action.
- **After dispatch.** The [executor](Sources/AutoMacCore/Services/MacActionExecutor.swift) already checks for a visible window in the intended app. The [orchestrator](Sources/AutoMacCore/Orchestration/AgentOrchestrator.swift) then normally sleeps 650 ms for navigation before checking the destination once. A positive custom delay below 550 ms still incurs 550 ms for visual shortcuts. This changes time to confirmation or the next step.
- **Parser cost.** Across eight warmed phrases the median per phrase ranged from 0.12 to 1.57 ms in a debug build. See [the timing table](TRACKER.md#shortcut-audit). Prioritize avoiding unnecessary stages over optimizing regular expressions. No end-to-end speedup was measured.

### Why the original warning could appear

The warning means AutoMac saw the intended browser come forward but could not confirm the destination with verification on. It stops to avoid opening the link twice. The specific failed run was unavailable. Three failure modes are visible in the code.

1. The focused window must expose an Accessibility document URL exactly equal to the requested URL and a usable title. On this Mac, Foundation treated https://example.com and https://example.com/ as unequal. Redirects, missing attributes and a still-loading title can also defeat the one-time check.
2. Search additionally needs the first URL query value in the title and an Accessibility web area reporting loaded. The Google Maps template puts the query in the path, so that native check cannot pass. Gmail uses a fragment and would have the same problem if promoted unchanged.
3. A second capture and [semantic verifier](Sources/AutoMacCore/Services/ActionVerificationService.swift) may recover. A changed screen alone cannot confirm the intended page. Missing frames, an unavailable verifier or a different foreground browser can leave the result unknown.

## Delivered in 6A–6E

These [session 6 changes](LATENCY_PLAN.md#session-6--replace-blanket-waits-with-evidence) raised correct local matches from 20 to 42 of the same 49 sample phrases. See the [validation record](TRACKER.md#shortcut-expansion). Early browser focus stays opt-in.

| Order | User-visible result | Acceptance check |
|---|---|---|
| 6A · Link verification | Fast pages finish as soon as evidence arrives. Slow pages get a bounded opportunity to load. Uncertain outcomes get a short explanation. | One dispatch, no fixed wait on immediate proof, no blind retry, no click on incomplete results. Test the same URL with a trailing slash, an unrelated redirect and delayed loading. |
| 6B · App names and discovery | “Open Whats App” resolves to WhatsApp. “Open VS Code” works when Visual Studio Code is installed. A searchable “What can I say?” list shows available local phrases and planner actions. | A unique installed target works with no key or capture. Missing or conflicting apps never cause a guessed launch. The list and parser use the same examples. |
| 6C · Finder | “Open my Downloads folder” and “Show Documents in Finder” go directly to the named directory. | Test all five named folders, already-open, unavailable and wrong-folder cases. Never open a guessed file or execute the first half of a compound request. |
| 6D · Settings | “Open Bluetooth settings” and “Go to Sound settings” open the named pane without changing preferences. | Verify the actual pane. An unsupported deep link or General landing page cannot count as success for Bluetooth. |
| 6E · Site names and search phrasing | “Open YouTube”, “Find jazz on YouTube”, “Search for jazz on YouTube” and “Search YouTube for jazz in Safari” preserve destination, query and browser. | Test explicit browser placement, encoded queries, aliases, app/site collisions, unsupported sites and signed-out pages. No silent Google substitution for an explicit site. |

### Verification limits

Opening a destination and proving that it loaded are separate steps. AutoMac checks immediately, then observes for up to about 1.25 seconds when evidence is pending. A confirmed folder requires the focused Finder location. A Settings window must identify the right pane. A browser must show the intended loaded document or provide strong visual evidence. Conflicting URLs, unrelated windows and loading states stop the run. On uncertainty AutoMac gives a short explanation and never repeats the local open request.

The existing [behavior spec](specs/low-latency-commands.md) describes the boundaries. App aliases require a matching installation. Account-specific Gmail searches and AI submissions remain outside local routing. An unrecognized request can still reach the normal planner or vision route.
