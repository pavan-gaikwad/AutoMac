# AutoMac public release

16 December 2026 · Source release at https://github.com/pavan-gaikwad/AutoMac.

## Scope

Prepare a source-available release. Publish under AutoMac Community License 1.0 without requiring external legal review. Credit Pavan Gaikwad prominently. Require forks to identify their maintainer and support channel. Ask bug reporters to confirm they built from the official repository. The upstream maintainer alone develops and releases the official app. Accept bug reports and proposals through Issues, with Discussions for exploratory ideas. Disable pull requests and keep repository write access with the maintainer. Use private vulnerability reporting for sensitive issues.

## Decisions

- Copyright 2026 Pavan Gaikwad. Only individuals may install and use AutoMac for their own productivity, including paid work. No employer installation or organization-managed deployment, even for individual productivity. Prohibit selling copies, commercial integration, commercial redistribution, and offering AutoMac functionality as a product or service without separate written permission.
- Private edits require no publication. When sharing a modified version, publish the complete corresponding source under the same license, including build instructions and scripts. Preserve copyright and license notices. Make source easy to find from distributed binaries.
- Publicly distributed forks must have their own product name and logo. Allow factual attribution to AutoMac. Reserve AutoMac for official products. Prohibit AutoMac in derivative product names, including names with added words or version numbers. Apply this to public promotion and distributed builds. A default GitHub fork name alone, historical references and private builds require no renaming.
- Leave application behavior and build outputs unchanged in this documentation session.

## Release checks

1. Review the license, ownership, provenance, secrets and personal data before publishing. Exclude local build products, credentials and private signing material.
2. Verify the README, policy links and issue forms locally. On GitHub, verify issue creation and absence of PR creation from a visitor account. Verify private reporting before directing users there.
3. Test the policy against the examples in [UI scenarios](../UI_TEST_SCENARIOS_SPEC.md). Record evidence and outstanding checks in the [tracker](../TRACKER.md).
