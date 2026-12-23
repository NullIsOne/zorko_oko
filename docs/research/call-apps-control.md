# Управление приложениями видеозвонков из Zorko Oko: MCP и локальные API

Дата: 2026-12-23. Метод: веб-исследование (официальная документация, GitHub, маркетплейсы плагинов). Код и прототипы не запускались, ничего не проверялось на живом клиенте. Все утверждения ниже взяты из источников по ссылкам. Пометка **[не подтверждено]** значит, что источник косвенный или единственный.

## Коротко

1. **MCP-серверы приложений звонков не управляют живым звонком.** Официальные MCP у Zoom, Яндекс Телемоста, Пачки и Teams (Work IQ) работают только с облачными объектами: создают и ищут встречи, читают записи, транскрипты и чаты. Ни один не умеет «выключить мой микрофон в текущей встрече». Идея «Zorko как MCP-клиент к MCP приложения» для mute/video/руки **не работает ни для одного приложения из списка**.
2. **Zoom (desktop)** — единственный продукт с официальным локальным API для управления своим клиентом: **Zoom Plugin SDK** (IPC к Zoom Workplace на macOS и Windows, больше 170 методов, OAuth, без сертификации). Это главный кандидат на первый прототип. Ещё есть закрытый Device SDK, но он требует сертификации.
3. **Google Meet и Телемост в вебе**: официального API для своего микрофона нет. Рабочий путь — своё расширение браузера + native messaging. Так уже сделано минимум в пяти open-source проектах. Это хрупко, но не требует Accessibility.
4. **Discord**: официальный локальный RPC (`SET_VOICE_SETTINGS mute/deaf`) есть, но scope `rpc.voice.write` для широкой публики выдаётся только после одобрения Discord. Без одобрения доступ есть у 50 тестеров.
5. **Teams**: локальный WebSocket API (порт 8124, на нём работали Stream Deck и MuteMe) **закрыт 30.06.2026** (MC1266901), замены нет. Остались только Accessibility и хоткеи, то есть то, от чего мы отказались.
6. **Телемост desktop, Пачка, Slack huddles, FaceTime, Webex, Telegram**: документированного локального API управления звонком не нашли. Везде остаются Accessibility, хоткеи или внутренние хаки.
7. **Самое надёжное везде** — mute на уровне нашего виртуального микрофона (тишина в потоке) и «чёрный кадр» на нашей виртуальной камере. Это работает с любым приложением, но не меняет значок mute в интерфейсе звонка.

## Сводная таблица

Обозначения команд: M — mic mute/unmute, V — видео on/off, H — поднять руку, R — реакция, S — чтение состояния (muted, в звонке ли).

| Приложение | Механизм | Команды | Требования | Надёжность | Источник |
|---|---|---|---|---|---|
| Zoom desktop | Официальный MCP (mcp.zoom.us) | нет (облако: поиск встреч, записи, транскрипты, чат, docs) | OAuth-приложение, часть инструментов требует AI Companion и платного плана | Официально, но не про live-управление | [docs](https://developers.zoom.us/docs/mcp/), [обзор инструментов](https://www.scalekit.com/blog/zoom-mcp-vs-zoom-api-for-ai-agents) |
| Zoom desktop | **Plugin SDK** (локальный IPC к Zoom Workplace) | M, V, S; R — по описанию «reactions» есть; H **[не подтверждено]**; leave есть | Zoom Workplace ≥ 7.0.2, Xcode ≥ 16.1, General App в Marketplace, user OAuth (PKCE) со scope `plugin_sdk:read:connection_meta`, тот же аккаунт Zoom, что и в клиенте | Официально, документировано, рассчитано на совместимость при обновлениях клиента | [обзор](https://developers.zoom.us/docs/plugin-sdk/), [macOS get started](https://developers.zoom.us/docs/plugin-sdk/macos/get-started/), [блог](https://developers.zoom.us/blog/new-sdks-expand-possibilities-for-direct-integration-with-zoom-workplace/) |
| Zoom desktop | Device SDK (через него работает официальный плагин Stream Deck) | M, V, share, R, H, S (по описанию плагина Elgato) | Сертификация Zoom «Personal Productivity Device» и попадание в allow-list; доступ по запросу | Официально, но закрыто | [блог Zoom](https://developers.zoom.us/blog/new-sdks-expand-possibilities-for-direct-integration-with-zoom-workplace/), [Elgato](https://www.elgato.com/us/en/explorer/products/stream-deck/zoom-plugin-stream-deck/) |
| Zoom desktop | Zoom Apps SDK (веб-приложение внутри клиента Zoom) | M, V, S (`setAudioState`, `setVideoState`, `onMyMediaChange`); R (`setEmojiReaction`) **[детали не прочитаны]**; H не найдено | Приложение в Marketplace, пользователь должен открыть его в клиенте; на форуме сообщают о диалоге подтверждения при каждом `setAudioState` | Официально, но неудобно для «пульта» | [SDK reference](https://appssdk.zoom.us/classes/ZoomSdk.ZoomSdk.html), [форум](https://devforum.zoom.us/t/setaudiostate-permissions-dialogue/145147) |
| Zoom desktop | AppleScript/Accessibility по меню «Meeting» | M, V, S | Accessibility | Хрупко (отвергнуто) | [Lostdomain](https://lostdomain.org/stream-deck-plugin-for-zoom) |
| Яндекс Телемост | Официальный MCP (mcp.360.yandex.net) | нет (создание и изменение встреч, соведущие, чтение чатов) | Yandex OAuth; статус preview | Официально, не про live | [docs](https://yandex.ru/dev/yandex-360/mcp/ru/telemost) |
| Телемост web | Своё расширение + native messaging (DOM или хоткеи страницы) | M, V, H, S (по аналогии с расширением хоткеев) | Установка расширения и native host | Неофициально, ломается при смене вёрстки | [расширение хоткеев](https://chromewebstore.google.com/detail/telemost-hotkeys/iphcmaodfgmcmoffhfnnipkoecbjcjjd?hl=ru) |
| Телемост desktop | — | Локальный API не найден | — | — | [неофиц. утилита-хоткей](https://github.com/willow-wq/telemost-hotkey) |
| Google Meet (браузер) | Официальные API (REST, Media API, Add-ons SDK) и MCP | нет (MCP для Meet у Google нет; REST управляет пространствами и конференциями) | — | — | [Meet dev](https://developers.google.com/meet), [Workspace MCP](https://developers.google.com/workspace/reference/mcp), [обзор](https://www.scalekit.com/blog/google-meet-mcp-vs-api) |
| Google Meet (браузер) | **Своё расширение + native messaging** | M, V, H, S (клик по кнопкам или хоткеи ⌘D, ⌘E, Ctrl+⌘H; состояние из DOM, например `[data-is-muted]`) | Chromium-браузер, расширение, манифест native host (в Chrome 151+ нужен `allowed_origins`) | Неофициально, вёрстка Meet меняется | [mute-bar](https://github.com/sfdye/mute-bar), [MacMute](https://github.com/RTeran/MacMute), [hushbud](https://github.com/agustin-blanc/hushbud), [streamdeck-googlemeet](https://github.com/JeroenVdb/streamdeck-googlemeet/blob/develop/readme.md), [хоткеи Meet](https://support.google.com/a/users/answer/9896256?hl=en&co=GENIE.Platform%3DDesktop) |
| Пачка | Официальный MCP (mcp.pachca.com) / REST | нет (только `POST /video_room_links`, ссылка на звонок; события `video_call_started/finished` в аудит-логе) | Токен Пачки; аудит-лог — по тарифу | Официально, не про live | [llms.txt](https://dev.pachca.com/llms.txt), [создание ссылки](https://dev.pachca.com/api/chats/create-video-room-link.md) |
| Пачка | Звонок в браузере → тот же путь, что для Meet | M, V, S **[не подтверждено, нужен анализ DOM]** | Расширение | Неофициально | [справка о звонках](https://pachca.com/en/help-center/features/videochat) |
| Microsoft Teams | Локальный WebSocket API `ws://localhost:8124` | Был: M, V, H, R, S, leave. **Закрыт 30.06.2026** | — | Мёртв | [MC1266901](https://mc.merill.net/message/MC1266901) |
| Microsoft Teams | Официальный MCP (Work IQ Teams) / Graph | нет (чаты и каналы; Graph не управляет локальным клиентом) | Лицензия M365 Copilot, preview | — | [обзор](https://www.scalekit.com/blog/microsoft-teams-mcp-vs-api) |
| Microsoft Teams (web) | Расширение браузера | M, V, S **[не подтверждено]** | Расширение | Неофициально | [MuteMe Web Extension](https://chromewebstore.google.com/detail/muteme-web-extension/iabboefdfnocmnkmoejbmacffgfafbbf) |
| Slack huddles | Официальный API или MCP | нет (у хадлов нет медиа- или контрольного API) | — | — | [обзор](https://meetstream.ai/blog/get-recordings-transcripts-from-slack-huddles/) |
| Slack huddles | Хак Redux-стора десктоп-клиента (`setSelfMicrophone`) | M (по описанию) | Инъекция в Electron-клиент | Очень хрупко, против правил | [huddlewire](https://github.com/tarik02/huddlewire/pull/7) |
| Discord | **Локальный RPC через IPC** (`discord-ipc-N`) | M, deafen, S (`SET/GET_VOICE_SETTINGS`, событие `VOICE_SETTINGS_UPDATE`); V, H, R — нет; выход из канала есть (`SELECT_VOICE_CHANNEL null`) | Своё Discord-приложение, OAuth-окно в клиенте, scope `rpc.voice.write`: без одобрения Discord доступ есть только у 50 тестеров | Официально, документировано, но с гейтом | [RPC docs](https://docs.discord.com/developers/topics/rpc), [scopes](https://discord-api-types.dev/api/discord-api-types-v10/enum/OAuth2Scopes) |
| Discord | Community MCP (selfbot с user-токеном) | M, V (`self_mute`, `self_video`) | Токен пользователя | Нарушает ToS, риск бана | [discord-mcp set_voice_mute](https://glama.ai/mcp/servers/zongwei-tang/discord-mcp/tools/set_voice_mute) |
| FaceTime | Официального API нет; GUI-скриптинг меню | M, V, S | Accessibility | Хрупко (отвергнуто) | [MacScripter](https://www.macscripter.net/t/applescript-toggle-microphone-and-video-on-facetime/74108) |
| Webex | Официального локального API не найдено; плагины Stream Deck читают UI через Accessibility | M, V, H, S | Accessibility | Хрупко (отвергнуто) | [Meeting Controls for Webex](https://marketplace.elgato.com/product/meeting-controls-for-webex-4ce44a83-f919-4982-a48c-ac3d0a8b5324) |
| Telegram | TDLib (`toggleGroupCallParticipantIsMuted`, `toggleGroupCallParticipantIsHandRaised` и т.п.) | Только для звонка, в который вошла **сама сессия TDLib**, а не Telegram Desktop **[управление чужой сессией не подтверждено]** | Своя TDLib-сессия | Официально, но не наш сценарий | [TDLib](https://core.telegram.org/tdlib/docs/classtd_1_1td__api_1_1toggle_group_call_participant_is_muted.html) |
| Telegram | Глобальная клавиша push-to-talk для групповых звонков | M (только push-to-talk) | Input Monitoring для Telegram; Zorko должен эмулировать клавишу | Синтетический хоткей (отвергнуто) | [анонс](https://x.com/TelegramAlpha/status/1341817795852394496?lang=en) |
| Любое | Mute в виртуальном микрофоне Zorko и чёрный кадр в виртуальной камере | M, V (фактически; значок в приложении не меняется) | — | Полностью под нашим контролем | — |

## Заметки по приложениям

### Zoom (desktop на Mac)

- **MCP.** Официальный hosted MCP (mcp.zoom.us) запущен в 2026 году. По данным обзоров, серверы Meetings, Chat, Tasks, Docs и Workspace дают поиск встреч, ассеты, записи, транскрипты, чат и документы. Источники расходятся в том, есть ли создание и удаление встреч ([Scalekit](https://www.scalekit.com/blog/zoom-mcp-vs-zoom-api-for-ai-agents) пишет, что нет, [eSEOspace](https://eseospace.com/blog/zoom-mcp-server/) — что есть). **Live-управления локальным клиентом нет ни в одном источнике.** OAuth 2.1 + PKCE, ручная регистрация приложения ([docs](https://developers.zoom.us/docs/mcp/)).
- **Plugin SDK — главный кандидат.** Официальный SDK, который через IPC управляет уже запущенным у пользователя Zoom Workplace. Свой клиент встраивать не нужно. Больше 170 методов: аудио и видео, участники, реакции, шаринг, запись, статус встречи, leave/end. По [блогу Zoom](https://developers.zoom.us/blog/new-sdks-expand-possibilities-for-direct-integration-with-zoom-workplace/) сертификация не нужна: SDK скачивается в Marketplace (General App → Features → Access → Plugin SDK). Сам Zoom на нём сделал ZoomCuts — menu bar приложение для Mac, которое пробрасывает команды App Intents/Shortcuts в Zoom. Это ровно наш сценарий.
  - Требования: Zoom Workplace ≥ 7.0.2, Xcode ≥ 16.1 ([get started](https://developers.zoom.us/docs/plugin-sdk/macos/get-started/)). Пользователь логинится по OAuth в своё приложение Marketplace, и это должен быть тот же аккаунт, что в клиенте.
  - Открытые вопросы для open-source: можно ли распространять бинарь SDK вместе с Zorko (лицензия не прочитана), и нужно ли каждому пользователю заводить своё Marketplace-приложение. Так сделал автор прототипа в [phonebox #1500](https://github.com/ersinkoc/phonebox/issues/1500) и назвал это главной ценой настройки. Скорее всего, достаточно одного публичного OAuth client ID от проекта с PKCE, но это **[не подтверждено]**. Поднять руку через Plugin SDK по [описанию в skill-каталоге](https://www.typingmind.com/skills/zoom-zoom-plugin-sdk) **[не подтверждено]**. В прототипе phonebox на Windows raise/lower hand и реакции работали.
  - Подойдёт ли SDK пользователям с бесплатным Zoom — **[не подтверждено]**: требований к плану в найденных страницах нет.
- **Device SDK.** На нём работает сертифицированный плагин Stream Deck (Zoom ≥ 6.4, двусторонняя синхронизация состояния). Доступ только через сертификацию «Personal Productivity Device» и allow-list, запрос на hcp@zoom.us. Для open-source это тяжело, но формально возможно.
- **Zoom Apps SDK.** `setAudioState`, `setVideoState`, `onMyMediaChange` и методы emoji/feedback-реакций. Но приложение должно быть открыто внутри клиента Zoom, и [на форуме](https://devforum.zoom.us/t/setaudiostate-permissions-dialogue/145147) сообщают о диалоге подтверждения при каждом mute/unmute (по крайней мере у неопубликованного приложения). Как пульт неудобно.
- **Meeting SDK** встраивает отдельный клиент. Для управления клиентом пользователя не подходит.

### Яндекс Телемост (desktop и web)

- **Официальный MCP** (`https://mcp.360.yandex.net/v1/telemost/mcp`, preview) — 18 инструментов: создание и изменение встречи, детали подключения, соведущие, поиск пользователей, чтение чатов. **Управления звонком нет**, это прямо видно по списку ([docs](https://yandex.ru/dev/yandex-360/mcp/ru/telemost)). REST API (`cloud-api.yandex.net/v1/telemost-api/conferences`) тоже только про конференции как объекты.
- **Community MCP**: чтение и отправка в чаты через приватный API веб-клиента ([telemost-mcp](https://github.com/mikhaylov-ya/telemost-mcp)), создание ссылок, бот-рекордер ([capy-meet-mcp](https://github.com/smolnikov-k/capy-meet-mcp)). Mute там нет.
- **Desktop.** Документированных глобальных хоткеев или локального API не нашли. Существование [неофициальной утилиты-хоткея для Windows](https://github.com/willow-wq/telemost-hotkey) косвенно говорит, что встроенного глобального хоткея нет. На чём собрано desktop-приложение (Electron или нет) — **[не подтверждено]**. Если это Electron/Chromium, теоретически есть путь через remote debugging, но это хрупко и тянет на «вскрытие» приложения, поэтому не рекомендуем.
- **Web.** Есть стороннее расширение с хоткеями alt+A (микрофон), alt+V (камера), alt+R (рука) ([Chrome Web Store](https://chromewebstore.google.com/detail/telemost-hotkeys/iphcmaodfgmcmoffhfnnipkoecbjcjjd?hl=ru)). Значит, DOM страницы позволяет управлять микрофоном, камерой и рукой из content script. Для Zorko это тот же путь, что и для Meet.

### Google Meet (браузер)

- Официального MCP для Meet нет: в hosted Workspace MCP (GA 24.11.2026) есть Gmail, Drive, Docs, Sheets, Slides, Calendar, Chat и Tasks, а Meet нет ([Workspace MCP](https://developers.google.com/workspace/reference/mcp), [обзор](https://www.scalekit.com/blog/google-meet-mcp-vs-api)). Meet REST API управляет пространствами и конференциями. Media API даёт доступ к потокам, но про управление своим микрофоном мы ничего не нашли **[страницу ограничений Media API открыть не удалось — не подтверждено]**. Add-ons SDK встраивает своё приложение в Meet, метода mute мы не нашли.
- **Рабочий путь — расширение + native messaging.** Готовые open-source образцы именно для macOS: [mute-bar](https://github.com/sfdye/mute-bar) (app ↔ unix socket ↔ native host ↔ расширение ↔ content script; в Chrome 151+ манифест хоста требует `allowed_origins`), [MacMute](https://github.com/RTeran/MacMute) (MV3, кликает кнопки Meet и возвращает результат), [hushbud](https://github.com/agustin-blanc/hushbud), [streamdeck-googlemeet + bridge](https://github.com/JeroenVdb/streamdeck-googlemeet/blob/develop/readme.md), [SimpleMuteMac](https://github.com/syedmohdali121/SimpleMuteMac).
- Команды: официальные хоткеи Mac — ⌘D (микрофон), ⌘E (камера), Ctrl+⌘H (рука) ([Google](https://support.google.com/a/users/answer/9896256?hl=en&co=GENIE.Platform%3DDesktop)). Внутри страницы их можно послать как `KeyboardEvent` или кликнуть по кнопке через `aria-label` / `data-is-muted`. Состояние читается из DOM (MutationObserver, как в [Hush Meet](https://s-hiraoku.github.io/hush-meet/en/)). Реакции — кликом по панели реакций **[селекторы не исследованы]**.
- Риски: вёрстка и aria-метки Meet меняются, причём aria-label локализован (русский интерфейс даёт другие строки). Нужно несколько открытых вкладок Meet разводить между собой. В управляемых организациях IT может запретить native messaging hosts.

### Пачка

- Официальный MCP (`https://mcp.pachca.com/mcp`) — один инструмент на каждый метод API. По звонкам есть только `POST /video_room_links` (создать ссылку, changelog от 22.12.2026), поле `meet_room_url` у чата и события `video_call_started/finished` в аудит-логе ([llms.txt](https://dev.pachca.com/llms.txt)). Управления живым звонком нет.
- По справке звонки идут в браузере, есть лобби и пароль ([справка](https://pachca.com/en/help-center/features/videochat)). Страница называется «Legacy calls», так что на текущую версию звонков это может не распространяться. Нам показалось, что интерфейс похож на Jitsi Meet, но это **[не подтверждено]**. Если звонок открывается во внешнем браузере, подходит тот же путь с расширением, что для Meet. Если внутри десктоп-приложения — путей нет.
- Можно использовать для статуса «в звонке» без управления: webhook или аудит-событие начала и конца звонка. Но аудит-лог, вероятно, доступен только владельцу на старших тарифах **[не подтверждено]**, и это события по пространству, а не «я сейчас в звонке».

### Microsoft Teams

- Локальный «Third-party app API» (`ws://localhost:8124`, сопряжение через окно в Teams, протокол 2.0.0, `toggle-mute`, события `meetingUpdate` с `isMuted` и `canToggleMute`) был ровно тем, что нужно. Но его **окончательно убрали 30.06.2026**, замены Microsoft не объявила ([MC1266901](https://mc.merill.net/message/MC1266901)). Официальный плагин Teams для Stream Deck пропал из маркетплейса ещё в декабре 2025, а community-плагины перешли на UI Automation ([streamdeck-teams-control](https://github.com/danswett/streamdeck-teams-control)). MuteMe заявляет «native Teams sync» на macOS ([FAQ](https://muteme.com/pages/faqs)), но каким механизмом после июня 2026 — **[не подтверждено]**.
- Официальный MCP (Work IQ Teams, preview, нужна лицензия M365 Copilot) и Graph работают с чатами, каналами и онлайн-встречами как объектами. Своим локальным клиентом они не управляют.
- Для Teams в браузере теоретически подходит путь через расширение **[не исследовано]**.

### Slack huddles

- Официального API для управления хадлом или его медиа нет ([обзор](https://meetstream.ai/blog/get-recordings-transcripts-from-slack-huddles/)). Официальный MCP Slack (если подключён) работает с сообщениями и каналами. Нашёлся хак [huddlewire](https://github.com/tarik02/huddlewire/pull/7): он внедряется в Redux-стор Electron-клиента и вызывает `setSelfMicrophone`. Для Zorko это неприемлемо. Утверждение пакета `@memberjunction/ai-bridge-slack` про «participant mute через публичный API» **[не подтверждено, документированного метода нет]**.

### Discord

- **RPC через локальный IPC-сокет** `discord-ipc-{n}` в `$TMPDIR`: HANDSHAKE → AUTHORIZE (окно согласия в клиенте Discord) → AUTHENTICATE → `SET_VOICE_SETTINGS {mute, deaf}`, `GET_VOICE_SETTINGS`, подписка на `VOICE_SETTINGS_UPDATE` ([docs](https://docs.discord.com/developers/topics/rpc)). Ограничения: «We currently do not allow access to RPC for unapproved apps without being on the game's list of testers» — без одобрения доступны 50 тестеров. Видео, руки и реакций в RPC нет. Пока приложение держит голосовые настройки, другие приложения не могут их менять, а после отключения настройки откатываются.
- Самостоятельно (в рамках разрешённого) Zorko может: зарегистрировать своё Discord-приложение и попросить одобрение scope `rpc.voice.write`. Или предложить пользователям-энтузиастам создать своё приложение и вписать себя тестером — так рассуждали в [apptrol #215](https://github.com/Dzobash/apptrol/issues/215). Встречаются примеры с чужим `client_id` — так делать не стоит.
- Community MCP с user-токеном (`set_voice_mute` с `self_mute`/`self_video`) — это selfbot, нарушение ToS Discord.

### FaceTime

- Публичного API для mute и состояния звонка нет. Есть URL-схемы `facetime:` / `facetime-audio:`, но они только начинают звонок. Остаются GUI-скриптинг меню (AXIdentifier `facetime-audio-input-device-toggle`) или пользовательский хоткей на пункт меню «Mute» ([MacScripter](https://www.macscripter.net/t/applescript-toggle-microphone-and-video-on-facetime/74108), [macmutekey](https://github.com/bernstbj/macmutekey)). Всё это Accessibility или синтетические клавиши, то есть то, что мы отвергли. Для FaceTime реалистичен только mute на уровне виртуального микрофона Zorko.

### Webex

- Официального локального API для управления desktop-клиентом не нашли. Плагины Stream Deck (Meeting Controls for Webex, MuteDeck) читают и нажимают кнопки через Accessibility ([Elgato Marketplace](https://marketplace.elgato.com/product/meeting-controls-for-webex-4ce44a83-f919-4982-a48c-ac3d0a8b5324)). У MuteDeck, по [GitHub-issue стороннего проекта](https://github.com/J3tto/callcontrol/issues/2), есть свой REST на `localhost:3491` **[не подтверждено]**, но это API самого MuteDeck, а не Webex.

### Telegram

- В Telegram Desktop и нативном клиенте для macOS есть глобальная клавиша push-to-talk для групповых звонков. Она требует Input Monitoring для Telegram ([анонс](https://x.com/TelegramAlpha/status/1341817795852394496?lang=en), [строки локализации](https://translations.telegram.org/asturianu/tdesktop/general/)). Пользоваться ей значит эмулировать клавиши.
- В TDLib есть методы mute, руки и видео для групповых звонков, но только для звонка своей сессии. Можно ли так управлять звонком, в который вошёл Telegram Desktop, **[не подтверждено, скорее нет]**. Для личных звонков 1:1 ничего не нашли.

## Рекомендация для Zorko

### Варианты архитектуры

1. **Zorko как MCP-клиент к MCP приложений.** Для mute, видео и руки **бесполезно**: ни один MCP этого не умеет. Пригодится разве что для побочных функций: создать встречу или ссылку (Телемост, Пачка, Zoom), найти встречу в календаре. Рекомендуем отложить.
2. **Zorko отдаёт свой MCP-сервер** (`zorko.mute`, `zorko.video`, `zorko.raise_hand`, `zorko.react`, `zorko.call_state`), а внутри у него адаптеры под каждое приложение. Это хорошо ложится на идею «MCP как API управления»: агенты и другие инструменты смогут управлять звонком через Zorko. Делать стоит **после** того, как появятся адаптеры. Сам MCP-слой тонкий.
3. **Прямые локальные API (адаптеры внутри Zorko):**
   - Zoom — Plugin SDK (официально, документировано, без Accessibility);
   - Discord — RPC (после одобрения или в режиме тестеров).
4. **Браузерное расширение + native messaging host** (один для Meet, Телемоста web, Пачки, если звонок в браузере, и Teams web): content script для каждого сайта, общий протокол команд и событий состояния, хост внутри бандла Zorko и unix socket к основному приложению (как в mute-bar).
5. **Базовый слой «всегда работает»**: mute и чёрный кадр в собственных виртуальных устройствах Zorko. Это фолбэк для FaceTime, Webex, Telegram, Slack, desktop-Телемоста и Teams desktop. Пользователю нужно честно показывать, что значок в приложении звонка не изменится.

### Что прототипировать первым

1. **Zoom Plugin SDK на macOS.** Скачать SDK, проверить лицензию на распространение, способ OAuth (один публичный client ID с PKCE или своё приложение у каждого пользователя), нужен ли платный план. Затем на реальном Zoom 7.x проверить mute, video, raise hand, реакции и подписку на состояние.
2. **Расширение для Google Meet + native messaging** по образцу mute-bar или MacMute. Сразу заложить адаптер под Телемост web. Проверить локализованные селекторы (RU/EN) и состояние через `data-is-muted`.
3. Параллельно с прототипами: базовый mute и чёрный кадр в виртуальных устройствах и общий слой команд, к которому потом подключится свой MCP-сервер Zorko.
4. Discord — после подачи заявки на `rpc.voice.write`.

### Риски

- Zoom: Plugin SDK — новый продукт (версия 1.0.0). Неясны лицензия на распространение, тарифные ограничения и возможность одного OAuth-приложения для всех пользователей open-source. Нужен аккаунт Zoom.
- Браузерные адаптеры зависят от вёрстки и ломаются при её обновлении, поэтому нужна быстрая доставка обновлений расширения. Публикация в Chrome Web Store требует ревью. Native messaging может быть запрещён политиками организации.
- Discord: одобрение не гарантировано, сроков нет.
- Teams: прецедент MC1266901 показывает, что даже официальные локальные API могут исчезнуть. Адаптеры нужно изолировать, а фолбэк на виртуальное устройство иметь всегда.
- Двойное состояние: если Zorko глушит виртуальный микрофон, а приложение считает, что пользователь не в mute, пользователь может запутаться. Нужен явный индикатор в UI Zorko.

## Не нашли / не подтверждено

- Ни одного MCP-сервера (официального или надёжного community), который управляет **живой локальной сессией** звонка (mute, видео, рука) в Zoom, Телемосте, Meet, Пачке, Teams, Slack, Webex, FaceTime. Для Discord такие есть только в виде selfbot.
- Zoom Plugin SDK: точные имена методов для raise hand и реакций, лицензия на распространение, требования к тарифу, достаточно ли одного OAuth-приложения на всех пользователей. Документацию в разделе reference мы не открывали.
- Zoom MCP: точный и актуальный список инструментов сервера Meetings (источники противоречат друг другу).
- Zoom Apps SDK: детали `setEmojiReaction` и всегда ли при mute появляется диалог подтверждения (известен только отчёт с форума).
- Google Meet Media API и Add-ons SDK: что нет метода управления своим микрофоном, мы вывели из отсутствия упоминаний. Страницу ограничений открыть не удалось.
- Телемост desktop: технология приложения (Electron или нет) и наличие встроенных глобальных хоткеев.
- Пачка: текущая (не legacy) реализация звонков; открывается ли звонок в браузере или в desktop-приложении; есть ли отдельные webhook-события звонков (в одном обзоре упоминаются, но в llms.txt нашлись только аудит-события).
- Teams: механизм «native Teams sync» в MuteMe после закрытия API 8124; есть ли у Microsoft планы на замену.
- Slack: заявленный в `@memberjunction/ai-bridge-slack` mute через публичный API.
- Webex: какой-либо официальный локальный API; REST MuteDeck на порту 3491.
- Telegram: можно ли через TDLib управлять звонком, в который вошёл Telegram Desktop; есть ли что-то для звонков 1:1.
- FaceTime: официальных API нет; приватные фреймворки (TelephonyUtilities) не исследовались и не рекомендуются.
