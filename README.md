# AutoMac

**Created and maintained by [Pavan Gaikwad](https://github.com/pavan-gaikwad).**

Control your Mac by voice or text. Open apps, switch tabs and search the web with native macOS commands. For tasks that need visual context, AutoMac can use a vision model to interpret your screen.

[Visit the AutoMac website](https://pavan-gaikwad.github.io/AutoMac/) · [Download for Apple silicon](#install-on-apple-silicon)

[![Calendar simulation showing AutoMac opening Calendar, listing December 19 events and moving Design review to December 21](docs/media/automac-demo.gif)](docs/media/automac-demo.mp4?raw=true)

[Watch the 18-second Calendar simulation (MP4)](docs/media/automac-demo.mp4?raw=true)

## Install on Apple silicon

**[Download AutoMac 0.1.2 for macOS](https://github.com/pavan-gaikwad/AutoMac/releases/download/v0.1.2/AutoMac-0.1.2-arm64.dmg)** · [Release notes and SHA-256 checksum](https://github.com/pavan-gaikwad/AutoMac/releases/tag/v0.1.2)

The signed and notarized DMG requires macOS 14 Sonoma or later on Apple silicon. It does not run on Intel Macs.

1. Open the DMG, drag **AutoMac** into **Applications**, then eject the disk image.
2. Open AutoMac from Applications. New users will see a three-step setup window.
3. Follow the [setup instructions](#first-time-permissions-setup), then try “Open Calculator”.

Visual commands may send screenshots to your chosen provider. Check what's visible on screen before using them.

[Official source](https://github.com/pavan-gaikwad/AutoMac) · [Report a bug or request a feature](https://github.com/pavan-gaikwad/AutoMac/issues/new/choose) · [Discussions](https://github.com/pavan-gaikwad/AutoMac/discussions)

Independent forks are maintained separately. Please report problems with a modified build to its maintainer.

See [what to say and which commands run locally](SHORTCUTS.md) for example phrases and the full shortcut inventory.

## License and feedback

AutoMac is source-available under the [AutoMac Community License](LICENSE). Individuals can install and use it for their own productivity, including paid work. Employer deployments, resale and commercial integration require separate written permission.

Private changes can stay private. If you share a modified version, publish its complete source under the same license and preserve the notices. Give your fork its own name and logo before promoting it or distributing a modified build. “AutoMac Pro” is prohibited. “Based on AutoMac” is fine as attribution. A default GitHub fork name alone is fine too.

Pavan Gaikwad is the [sole maintainer](GOVERNANCE.md). [Report a bug or propose a change](CONTRIBUTING.md) through GitHub Issues. Pull requests and patches are not accepted. [Report security issues privately](SECURITY.md).

## How It Works

AutoMac handles supported commands locally. The [routing strategy](specs/low-latency-commands.md#app-wide-routing-strategy) prioritizes native macOS APIs, then fast decision models, with general LLMs reserved for tasks that require them. With local routing enabled, single visual commands such as “Click the blue button” skip planning. Multi-step or language-heavy tasks can use the planner. Screen summaries go directly to the configured answer path. The HUD stopwatch shows which models ran.

After playing a YouTube video in Firefox, try “Pause it” or “Resume it” from another app. AutoMac checks the same video and tries its Accessibility button in the background. If the button is hidden, AutoMac may raise the verified Firefox window. It stops if it cannot confirm the player or the change.

For tasks that need visual control, AutoMac uses the following loop.

1. **Voice Input**: Press and hold your global hotkey (`⌥ Space` by default) to speak a command using Apple’s Speech framework with on-device recognition when available (or type directly in the floating HUD).
2. **Observe**: Captures your active display via `ScreenCaptureKit` (automatically excluding AutoMac's own floating HUD), inspects interactive macOS UI controls via Accessibility (`AXUIElement`), and overlays Set-of-Mark numbered badges (`[1]`, `[2]`, ...) onto an adaptively compressed JPEG compatible with every OpenRouter decision model.
3. **Decide**: Sends the screenshot and state to **OpenRouter's System One Decisions API (`POST /api/v1/decisions`)** with typed `noul`, `choice`, and (on TypeSafe Jev) `box` questions. Supports cycling across all multimodal `output_modalities=decisions` models (`~typesafe/jev-latest`, `google/gemini-decision-1`, `openai/gpt-6-luna-decisions`, `microsoft/microsoft-decision-1.1`, `cloudflare/clef-2`, `liquid/d1.3-ultra`, `baseten/bison-1`, `nace-ai/drex-max-v2`, `perplexity/pplx-decider-v1.3:free`, etc.) with live catalog fetching from `GET /api/v1/models?output_modalities=decisions&input_modalities=image`.
4. **Safety Gate**: Pauses for explicit Approve / Deny confirmation before potentially destructive actions (or every step if enabled in Settings).
5. **Act**: Executes native macOS actions via CoreGraphics (`CGEvent` clicks, drags, scrolling, Unicode typing, keyboard shortcuts), `NSWorkspace` / `open -a` app launching, `osascript` AppleScript, and optional `zsh` commands.

## Requirements for building from source

- macOS 14.0+ (Sonoma or newer)
- Swift 6 / Xcode command line tools
- A personal OpenRouter API key for first launch. The build itself needs no credentials.

## Build from source

### 1. Build a proper `.app` bundle (Recommended)

Packaging as a signed `.app` bundle ensures macOS remembers Screen Recording, Accessibility, Microphone, and Speech Recognition permissions:

```bash
git clone https://github.com/pavan-gaikwad/AutoMac.git
cd AutoMac
chmod +x scripts/build-app.sh
./scripts/build-app.sh
open build/AutoMac.app
```

### 2. Run unit tests

```bash
swift test
```

## First-Time Permissions Setup

1. **Connect OpenRouter.** Create a dedicated key in [OpenRouter Keys](https://openrouter.ai/settings/keys). Consider a $5 monthly key limit while you explore. This limits spending and does not add credits. Paste the key into AutoMac to verify it and save it in macOS Keychain. A saved key takes precedence over `OPENROUTER_API_KEY`.
2. **Choose models.** The defaults are Gemini Decision 1 for actions and Gemini 3.5 Flash Lite for planning, answers and text extraction. Expand Advanced model settings to override individual roles. The [cost example](specs/onboarding.md#ballpark-in-usd) illustrates how charges vary.
3. **Allow access and choose voice settings.** Enable Accessibility, Screen Recording, Microphone and Speech Recognition. Choose how AutoMac listens and whether replies use your Mac, OpenRouter or no speech. Cloud speech sends response text to OpenRouter and may incur extra charges.

You can quit and resume setup. After finishing, try **Open Calculator**. The example button uses local execution. Existing configured users can open **Review setup** from the menu bar. Review pauses commands and listening until you finish or cancel. Verifying a replacement key updates Keychain immediately.
