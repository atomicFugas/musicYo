<p align="center">
  <img src="MusicPlayer/Branding.xcassets/AppIcon.appiconset/musicYo-256.png" width="112" height="112" alt="Иконка musicYo">
</p>

<h1 align="center">musicYo</h1>

<p align="center">
  Нативный плеер для macOS с локальной медиатекой и подключением Яндекс Музыки
</p>

<p align="center">
  <a href="https://github.com/atomicFugas/musicYo/releases/latest"><strong>Скачать для macOS</strong></a>
  · macOS 26+ · Apple Silicon и Intel
</p>

![Главное окно musicYo во время воспроизведения](docs/musicYo-main-window.jpg)

## Возможности

- **Локальная медиатека.** Плеер читает музыку из `~/Music` или выбранной папки. Поддерживаются MP3, AAC/M4A, FLAC, ALAC, WAV и AIFF.
- **Управление воспроизведением.** Очередь, перемешивание, повтор, эквалайзер с пресетами и кроссфейд между локальными и скачанными треками.
- **Яндекс Музыка.** «Моя волна», поиск, избранное, подборки и сохранение доступных треков для офлайна.
- **Тексты и обложки.** Текст из аудиофайла или соседнего `.txt` можно открыть прямо в плеере.

## Установка

Скачайте `musicYo-macOS.dmg` со страницы релиза, откройте образ и перетащите `musicYo.app` в «Программы». Публичная сборка подписана локально (ad hoc) и распространяется без нотариального заверения Apple. [Релизы musicYo](https://github.com/atomicFugas/musicYo/releases)

Свою папку музыки можно выбрать в настройках (⌘,). В разделе «Подключение аккаунтов» можно вставить свой OAuth-токен или импортировать настройки из YmusicLikeTaker. Вход по коду устройства доступен при запуске с параметрами своего OAuth-клиента в переменных окружения `MUSICYO_YANDEX_CLIENT_ID` и `MUSICYO_YANDEX_CLIENT_SECRET`.

## Сборка из исходников

Требуются macOS 26+, Xcode 26+ и компонент Metal Toolchain. Откройте `LocalMusic.xcodeproj` и запустите схему **LocalMusic** либо выполните команду в корне репозитория.

```sh
xcodebuild -project LocalMusic.xcodeproj -scheme LocalMusic -configuration Debug -derivedDataPath DerivedData build
```

<details>
<summary>Настройка виджета «Сейчас играет»</summary>

Для обмена данными виджету и плееру нужна общая App Group. Подпишите оба target одним сертификатом Apple Development и задайте общий `WIDGET_APP_GROUP` формата `TEAMID.dev.localmusic.player`. Для плеера задайте `WIDGET_APP_ENTITLEMENTS = Configuration/AppGroup.entitlements`, для расширения — `WIDGET_EXTENSION_ENTITLEMENTS = Configuration/WidgetGroup.entitlements`.

</details>

## Лицензия

musicYo распространяется по лицензии [PolyForm Noncommercial 1.0.0](LICENSE) для некоммерческого использования. Права на сторонние названия и обложки в интерфейсе принадлежат их правообладателям. musicYo — самостоятельный проект.
