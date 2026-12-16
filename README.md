# AutoMac

**Created and maintained by [Pavan Gaikwad](https://github.com/pavan-gaikwad).**

Control your Mac by voice or text. Open apps, switch tabs and search the web with native macOS commands. For tasks that need visual context, AutoMac can use a vision model to interpret your screen.

## Install on Apple silicon

**[Download AutoMac 0.1.1 for macOS](https://github.com/pavan-gaikwad/AutoMac/releases/download/v0.1.1/AutoMac-0.1.1-arm64.dmg)** · [Release notes and SHA-256 checksum](https://github.com/pavan-gaikwad/AutoMac/releases/tag/v0.1.1)

The signed and notarized DMG requires macOS 14 Sonoma or later on Apple silicon. It does not run on Intel Macs.

1. Open the DMG, drag **AutoMac** into **Applications**, then eject the disk image.
2. Open AutoMac from Applications and click the waveform icon in the menu bar.
3. Follow the [permissions and model setup instructions](#first-time-permissions-setup). Try “Open Safari” to test a local command.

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

1. **Voice Input**: Press and hold your global hotkey (`⌥ Space` by default) to speak a command using Apple's native on-device `Speech` framework (or type directly in the floating HUD).
2. **Observe**: Captures your active display via `ScreenCaptureKit` (automatically excluding AutoMac's own floating HUD), inspects interactive macOS UI controls via Accessibility (`AXUIElement`), and overlays Set-of-Mark numbered badges (`[1]`, `[2]`, ...) onto an adaptively compressed JPEG compatible with every OpenRouter decision model.
3. **Decide**: Sends the screenshot and state to **OpenRouter's System One Decisions API (`POST /api/v1/decisions`)** with typed `noul`, `choice`, and (on TypeSafe Jev) `box` questions. Supports cycling across all multimodal `output_modalities=decisions` models (`~typesafe/jev-latest`, `google/gemini-decision-1`, `openai/gpt-6-luna-decisions`, `microsoft/microsoft-decision-1.1`, `cloudflare/clef-2`, `liquid/d1.3-ultra`, `baseten/bison-1`, `nace-ai/drex-max-v2`, `perplexity/pplx-decider-v1.3:free`, etc.) with live catalog fetching from `GET /api/v1/models?output_modalities=decisions&input_modalities=image`.
4. **Safety Gate**: Pauses for explicit Approve / Deny confirmation before potentially destructive actions (or every step if enabled in Settings).
5. **Act**: Executes native macOS actions via CoreGraphics (`CGEvent` clicks, drags, scrolling, Unicode typing, keyboard shortcuts), `NSWorkspace` / `open -a` app launching, `osascript` AppleScript, and optional `zsh` commands.

## Requirements for building from source

- macOS 14.0+ (Sonoma or newer)
- Swift 6 / Xcode command line tools
- An API key for **OpenRouter** (recommended, default) or a direct provider:
  - OpenRouter (`OPENROUTER_API_KEY` or stored in Keychain via Settings)
  - Google Gemini (`GEMINI_API_KEY`)
  - Anthropic Claude (`ANTHROPIC_API_KEY`)
  - OpenAI (`OPENAI_API_KEY`)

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

Click the AutoMac waveform icon in your macOS menu bar -> **Settings** -> **Permissions** and grant:

- **Accessibility** — required for `CGEvent` mouse and keyboard control
- **Screen Recording** — required for `ScreenCaptureKit` screenshots
- **Microphone** — required to capture voice commands
- **Speech Recognition** — required for native macOS speech-to-text

Then open the **Decision Model** tab in Settings, keep **OpenRouter** selected (or pick a direct provider), and save your `OPENROUTER_API_KEY` to the macOS Keychain. You can cycle through decision models at any time using the model menu / `↻` cycle button in the floating HUD or menu bar, or click **Retry with Next Model** after a run to compare speed and accuracy across models.
