# AutoMac public release

16 December 2026 · Source release at https://github.com/pavan-gaikwad/AutoMac.

## Scope

Prepare a source-available release. Publish under AutoMac Community License 1.0 without requiring external legal review. Credit Pavan Gaikwad prominently. Require forks to identify their maintainer and support channel. Ask bug reporters to confirm they used the official DMG or built from the official repository. The upstream maintainer alone develops and releases the official app. Accept bug reports and proposals through Issues, with Discussions for exploratory ideas. Disable pull requests and keep repository write access with the maintainer. Use private vulnerability reporting for sensitive issues.

## Decisions

- Copyright 2026 Pavan Gaikwad. Only individuals may install and use AutoMac for their own productivity, including paid work. No employer installation or organization-managed deployment, even for individual productivity. Prohibit selling copies, commercial integration, commercial redistribution, and offering AutoMac functionality as a product or service without separate written permission.
- Private edits require no publication. When sharing a modified version, publish the complete corresponding source under the same license, including build instructions and scripts. Preserve copyright and license notices. Make source easy to find from distributed binaries.
- Publicly distributed forks must have their own product name and logo. Allow factual attribution to AutoMac. Reserve AutoMac for official products. Prohibit AutoMac in derivative product names, including names with added words or version numbers. Apply this to public promotion and distributed builds. A default GitHub fork name alone, historical references and private builds require no renaming.
- Leave application behavior and build outputs unchanged in this documentation session.

## Release checks

1. Review the license, ownership, provenance, secrets and personal data before publishing. Exclude local build products, credentials and private signing material.
2. Verify the README, policy links and issue forms locally. On GitHub, verify issue creation and absence of PR creation from a visitor account. Verify private reporting before directing users there.
3. Test the policy against the examples in [UI scenarios](../UI_TEST_SCENARIOS_SPEC.md). Record evidence and outstanding checks in the [tracker](../TRACKER.md).

## Apple silicon installer · v0.1.0

Publish AutoMac-0.1.0-arm64.dmg and its SHA-256 checksum on GitHub Releases for macOS 14 or later on Apple silicon. Build the release binary from clean tracked source in isolation. Preserve the local development app. Include the license and an Applications shortcut for drag installation. Keep the existing bundle identifier, version and permissions. Sign with the maintainer’s Developer ID Application identity, secure timestamp and hardened runtime with microphone and Apple Events permissions.

Submit the signed disk image to Apple. Require acceptance, a stapled ticket, valid signatures, image verification and Gatekeeper approval for the disk image and copied app before publishing. Never upload credentials, private keys, unapproved binaries or build caches to GitHub. Verify the public asset checksum and document installation, system permissions and provider setup in the README. Accept official DMG users in the bug form. No Intel download or changes to runtime behavior.

## App icon and installer · v0.1.1

Use the selected flat white A and cursor on black as the Finder icon for both local and distributed builds. Declare AutoMac.icns in Info.plist and copy the multi-resolution file into Contents/Resources before signing. Preserve the menu bar status symbols, bundle identifier and permissions. A missing icon must fail packaging.

Ship version 0.1.1 (build 2) as AutoMac-0.1.1-arm64.dmg with the same Apple silicon distribution and notarization checks as v0.1.0. Keep v0.1.0 available. Verify the embedded icon and update the README download and checksum links.

## Guided setup and speech fix · v0.1.2

Ship [onboarding](onboarding.md) and the shared speech authorization callback fix in build 3. Retain the signed Apple silicon distribution workflow, bundle identity, icon, macOS 14 minimum, license and permissions. Publish AutoMac-0.1.2-arm64.dmg and its SHA-256 checksum as the latest GitHub release. Retain prior releases. Verify the README download anonymously. Leave the installed development copy and its user data untouched.

## README demo

Show AutoMac commands and their results in a silent, captioned demo. Label simulated examples throughout playback. Limit the capture to the command panel and the relevant public example window. Exclude personal names, account details and unrelated windows. Link the inline GIF preview to the MP4 and keep installation instructions accessible without playback.

### Calendar example

Use a clearly labeled simulation for the Calendar preview to avoid reading or editing connected calendars. Open Calendar, show the December 19, 2026 schedule, then move Design review to December 21 at 10 AM. Keep the time and duration unchanged and leave other events in place. Use the existing AutoMac command bar as the visual reference.

## Launch page and sharing

Publish a static, responsive landing page from main /docs at https://pavan-gaikwad.github.io/AutoMac/ and link it from the repository only after verifying anonymous HTTPS access. Omit public site links when the inherited GitHub Pages domain fails to resolve. Show the monochrome icon, “Your Mac. Just ask.”, the approved Calendar simulation with playback controls, the signed release download, Apple silicon and macOS requirements, and the OpenRouter key requirement. Include practical command examples, setup, costs, permissions, cloud data sharing, license limits, source and feedback links. Use locally hosted assets without tracking or third-party scripts. Provide a matching 1280 × 640 social image and accessible text alternatives. Keep the application and installer unchanged.
