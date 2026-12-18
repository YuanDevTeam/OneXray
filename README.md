<p align="center">
  <img src="./assets/logo.png" width="96" alt="OneXray logo">
</p>

<h1 align="center">OneXray</h1>

<p align="center">
  An open-source Xray-core client for phones, tablets and desktops.
</p>

<p align="center">
  English · <a href="./readme/README.zh_CN.md">简体中文</a> · <a href="./readme/README.ru.md">Русский</a>
</p>

<p align="center"><strong>Download from the official stores</strong></p>

<p align="center">
  <a href="https://apps.apple.com/us/app/onexray/id6745748773"><img src="./readme/store-badges/en/app-store.svg" height="48" align="middle" alt="Download on the App Store"></a>&nbsp;
  <a href="https://play.google.com/store/apps/details?id=net.yuandev.onexray"><img src="./readme/store-badges/en/google-play.png" height="72" align="middle" alt="Get it on Google Play"></a>&nbsp;
  <a href="https://apps.microsoft.com/detail/9NJ0MVHW215D"><img src="./readme/store-badges/en/microsoft-store.svg" height="48" align="middle" alt="Get it from Microsoft Store"></a>
</p>

<p align="center">
  <a href="https://onexray.com/docs/">Documentation</a> · <a href="https://onexray.com/docs/install/">Installation</a> · <a href="https://onexray.com/docs/system-requirements/">System requirements</a>
</p>

<p align="center">
  <a href="https://github.com/YuanDevTeam/OneXray"><img src="https://img.shields.io/github/stars/YuanDevTeam/OneXray?style=social" alt="GitHub stars"></a>
  <a href="https://github.com/YuanDevTeam/OneXray/releases/latest"><img src="https://img.shields.io/github/v/release/YuanDevTeam/OneXray?display_name=tag&sort=semver" alt="Latest release"></a>
</p>

> [!IMPORTANT]
> **OneXray is a free, open-source client only.** OneXray does not provide VPN servers, sell subscriptions, or charge any fees.
>
> If you paid a third-party VPN service, website, or Telegram bot that asked you to install OneXray, **OneXray did not receive your payment and cannot issue refunds.** Please contact your VPN provider (or your bank/payment platform) for billing, cancellation, refund, or server issues.

[![OneXray running on Mac, iPad and iPhone](https://onexray.com/images/screenshots/devices-en.png?v=20261113)](https://onexray.com/images/screenshots/devices-en.png?v=20261113)

## Features

- iPhone, iPad, Mac, Android, Windows and Linux, with light/dark themes and five interface languages.
- Share links, Xray JSON, subscriptions, manual groups and server testing.
- Smart and Custom Routing, Raw JSON and complete provider configurations, including Remnawave.
- No accounts, advertising, analytics or tracking. [Privacy policy](https://onexray.com/docs/privacy/).

## Downloads

Use the official store buttons above. See the [system requirements](https://onexray.com/docs/system-requirements/) and [installation guide](https://onexray.com/docs/install/) for supported devices, standalone packages and updates.

- **Linux:** [DEB and ZIP](https://onexray.com/docs/install/#linux) · [Fedora ZIP](https://onexray.com/docs/install/#linux-zip-fedora) · [Arch Linux ZIP](https://onexray.com/docs/install/#linux-zip-arch).
- **OneXraySE for macOS:** [Homebrew](https://formulae.brew.sh/cask/onexrayse) · [System Extension setup](https://onexray.com/docs/install/#macos).
- **APK, IPA and Windows installers:** [Installation guide](https://onexray.com/docs/install/) · [All releases](https://github.com/YuanDevTeam/OneXray/releases).

## Documentation and support

[First connection](https://onexray.com/docs/getting-started/) · [Import servers](https://onexray.com/docs/servers/import/) · [Routing](https://onexray.com/docs/connect/smart-routing/) · [Routing data (GeoIP / GeoSite)](https://onexray.com/docs/advanced/geodata/) · [Configure with AI](https://onexray.com/docs/ai/) · [All documentation](https://onexray.com/docs/)

Need regional GeoIP/GeoSite categories beyond the built-in v2fly lists (such as community lists for Russia, Iran or China)? Add any third-party HTTPS `.dat` file in **Xray → Routing data** and reference it as `ext:<file>:<category>` in Custom Routing—see [Community regional lists](https://onexray.com/docs/advanced/geodata/#community-regional-lists) (note the 50 MB iOS Network Extension memory limit for large `.dat` files).

[Report a bug or request a feature](https://github.com/YuanDevTeam/OneXray/issues) with your App/Core versions and reproduction steps; remove credentials from configurations and logs. Join the [Telegram community](https://t.me/YuanDevTeam).

Contributions are welcome: [development setup](./readme/FIRST_RUN.md) · [build guide](./build_scripts/README.md) · [App contracts](./docs/README.md).

## License

[GPL-3.0](./LICENSE), with the [VPN Provider Exception](./LICENSE-EXCEPTION). The exception permits dedicated closed-source clients only for the provider's own VPN service, without general-purpose third-party configuration or subscription support, and requires visible in-app OneXray attribution and a project link. See the full exception for all conditions and third-party obligations.

Business inquiries only (no VPN subscriptions, billing, or refund support): [yuan@yuandev.net](mailto:yuan@yuandev.net).
