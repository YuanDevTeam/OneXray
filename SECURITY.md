# Security Policy

## Supported Versions

Security fixes are provided for the [latest release](https://github.com/YuanDevTeam/OneXray/releases/latest) of OneXray. Older releases are not backported.

## Reporting a Vulnerability

Please do **not** report undisclosed security vulnerabilities through public GitHub issues, discussions, or pull requests.

1. Use [GitHub Private Vulnerability Reporting](https://github.com/YuanDevTeam/OneXray/security/advisories/new) on `YuanDevTeam/OneXray` (preferred).
2. If you cannot use GitHub, email `yuan@yuandev.net`.

Please submit **one report per distinct vulnerability**, written in English, and include:

- Affected OneXray version (or commit SHA) and Xray-core version if relevant.
- Affected platform and package channel (iOS/iPadOS, Mac App Store, OneXraySE, Android, Windows EXE/ZIP, Windows MSIX, or Linux).
- Affected component or code path.
- Attacker prerequisites (for example: remote network attacker, malicious subscription/share link, local unprivileged app on the same device, LAN peer).
- A **minimal, reproducible Proof of Concept (PoC)** verified against an actual build, with exact steps and observed output.
- Concrete security impact describing which trust boundary is broken.

Remove any live server credentials, subscription URLs, API/automation tokens, and private keys before submitting logs or sample configurations.

### Upstream Core Vulnerabilities

OneXray bundles `Xray-core` via `libXray`. Vulnerabilities solely inside upstream `Xray-core` or `libXray` should be reported directly to those upstream projects. If the issue involves how OneXray compiles configurations or integrates with the core, report it here and note the upstream relationship.

## Threat Model and Out-of-Scope Issues

Reports are evaluated against OneXray's documented architecture and trust boundaries:

- **Already compromised device or user account:** OneXray is a local client application. Attackers who already have root/administrator privileges or full access to the same OS user account or app sandbox (including reading local preferences, tokens, or app data) are out of scope.
- **Unencrypted backups:** Connection backup files (`OneXray-backup.json`) are intentionally unencrypted and contain node credentials, subscription URLs, Age private keys, and HWIDs, as documented in the app and documentation. Protecting the chosen backup location is the user's responsibility.
- **Opt-in features used within documented boundaries:** Features that are disabled by default and carry explicit trust notices — such as LAN proxy sharing (with or without optional authentication), the desktop Local HTTP API (`127.0.0.1` with Bearer token), Android external broadcast automation (device token), Raw JSON configurations, or user-supplied subscriptions and GeoData sources — are only in scope when a report breaks their documented authorization, origin/host, or isolation guarantees.
- **Unverified or purely theoretical findings:** Missing hardening without a realistic exploit path, generic static-analysis warnings, or AI-generated checklists without a working PoC are out of scope.

## Triage and Disclosure

- Maintainers will review incoming reports, verify reproduction, assess actual impact, and determine severity.
- Collaborating in a temporary private fork is optional and decided by maintainers after a report is confirmed; please do not open unsolicited batch pull requests without target-platform verification.
- Public advisories and CVE requests are issued by maintainers only for verified vulnerabilities with concrete security impact.
- Please allow reasonable time to investigate and publish a fix before any public disclosure.
