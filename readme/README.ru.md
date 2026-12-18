<p align="center">
  <img src="../assets/logo.png" width="96" alt="Логотип OneXray">
</p>

<h1 align="center">OneXray</h1>

<p align="center">
  Клиент Xray-core с открытым исходным кодом для телефонов, планшетов и компьютеров.
</p>

<p align="center">
  <a href="../README.md">English</a> · <a href="./README.zh_CN.md">简体中文</a> · Русский
</p>

<p align="center"><strong>Скачайте из официальных магазинов</strong></p>

<p align="center">
  <a href="https://apps.apple.com/us/app/onexray/id6745748773"><img src="./store-badges/ru/app-store.svg" height="48" align="middle" alt="Загрузить в App Store"></a>&nbsp;
  <a href="https://play.google.com/store/apps/details?id=net.yuandev.onexray"><img src="./store-badges/ru/google-play.png" height="64" align="middle" alt="Скачать в Google Play"></a>&nbsp;
  <a href="https://apps.microsoft.com/detail/9NJ0MVHW215D"><img src="./store-badges/ru/microsoft-store.svg" height="48" align="middle" alt="Скачать из Microsoft Store"></a>
</p>

<p align="center">
  <a href="https://onexray.com/ru/docs/">Документация</a> · <a href="https://onexray.com/ru/docs/install/">Установка</a> · <a href="https://onexray.com/ru/docs/system-requirements/">Системные требования</a>
</p>

<p align="center">
  <a href="https://github.com/YuanDevTeam/OneXray"><img src="https://img.shields.io/github/stars/YuanDevTeam/OneXray?style=social" alt="Звёзды на GitHub"></a>
  <a href="https://github.com/YuanDevTeam/OneXray/releases/latest"><img src="https://img.shields.io/github/v/release/YuanDevTeam/OneXray?display_name=tag&sort=semver" alt="Последний релиз"></a>
</p>

> [!IMPORTANT]
> **OneXray — это только бесплатный клиент с открытым исходным кодом.** OneXray не предоставляет VPN-серверы, не продаёт подписки и не взимает никакой оплаты.
>
> Если вы оплатили сторонний VPN-сервис, сайт или Telegram-бот, который предложил установить OneXray, **мы не получали ваш платёж и не можем оформить возврат.** По вопросам оплаты, отмены подписки, возврата средств или работы серверов обращайтесь напрямую к вашему VPN-провайдеру (или в ваш банк).

[![OneXray на Mac, iPad и iPhone](https://onexray.com/images/screenshots/devices-ru.png?v=20261113)](https://onexray.com/images/screenshots/devices-ru.png?v=20261113)

## Возможности

- iPhone, iPad, Mac, Android, Windows и Linux, светлая и тёмная темы и пять языков интерфейса.
- Импорт ссылок, Xray JSON и подписок, ручные группы и проверка серверов.
- Умная и пользовательская маршрутизация, Raw JSON и полные конфигурации провайдеров, включая Remnawave.
- Без учётных записей, рекламы, аналитики и отслеживания. [Политика конфиденциальности](https://onexray.com/ru/docs/privacy/).

## Загрузка

Кнопки официальных магазинов находятся выше. Поддерживаемые устройства, отдельные пакеты и обновления описаны в [системных требованиях](https://onexray.com/ru/docs/system-requirements/) и [руководстве по установке](https://onexray.com/ru/docs/install/).

- **Linux:** [DEB и ZIP](https://onexray.com/ru/docs/install/#linux) · [ZIP для Fedora](https://onexray.com/ru/docs/install/#linux-zip-fedora) · [ZIP для Arch Linux](https://onexray.com/ru/docs/install/#linux-zip-arch).
- **OneXraySE для macOS:** [Homebrew](https://formulae.brew.sh/cask/onexrayse) · [Разрешение System Extension](https://onexray.com/ru/docs/install/#macos).
- **APK, IPA и установщики Windows:** [Руководство по установке](https://onexray.com/ru/docs/install/) · [Все релизы](https://github.com/YuanDevTeam/OneXray/releases).

## Документация и поддержка

[Первое подключение](https://onexray.com/ru/docs/getting-started/) · [Импорт серверов](https://onexray.com/ru/docs/servers/import/) · [Маршрутизация](https://onexray.com/ru/docs/connect/smart-routing/) · [Данные маршрутизации (GeoIP / GeoSite)](https://onexray.com/ru/docs/advanced/geodata/) · [Настройка с помощью ИИ](https://onexray.com/ru/docs/ai/) · [Вся документация](https://onexray.com/ru/docs/)

Если нужны региональные категории GeoIP/GeoSite сверх встроенных списков v2fly (например, списки сообщества для России, Ирана или Китая), добавьте сторонний HTTPS-файл `.dat` в **Xray → Данные маршрутизации** и используйте `ext:<file>:<category>` в пользовательской маршрутизации — см. [Региональные списки сообщества](https://onexray.com/ru/docs/advanced/geodata/#community-regional-lists) (учитывайте лимит памяти 50 МБ сетевого расширения iOS для крупных `.dat`-файлов).

[Сообщая об ошибке или предлагая функцию](https://github.com/YuanDevTeam/OneXray/issues), укажите версии приложения/Core и шаги воспроизведения; удалите учётные данные из конфигураций и журналов. Присоединяйтесь к [сообществу Telegram](https://t.me/YuanDevTeam).

Будем рады вашему вкладу: [среда разработки](./FIRST_RUN.ru.md) · [сборка](../build_scripts/README.md) · [правила работы приложения](../docs/README.md).

## Лицензия

[GPL-3.0](../LICENSE) с [исключением для VPN-провайдеров](../LICENSE-EXCEPTION). Исключение разрешает специализированные клиенты с закрытым исходным кодом только для собственного VPN-сервиса провайдера, без универсальной поддержки сторонних конфигураций и подписок. В интерфейсе должны быть видимая ссылка на проект и указание, что клиент основан на OneXray. Полные условия и обязательства по сторонним лицензиям приведены в тексте исключения.

Только для делового сотрудничества (не для вопросов по сторонним VPN-подпискам, оплате и возвратам): [yuan@yuandev.net](mailto:yuan@yuandev.net).
