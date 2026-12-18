<p align="center">
  <img src="../assets/logo.png" width="96" alt="OneXray 图标">
</p>

<h1 align="center">OneXray</h1>

<p align="center">
  适用于手机、平板和桌面的开源 Xray-core 客户端。
</p>

<p align="center">
  <a href="../README.md">English</a> · 简体中文 · <a href="./README.ru.md">Русский</a>
</p>

<p align="center"><strong>从官方商店下载</strong></p>

<p align="center">
  <a href="https://apps.apple.com/us/app/onexray/id6745748773"><img src="./store-badges/zh/app-store.svg" height="48" align="middle" alt="从 App Store 下载"></a>&nbsp;
  <a href="https://play.google.com/store/apps/details?id=net.yuandev.onexray"><img src="./store-badges/zh/google-play.png" height="64" align="middle" alt="从 Google Play 下载"></a>&nbsp;
  <a href="https://apps.microsoft.com/detail/9NJ0MVHW215D"><img src="./store-badges/zh/microsoft-store.svg" height="48" align="middle" alt="从 Microsoft Store 下载"></a>
</p>

<p align="center">
  <a href="https://onexray.com/zh/docs/">使用文档</a> · <a href="https://onexray.com/zh/docs/install/">安装指南</a> · <a href="https://onexray.com/zh/docs/system-requirements/">系统要求</a>
</p>

<p align="center">
  <a href="https://github.com/YuanDevTeam/OneXray"><img src="https://img.shields.io/github/stars/YuanDevTeam/OneXray?style=social" alt="GitHub Star 数"></a>
  <a href="https://github.com/YuanDevTeam/OneXray/releases/latest"><img src="https://img.shields.io/github/v/release/YuanDevTeam/OneXray?display_name=tag&sort=semver" alt="最新版本"></a>
</p>

> [!IMPORTANT]
> **OneXray 仅是免费、开源的客户端。** OneXray 不提供 VPN 服务器，不出售任何订阅，也不收取任何费用。
>
> 如果你向第三方 VPN 服务商、网站或 Telegram 机器人付了款并按对方指引安装了 OneXray，**OneXray 并未收到你的款项，也无法办理退款。** 有关扣款、退订、退款或节点问题，请直接联系你购买服务的 VPN 服务商（或你的银行／支付平台）。

[![Mac、iPad 与 iPhone 上的 OneXray](https://onexray.com/images/screenshots/devices-zh.png?v=20261113)](https://onexray.com/images/screenshots/devices-zh.png?v=20261113)

## 功能

- 支持 iPhone、iPad、Mac、Android、Windows 和 Linux，提供浅色 / 深色主题及五种界面语言。
- 导入分享链接、Xray JSON 和订阅，支持手动分组与服务器测速。
- 智能路由、自定义路由、Raw JSON 和服务商完整配置，包括 Remnawave 订阅。
- 无需账户，不含广告、分析或跟踪。[隐私政策](https://onexray.com/zh/docs/privacy/)。

## 下载

官方商店入口见上方。支持的设备、独立安装包与更新方法见[系统要求](https://onexray.com/zh/docs/system-requirements/)和[安装指南](https://onexray.com/zh/docs/install/)。

- **Linux：** [DEB 与 ZIP](https://onexray.com/zh/docs/install/#linux) · [Fedora ZIP](https://onexray.com/zh/docs/install/#linux-zip-fedora) · [Arch Linux ZIP](https://onexray.com/zh/docs/install/#linux-zip-arch)。
- **macOS OneXraySE：** [Homebrew](https://formulae.brew.sh/cask/onexrayse) · [System Extension 授权](https://onexray.com/zh/docs/install/#macos)。
- **APK、IPA 与 Windows 安装包：** [安装指南](https://onexray.com/zh/docs/install/) · [所有发布版本](https://github.com/YuanDevTeam/OneXray/releases)。

## 文档与支持

[首次连接](https://onexray.com/zh/docs/getting-started/) · [导入服务器](https://onexray.com/zh/docs/servers/import/) · [路由配置](https://onexray.com/zh/docs/connect/smart-routing/) · [路由数据（GeoIP / GeoSite）](https://onexray.com/zh/docs/advanced/geodata/) · [使用 AI 配置](https://onexray.com/zh/docs/ai/) · [完整文档](https://onexray.com/zh/docs/)

如需内置 v2fly 列表以外的地区 GeoIP / GeoSite 分类（例如俄罗斯、伊朗或中国社区规则库），可在 **Xray → 路由数据** 中添加第三方 HTTPS `.dat` 源，并在自定义路由中通过 `ext:<file>:<category>` 引用——详见[社区地区规则源](https://onexray.com/zh/docs/advanced/geodata/#community-regional-lists)（iOS 请注意 Network Extension 50 MB 内存限制，避免加载超大 `.dat` 文件）。

[反馈问题或提出功能建议](https://github.com/YuanDevTeam/OneXray/issues)时，请附上 App / Core 版本和复现步骤，并移除配置与日志中的凭据。也可加入 [Telegram 社区](https://t.me/YuanDevTeam)。

欢迎贡献代码、翻译和文档：[开发环境](./FIRST_RUN.zh_CN.md) · [构建指南](../build_scripts/README.md) · [App 行为约定](../docs/README.md)。

## 许可证

[GPL-3.0](../LICENSE)，附 [VPN 服务商豁免](../LICENSE-EXCEPTION)。豁免仅允许服务商为自有 VPN 服务分发专用闭源客户端，不得保留通用第三方配置或订阅能力，并须在界面可见位置注明基于 OneXray 及提供项目链接。完整条件和第三方许可义务见豁免原文。

仅限商务合作（不处理第三方 VPN 订阅、扣款或退款咨询）：[yuan@yuandev.net](mailto:yuan@yuandev.net)。
