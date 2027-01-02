/* Mneme Official Website — bilingual i18n, theme toggle & interactive recitation preview.
 * Zero external requests, zero analytics.
 */
(function () {
  'use strict';

  var LANG_STORAGE_KEY = 'mneme.site.lang';
  var THEME_STORAGE_KEY = 'mneme.site.theme';

  var TRANSLATIONS = {
    en: {
      siteTitle: 'Mneme — Memorize poetry by heart, offline',
      siteDesc:
        'Open-source poetry memorization app for Android and the Web with FSRS spaced repetition and 100% offline voice recitation.',
      privacyPageTitle: 'Privacy Policy — Mneme',
      privacyPageDesc:
        'Privacy Policy for Mneme: no accounts, no ads, no analytics, and 100% on-device speech recognition.',
      skipToContent: 'Skip to content',
      navPreview: 'Screenshots',
      navHowItWorks: 'How it works',
      navFeatures: 'Features',
      navPrivacy: 'Privacy',
      navHome: 'Overview',
      openWebApp: 'Open Web App',
      tryWebDemo: 'Try Web Demo',
      downloadAndroid: 'Download Android APK',
      toggleThemeAria: 'Toggle light and dark theme',
      langSwitchAria: 'Language switcher',

      heroTitle: 'Learn poetry by heart, at your own pace.',
      heroSubtitle:
        'Distraction-free reading, FSRS spaced repetition, and 100% offline voice recitation. Read aloud — Mneme follows every word right on your device.',
      heroNote: 'Open source (Apache-2.0) · Web & Android APK · Google Play coming soon',

      demoTitle: 'The Raven',
      demoAuthor: 'Edgar Allan Poe · 1845',
      demoPlay: 'Play',
      demoPause: 'Pause',
      demoReplay: 'Replay',
      demoLegend: 'Dashed = skipped word',
      demoMatchedUnit: 'matched',
      demoSkippedUnit: 'skipped',
      demoFsrsLabel: 'FSRS rating',
      demoGradeAgain: 'Again',
      demoGradeHard: 'Hard',
      demoGradeGood: 'Good',
      demoGradeEasy: 'Easy',
      demoControlAria: 'Interactive recitation demonstration',

      previewEyebrow: 'Inside the app',
      previewTitle: 'Two panes on desktop, calm focus on mobile',
      previewLead:
        'Real captures from Mneme in its bookish Classic theme. Toggle EN/RU or Light/Dark above to inspect each view.',
      previewDesktopAlt:
        'Mneme desktop two-pane view showing search results for The Raven on the left and Edgar Allan Poe\'s poem in the serif reader on the right',
      previewDesktopCaption:
        'Desktop two-pane workspace: search results beside the distraction-free reader (The Raven, Edgar Allan Poe).',
      previewMobileAlt:
        'Mneme mobile library search showing filter presets and matching poems for The Raven',
      previewMobileCaption:
        'Mobile library view: quick filter presets and instant search across downloaded classics.',
      previewZoomDesktopAria: 'Enlarge desktop screenshot',
      previewZoomMobileAria: 'Enlarge mobile screenshot',
      previewHint:
        'Click any screenshot to inspect at full size. Switches automatically with EN/RU and Light/Dark.',
      lightboxCloseAria: 'Close full-size screenshot',

      howEyebrow: 'How it works',
      howTitle: 'From first reading to effortless recall',
      howLead:
        'No rigid drills or cloud accounts — recite what you love and let spaced repetition guide the rest.',
      step1Title: 'Pick a poem — or just start reciting',
      step1Body:
        'Choose a classic from the Russian or English library, import your own text, or tap Recite and speak aloud without searching first.',
      step2Title: 'See word-by-word feedback offline',
      step2Body:
        'On-device speech recognition highlights matched, skipped, and substituted words in real time, then lets you replay your recording.',
      step3Title: 'Keep it alive with FSRS',
      step3Body:
        'Stanzas enter your spaced repetition queue automatically. Drill Due reviews, revisit Mistakes, and reveal words only when you need a hint.',

      featuresEyebrow: 'Capabilities',
      featuresTitle: 'Crafted for quiet, focused study',
      featuresLead:
        'Everything needed to build a lasting repertoire — fast on mobile, spacious on desktop, and completely private.',
      feat1Title: '100% Offline Voice Recitation',
      feat1Body:
        'Runs GigaAM v4 or Nemotron 3.5 locally via transcribe.cpp on Android and Linux, and sherpa-onnx WebAssembly in your browser. Includes cross-script phonetic matching for foreign passages.',
      feat2Title: 'FSRS Spaced Repetition',
      feat2Body:
        'Learn stanza by stanza or as complete works with customizable daily new-chunk limits, progressive letter concealment, tap-to-peek hints, voice checks, and self-grading.',
      feat3Title: 'Modular RU & EN Libraries',
      feat3Body:
        'Start right away with a lightweight authors-and-titles catalog while poem texts download on demand, or save full author collections for offline reading anywhere.',
      feat4Title: 'Hybrid & Semantic Search',
      feat4Body:
        'Find poems by title, author, exact quote (offline full-text FTS5 index), or mood and theme (offline semantic search), and save custom filter presets.',
      feat5Title: 'Import & Edit Any Poem',
      feat5Body:
        'Add copyrighted or personal works by pasting, picking .txt/.md files, importing from a URL, or sharing from other Android apps. Edit texts anytime without losing progress on unchanged stanzas.',
      feat6Title: 'Calm Reading & True Privacy',
      feat6Body:
        'Choose Modern or bookish Classic themes, Light/Dark modes, adjustable serif sizing, English and Russian UI, and a resizable two-pane layout — with no accounts, no ads, and no telemetry.',

      showcaseTitle: 'Try it right now',
      showcaseBody:
        'You can try a demo right in your browser, though for the best results we recommend installing the Android app.',

      attrEyebrow: 'Attribution',
      attrTitle: 'Built on open poetry corpora',
      attrPoeTree:
        'Poetry collections draw from the PoeTree corpus (Plecháč et al., 2025) under CC BY-SA 4.0 (Zenodo DOI: 10.5281/zenodo.17414036).',
      attrWikisource:
        'Additional public-domain Russian and English poems come from Russian Wikisource and English Wikisource under CC BY-SA 4.0 / Public Domain, accessed via Wikimedia Enterprise.',
      attrDisclaimer:
        'Per-poem source attribution is shown directly in the reader. Mneme is an independent project and is not affiliated with or endorsed by the PoeTree team or the Wikimedia Foundation.',

      footerLicense: 'Apache-2.0 License',
      footerGitHub: 'GitHub',
      footerReleases: 'Android Releases',
      footerPrivacy: 'Privacy Policy',
      footerContact: 'mneme-verse@proton.me',

      privacyTitle: 'Privacy Policy',
      privacyUpdated: 'Effective date: December 29, 2026 · App ID: io.github.mneme_verse.mneme',
      privacySummaryLabel: 'The short version',
      privacySummaryBody:
        'Mneme collects, sells, and shares zero personal data. There are no user accounts, no advertising SDKs, and no analytics trackers. Your voice recordings, study progress, and imported poems remain on your device.',

      priv1Title: '1. Microphone & Offline Speech Recognition',
      priv1Body1:
        'Mneme requests microphone access (Android permission RECORD_AUDIO or the browser microphone API) solely when you start voice search or recitation checking.',
      priv1Body2:
        'All speech recognition runs 100% locally on your device using transcribe.cpp (on Android and desktop) or sherpa-onnx WebAssembly (on the Web). Your audio is never uploaded to any server operated by Mneme or any third party. Optional post-recitation playback recordings remain stored locally on your device and are discarded or overwritten when you finish or clear a session.',

      priv2Title: '2. Local Storage & Backups',
      priv2Body:
        'Your study progress, spaced repetition schedule, settings, downloaded corpora, and custom imported poems are stored locally:',
      priv2Item1:
        'Android: stored in app-private storage (study.db and SharedPreferences). Standard Android Auto Backup and device-to-device transfer are enabled for study.db and preferences so your progress can be restored; you can disable backups at any time in Android system settings. Mneme also keeps a small local ring buffer of recent technical errors (diagnostics_log.json, up to 50 entries, containing no poem texts, transcripts, audio, or personal data) outside Android Auto Backup; you can clear it anytime in Settings → Diagnostics, and diagnostic reports are shared only when you manually choose to send one by email, GitHub, or clipboard.',
      priv2Item2:
        'Web: stored locally in your browser using OPFS / IndexedDB, Cache Storage, and localStorage. Up to 50 sanitized technical log entries may also be stored locally in browser localStorage (containing no poem texts, transcripts, or audio; clearable anytime in Settings → Diagnostics).',

      priv3Title: '3. Network Access & Third-Party Downloads',
      priv3Body:
        'Mneme requests INTERNET permission strictly for user-initiated actions and optional resource updates:',
      priv3Item1:
        'Downloading public poetry corpora, search indexes, and on-device speech recognition models from Cloudflare R2, GitHub Releases, or Hugging Face.',
      priv3Item2:
        'Fetching a webpage only when you explicitly use the “Import from URL” feature.',
      priv3Body2:
        'When your device fetches these public files or URLs, the hosting providers receive standard HTTP request metadata (such as IP address and User-Agent) under their own privacy policies. Mneme does not operate any backend server that collects user data or profiles.',

      priv4Title: '4. Foreground Services, Notifications & Reminders',
      priv4Body:
        'On Android, Mneme uses foreground services and notifications (FOREGROUND_SERVICE_MICROPHONE, FOREGROUND_SERVICE_DATA_SYNC, POST_NOTIFICATIONS) to keep active user-started recitation sessions and offline corpus/model downloads alive if you lock the screen or switch apps. POST_NOTIFICATIONS, RECEIVE_BOOT_COMPLETED, and optional SCHEDULE_EXACT_ALARM are also used for optional, user-enabled local study reminders scheduled 100% on-device (no remote push servers), with content hidden on locked screens via Android’s private notification visibility.',

      priv5Title: '5. Imported Files & Shared Content',
      priv5Body:
        'When you import a .txt or .md file, paste text, or share text to Mneme from another Android app, the content is processed and stored solely on your device for personal study. It is never transmitted elsewhere.',

      priv6Title: '6. Children’s Privacy',
      priv6Body:
        'Mneme is a general-audience poetry reader and memorization tool featuring classical literature and user-imported texts. We do not knowingly collect personal information from anyone, including children under 13.',

      priv7Title: '7. Data Deletion',
      priv7Body:
        'Because all personal study data lives on your device, you stay in full control. You can delete individual poems or downloaded models inside the app, clear app storage in Android settings, uninstall the app, or clear site data in your browser settings.',

      priv8Title: '8. Changes to This Policy',
      priv8Body:
        'If future versions of Mneme introduce optional features that change how data is handled, this Privacy Policy will be updated at https://mneme-verse.github.io/privacy/ with a new effective date.',

      priv9Title: '9. Contact',
      priv9Body1:
        'For privacy questions, feedback, or support, contact the maintainer at:',
      priv9IssuesLabel: 'Or open an issue on GitHub:',
    },

    ru: {
      siteTitle: 'Mneme — Учите стихи наизусть офлайн',
      siteDesc:
        'Открытое приложение для заучивания стихов на Android и в браузере: интервальное повторение FSRS и 100% офлайн-распознавание декламации.',
      privacyPageTitle: 'Политика конфиденциальности — Mneme',
      privacyPageDesc:
        'Политика конфиденциальности Mneme: без аккаунтов, без рекламы, без аналитики и со 100% локальным распознаванием речи.',
      skipToContent: 'Перейти к содержимому',
      navPreview: 'Скриншоты',
      navHowItWorks: 'Как это работает',
      navFeatures: 'Возможности',
      navPrivacy: 'Приватность',
      navHome: 'О приложении',
      openWebApp: 'Открыть веб-версию',
      tryWebDemo: 'Попробовать веб-демо',
      downloadAndroid: 'Скачать APK для Android',
      toggleThemeAria: 'Переключить светлую и тёмную тему',
      langSwitchAria: 'Выбор языка',

      heroTitle: 'Учите стихи наизусть в спокойном ритме.',
      heroSubtitle:
        'Чтение без отвлекающих деталей, интервальное повторение FSRS и 100% офлайн-распознавание речи. Читайте вслух — Mneme отслеживает каждое слово прямо на устройстве.',
      heroNote: 'Open source (Apache-2.0) · Веб и Android APK · Скоро в Google Play',

      demoTitle: 'Всё бытие и сущее согласно',
      demoAuthor: 'Александр Блок · 17 мая 1901',
      demoPlay: 'Старт',
      demoPause: 'Пауза',
      demoReplay: 'Повтор',
      demoLegend: 'Пунктир = пропуск слова',
      demoMatchedUnit: 'верно',
      demoSkippedUnit: 'пропуск',
      demoFsrsLabel: 'Оценка FSRS',
      demoGradeAgain: 'Снова',
      demoGradeHard: 'Трудно',
      demoGradeGood: 'Хорошо',
      demoGradeEasy: 'Легко',
      demoControlAria: 'Интерактивная демонстрация декламации',

      previewEyebrow: 'Интерфейс',
      previewTitle: 'Две панели на компьютере, тишина на телефоне',
      previewLead:
        'Реальные снимки Mneme в книжной теме Classic. Переключайте RU/EN и светлую/тёмную тему в шапке, чтобы посмотреть все варианты.',
      previewDesktopAlt:
        'Двухпанельный интерфейс Mneme: слева результаты поиска по запросу «Зимнее утро», справа стихотворение Пушкина в окне чтения с антиквой',
      previewDesktopCaption:
        'Двухпанельный режим на компьютере: результаты поиска рядом с чистым окном чтения («Зимнее утро», А. С. Пушкин).',
      previewMobileAlt:
        'Мобильная библиотека Mneme с фильтрами и результатами поиска по запросу «Зимнее утро»',
      previewMobileCaption:
        'Мобильная библиотека: быстрые фильтры и мгновенный поиск по загруженной классике.',
      previewZoomDesktopAria: 'Увеличить скриншот десктоп-версии',
      previewZoomMobileAria: 'Увеличить скриншот мобильной версии',
      previewHint:
        'Нажмите на любой скриншот, чтобы рассмотреть его крупнее. Язык и тема меняются автоматически.',
      lightboxCloseAria: 'Закрыть полноразмерный скриншот',

      howEyebrow: 'Как это работает',
      howTitle: 'От первого чтения до свободного воспроизведения',
      howLead:
        'Без скучной зубрёжки и облачных аккаунтов — читайте любимые стихи вслух, а расписание повторений возьмёт на себя FSRS.',
      step1Title: 'Выберите стихотворение — или просто начните читать',
      step1Body:
        'Откройте классику из русской или английской библиотеки, добавьте свой текст или нажмите «Декламировать» и говорите без предварительного поиска.',
      step2Title: 'Мгновенная проверка слов офлайн',
      step2Body:
        'Локальная модель распознавания речи подсвечивает совпадения, пропуски и замены прямо во время чтения, а после можно прослушать запись.',
      step3Title: 'Закрепляйте с помощью FSRS',
      step3Body:
        'Строфы автоматически попадают в очередь интервального повторения. Повторяйте запланированное, прорабатывайте ошибки и открывайте подсказки по нажатию.',

      featuresEyebrow: 'Возможности',
      featuresTitle: 'Создано для вдумчивой работы со словом',
      featuresLead:
        'Всё, что нужно для живой поэтической памяти — удобно на телефоне, просторно на десктопе и полностью приватно.',
      feat1Title: '100% офлайн-декламация',
      feat1Body:
        'GigaAM v4 или Nemotron 3.5 работают локально через transcribe.cpp на Android и Linux и через sherpa-onnx WebAssembly в браузере. Поддерживается фонетическое сопоставление иноязычных вставок.',
      feat2Title: 'Интервальное повторение FSRS',
      feat2Body:
        'Учите по строфам или целиком: настраиваемый лимит новых фрагментов в день, постепенное скрытие букв, подсказка по тапу, голосовая проверка и самооценка.',
      feat3Title: 'Модульные библиотеки RU и EN',
      feat3Body:
        'Начинайте сразу с лёгкого каталога авторов и названий — тексты стихов подгружаются по мере чтения, а нужных авторов можно целиком сохранить офлайн.',
      feat4Title: 'Гибридный и смысловой поиск',
      feat4Body:
        'Ищите по названию, автору, точной цитате (офлайн полнотекстовый индекс FTS5) или настроению и теме (офлайн векторный поиск), сохраняя собственные фильтры.',
      feat5Title: 'Импорт и правка своих текстов',
      feat5Body:
        'Добавляйте любые стихотворения — вставка текста, файлы .txt/.md, импорт по URL или меню «Поделиться» на Android. Редактируйте текст без сброса прогресса по неизменённым строфам.',
      feat6Title: 'Спокойное чтение и приватность',
      feat6Body:
        'Темы Modern и книжная Classic, светлый и тёмный режимы, настройка размера антиквы, интерфейс RU/EN и двухпанельный режим — без аккаунтов, рекламы и телеметрии.',

      showcaseTitle: 'Попробуйте прямо сейчас',
      showcaseBody:
        'Можно попробовать демо прямо в браузере, но для лучших результатов установите приложение для Android.',

      attrEyebrow: 'Источники',
      attrTitle: 'На основе открытых поэтических корпусов',
      attrPoeTree:
        'Основу собраний составляет корпус PoeTree (Plecháč et al., 2025) под лицензией CC BY-SA 4.0 (Zenodo DOI: 10.5281/zenodo.17414036).',
      attrWikisource:
        'Дополнительные тексты на русском и английском получены из Русской и Английской Викитеки под лицензиями CC BY-SA 4.0 / общественное достояние через Wikimedia Enterprise.',
      attrDisclaimer:
        'Источник указывается прямо в окне чтения каждого стихотворения. Mneme — независимый проект, не связанный с командой PoeTree или Wikimedia Foundation и не одобренный ими.',

      footerLicense: 'Лицензия Apache-2.0',
      footerGitHub: 'GitHub',
      footerReleases: 'Релизы Android',
      footerPrivacy: 'Политика конфиденциальности',
      footerContact: 'mneme-verse@proton.me',

      privacyTitle: 'Политика конфиденциальности',
      privacyUpdated: 'Дата вступления в силу: 29 декабря 2026 г. · ID приложения: io.github.mneme_verse.mneme',
      privacySummaryLabel: 'Коротко',
      privacySummaryBody:
        'Mneme не собирает, не продаёт и не передаёт персональные данные. В приложении нет аккаунтов, рекламных SDK и счётчиков аналитики. Ваши записи голоса, прогресс обучения и добавленные стихи остаются на устройстве.',

      priv1Title: '1. Микрофон и офлайн-распознавание речи',
      priv1Body1:
        'Mneme запрашивает доступ к микрофону (разрешение Android RECORD_AUDIO или API микрофона браузера) только тогда, когда вы сами запускаете голосовой поиск или проверку декламации.',
      priv1Body2:
        'Всё распознавание речи выполняется на 100% локально на вашем устройстве с помощью transcribe.cpp (на Android и десктопе) или sherpa-onnx WebAssembly (в вебе). Аудиозаписи никогда не отправляются на серверы Mneme или третьих лиц. Записи для последующего прослушивания хранятся локально и удаляются или перезаписываются при завершении либо очистке сессии.',

      priv2Title: '2. Локальное хранение и резервные копии',
      priv2Body:
        'Прогресс заучивания, расписание интервального повторения, настройки, загруженные корпуса и ваши стихи хранятся локально:',
      priv2Item1:
        'Android: в приватном хранилище приложения (study.db и SharedPreferences). Для study.db и настроек включено стандартное резервное копирование Android Auto Backup и перенос на новое устройство; их можно отключить в системных настройках Android. Mneme также хранит небольшой локальный кольцевой буфер последних технических ошибок (diagnostics_log.json, до 50 записей, без текстов стихов, расшифровок, аудио и персональных данных) вне Android Auto Backup; его можно очистить в любой момент в разделе «Настройки → Диагностика», а отчёт о диагностике передаётся только если вы вручную выберете отправку по почте, через GitHub или в буфер обмена.',
      priv2Item2:
        'Web: локально в браузере через OPFS / IndexedDB, Cache Storage и localStorage. До 50 очищенных от личных данных записей технических ошибок также могут храниться локально в localStorage браузера (без текстов стихов, расшифровок и аудио; очищаются в разделе «Настройки → Диагностика»).',

      priv3Title: '3. Доступ к сети и сторонние загрузки',
      priv3Body:
        'Разрешение INTERNET используется исключительно для действий, которые инициирует пользователь, и обновлений открытых ресурсов:',
      priv3Item1:
        'Загрузка открытых поэтических корпусов, поисковых индексов и локальных моделей распознавания речи с Cloudflare R2, GitHub Releases или Hugging Face.',
      priv3Item2:
        'Загрузка веб-страницы только при явном использовании функции «Импорт по URL».',
      priv3Body2:
        'При обращении к этим ресурсам провайдеры хостинга получают стандартные метаданные HTTP-запросов (например, IP-адрес и User-Agent) согласно их собственным политикам конфиденциальности. У Mneme нет собственного сервера, собирающего пользовательские данные или профили.',

      priv4Title: '4. Фоновые службы, уведомления и напоминания',
      priv4Body:
        'На Android службы переднего плана и уведомления (FOREGROUND_SERVICE_MICROPHONE, FOREGROUND_SERVICE_DATA_SYNC, POST_NOTIFICATIONS) используются для того, чтобы запущенные пользователем сессии декламации и загрузки офлайн-ресурсов не прерывались при блокировке экрана или переключении приложений. Разрешения POST_NOTIFICATIONS, RECEIVE_BOOT_COMPLETED и необязательное SCHEDULE_EXACT_ALARM также применяются для локальных напоминаний об учёбе, которые пользователь включает самостоятельно и которые планируются на 100% на устройстве (без удалённых push-серверов); их содержимое скрывается на экране блокировки через приватный режим отображения уведомлений Android.',

      priv5Title: '5. Импортированные файлы и переданный текст',
      priv5Body:
        'Когда вы импортируете файл .txt или .md, вставляете текст или отправляете его в Mneme через меню «Поделиться», содержимое обрабатывается и сохраняется исключительно на вашем устройстве для личного изучения и никуда не передаётся.',

      priv6Title: '6. Конфиденциальность детей',
      priv6Body:
        'Mneme — инструмент для чтения и заучивания классической поэзии и пользовательских текстов для широкой аудитории. Мы сознательно не собираем персональные данные никаких пользователей, включая детей младше 13 лет.',

      priv7Title: '7. Удаление данных',
      priv7Body:
        'Поскольку все учебные данные хранятся на вашем устройстве, вы полностью контролируете их. Можно удалять отдельные стихи или модели внутри приложения, очистить данные приложения в настройках Android, удалить приложение либо очистить данные сайта в браузере.',

      priv8Title: '8. Изменения политики',
      priv8Body:
        'Если в будущих версиях Mneme появятся необязательные функции, меняющие порядок работы с данными, эта страница на https://mneme-verse.github.io/privacy/ будет обновлена с указанием новой даты.',

      priv9Title: '9. Контакты',
      priv9Body1:
        'По вопросам конфиденциальности, обратной связи и поддержки пишите на:',
      priv9IssuesLabel: 'Или откройте issue на GitHub:',
    },
  };

  var DEMO_STANZAS = {
    en: [
      ['Once', 'upon', 'a', 'midnight', 'dreary,', 'while', 'I', 'pondered,', 'weak', 'and', 'weary,'],
      ['Over', 'many', 'a', 'quaint', 'and', 'curious', 'volume', 'of', 'forgotten', 'lore—'],
      ['While', 'I', 'nodded,', 'nearly', 'napping,', 'suddenly', 'there', 'came', 'a', 'tapping,'],
      ['As', 'of', 'some', 'one', 'gently', 'rapping,', 'rapping', 'at', 'my', 'chamber', 'door.'],
    ],
    ru: [
      ['Всё', 'бытие', 'и', 'сущее', 'согласно'],
      ['В', 'великой,', 'непрестанной', 'тишине.'],
      ['Смотри', 'туда', 'участно,', 'безучастно, —'],
      ['Мне', 'всё', 'равно —', 'вселенная', 'во', 'мне.'],
    ],
  };

  var SKIPPED_INDEX = { en: 16, ru: 10 };

  function detectLang() {
    var params = new URLSearchParams(window.location.search);
    var queryLang = params.get('lang');
    if (queryLang === 'ru' || queryLang === 'en') {
      return queryLang;
    }
    try {
      var saved = window.localStorage.getItem(LANG_STORAGE_KEY);
      if (saved === 'ru' || saved === 'en') {
        return saved;
      }
    } catch (_) {}
    var langs = navigator.languages && navigator.languages.length
      ? navigator.languages
      : [navigator.language || 'en'];
    for (var i = 0; i < langs.length; i++) {
      if (String(langs[i]).toLowerCase().indexOf('ru') === 0) {
        return 'ru';
      }
    }
    return 'en';
  }

  function detectTheme() {
    try {
      var saved = window.localStorage.getItem(THEME_STORAGE_KEY);
      if (saved === 'light' || saved === 'dark') {
        return saved;
      }
    } catch (_) {}
    return window.matchMedia &&
      window.matchMedia('(prefers-color-scheme: dark)').matches
      ? 'dark'
      : 'light';
  }

  var currentLang = detectLang();
  var currentTheme = detectTheme();
  var demoWordNodes = [];
  var demoStep = 0;
  var demoTimer = null;
  var demoPlaying = false;
  var prefersReducedMotion =
    window.matchMedia &&
    window.matchMedia('(prefers-reduced-motion: reduce)').matches;

  var activeLightboxShot = null;

  function updateScreenshots() {
    var base = 'assets/screenshots/';
    var desktopImg = document.getElementById('shot-desktop');
    var mobileImg = document.getElementById('shot-mobile');
    if (desktopImg) {
      desktopImg.setAttribute('src', base + 'desktop-' + currentLang + '-' + currentTheme + '.webp');
    }
    if (mobileImg) {
      mobileImg.setAttribute('src', base + 'mobile-' + currentLang + '-' + currentTheme + '.webp');
    }
    var dialog = document.getElementById('screenshot-lightbox');
    if (dialog && dialog.open && activeLightboxShot) {
      syncLightboxContent(activeLightboxShot);
    }
  }

  function syncLightboxContent(shotKind) {
    var dict = TRANSLATIONS[currentLang];
    var sourceImg = document.getElementById(shotKind === 'mobile' ? 'shot-mobile' : 'shot-desktop');
    var lightboxImg = document.getElementById('lightbox-img');
    var lightboxCaption = document.getElementById('lightbox-caption');
    if (sourceImg && lightboxImg) {
      lightboxImg.setAttribute('src', sourceImg.getAttribute('src') || '');
      lightboxImg.setAttribute('alt', sourceImg.getAttribute('alt') || '');
    }
    if (lightboxCaption) {
      lightboxCaption.textContent =
        shotKind === 'mobile' ? dict.previewMobileCaption : dict.previewDesktopCaption;
    }
  }

  function applyTheme(theme) {
    currentTheme = theme === 'dark' ? 'dark' : 'light';
    document.documentElement.setAttribute('data-theme', currentTheme);
    try {
      window.localStorage.setItem(THEME_STORAGE_KEY, currentTheme);
    } catch (_) {}
    var themeBtn = document.getElementById('theme-toggle');
    if (themeBtn) {
      themeBtn.setAttribute(
        'aria-pressed',
        currentTheme === 'dark' ? 'true' : 'false'
      );
    }
    updateScreenshots();
  }

  function renderDemoStanza() {
    var container = document.getElementById('demo-stanza');
    if (!container) return;
    container.textContent = '';
    demoWordNodes = [];
    var lines = DEMO_STANZAS[currentLang] || DEMO_STANZAS.en;
    for (var l = 0; l < lines.length; l++) {
      var lineEl = document.createElement('span');
      lineEl.className = 'poem-line';
      var words = lines[l];
      for (var w = 0; w < words.length; w++) {
        var span = document.createElement('span');
        span.className = 'word';
        span.textContent = words[w];
        lineEl.appendChild(span);
        demoWordNodes.push(span);
        if (w < words.length - 1) {
          lineEl.appendChild(document.createTextNode(' '));
        }
      }
      container.appendChild(lineEl);
    }
    if (prefersReducedMotion) {
      demoStep = demoWordNodes.length;
      updateDemoVisuals();
      demoPlaying = false;
      updateDemoButton();
    } else {
      demoStep = 0;
      updateDemoVisuals();
      startDemo();
    }
  }

  function updateDemoVisuals() {
    if (!demoWordNodes.length) return;
    var skipIdx = SKIPPED_INDEX[currentLang];
    var matched = 0;
    var skipped = 0;
    for (var i = 0; i < demoWordNodes.length; i++) {
      var node = demoWordNodes[i];
      node.className = 'word';
      if (i < demoStep) {
        if (i === skipIdx) {
          node.className = 'word is-skipped';
          skipped++;
        } else {
          node.className = 'word is-matched';
          matched++;
        }
      } else if (i === demoStep && demoStep < demoWordNodes.length) {
        node.className = 'word is-active';
      }
    }
    var matchedEl = document.getElementById('demo-matched-count');
    var skippedEl = document.getElementById('demo-skipped-count');
    var dict = TRANSLATIONS[currentLang];
    if (matchedEl) {
      matchedEl.textContent = matched + ' ' + dict.demoMatchedUnit;
    }
    if (skippedEl) {
      skippedEl.textContent = skipped + ' ' + dict.demoSkippedUnit;
    }
  }

  function stopDemo() {
    if (demoTimer !== null) {
      window.clearInterval(demoTimer);
      demoTimer = null;
    }
    demoPlaying = false;
    updateDemoButton();
  }

  function startDemo() {
    if (!demoWordNodes.length) return;
    stopDemo();
    if (demoStep >= demoWordNodes.length) {
      demoStep = 0;
    }
    demoPlaying = true;
    updateDemoButton();
    updateDemoVisuals();
    demoTimer = window.setInterval(function () {
      if (demoStep >= demoWordNodes.length) {
        stopDemo();
        return;
      }
      demoStep++;
      updateDemoVisuals();
    }, 340);
  }

  function updateDemoButton() {
    var btn = document.getElementById('demo-play-toggle');
    var label = document.getElementById('demo-play-label');
    if (!btn || !label) return;
    var dict = TRANSLATIONS[currentLang];
    if (demoPlaying) {
      label.textContent = dict.demoPause;
      btn.setAttribute('aria-pressed', 'true');
    } else if (demoStep >= demoWordNodes.length && demoWordNodes.length > 0) {
      label.textContent = dict.demoReplay;
      btn.setAttribute('aria-pressed', 'false');
    } else {
      label.textContent = dict.demoPlay;
      btn.setAttribute('aria-pressed', 'false');
    }
  }

  function applyLang(lang) {
    currentLang = lang === 'ru' ? 'ru' : 'en';
    var dict = TRANSLATIONS[currentLang];
    document.documentElement.lang = currentLang;
    try {
      window.localStorage.setItem(LANG_STORAGE_KEY, currentLang);
    } catch (_) {}

    var pageType = document.body.getAttribute('data-page') || 'home';
    document.title =
      pageType === 'privacy' ? dict.privacyPageTitle : dict.siteTitle;
    var metaDesc = document.querySelector('meta[name="description"]');
    if (metaDesc) {
      metaDesc.setAttribute(
        'content',
        pageType === 'privacy' ? dict.privacyPageDesc : dict.siteDesc
      );
    }

    var textNodes = document.querySelectorAll('[data-i18n]');
    for (var i = 0; i < textNodes.length; i++) {
      var el = textNodes[i];
      var key = el.getAttribute('data-i18n');
      if (key && Object.prototype.hasOwnProperty.call(dict, key)) {
        el.textContent = dict[key];
      }
    }

    var ariaNodes = document.querySelectorAll('[data-i18n-aria]');
    for (var j = 0; j < ariaNodes.length; j++) {
      var ael = ariaNodes[j];
      var akey = ael.getAttribute('data-i18n-aria');
      if (akey && Object.prototype.hasOwnProperty.call(dict, akey)) {
        ael.setAttribute('aria-label', dict[akey]);
      }
    }

    var altNodes = document.querySelectorAll('[data-i18n-alt]');
    for (var k = 0; k < altNodes.length; k++) {
      var altEl = altNodes[k];
      var altKey = altEl.getAttribute('data-i18n-alt');
      if (altKey && Object.prototype.hasOwnProperty.call(dict, altKey)) {
        altEl.setAttribute('alt', dict[altKey]);
      }
    }

    var enBtn = document.getElementById('lang-en');
    var ruBtn = document.getElementById('lang-ru');
    if (enBtn) enBtn.setAttribute('aria-pressed', currentLang === 'en' ? 'true' : 'false');
    if (ruBtn) ruBtn.setAttribute('aria-pressed', currentLang === 'ru' ? 'true' : 'false');

    updateScreenshots();
    renderDemoStanza();
    updateDemoButton();
  }

  function init() {
    applyTheme(currentTheme);
    applyLang(currentLang);

    var enBtn = document.getElementById('lang-en');
    var ruBtn = document.getElementById('lang-ru');
    if (enBtn) {
      enBtn.addEventListener('click', function () {
        applyLang('en');
      });
    }
    if (ruBtn) {
      ruBtn.addEventListener('click', function () {
        applyLang('ru');
      });
    }

    var themeBtn = document.getElementById('theme-toggle');
    if (themeBtn) {
      themeBtn.addEventListener('click', function () {
        applyTheme(currentTheme === 'dark' ? 'light' : 'dark');
      });
    }

    var demoToggle = document.getElementById('demo-play-toggle');
    if (demoToggle) {
      demoToggle.addEventListener('click', function () {
        if (demoPlaying) {
          stopDemo();
        } else {
          startDemo();
        }
      });
    }

    var dialog = document.getElementById('screenshot-lightbox');
    var closeBtn = document.getElementById('lightbox-close');
    var triggers = document.querySelectorAll('[data-lightbox-shot]');
    if (dialog && typeof dialog.showModal === 'function') {
      for (var t = 0; t < triggers.length; t++) {
        (function (btn) {
          btn.addEventListener('click', function () {
            activeLightboxShot = btn.getAttribute('data-lightbox-shot') || 'desktop';
            syncLightboxContent(activeLightboxShot);
            dialog.showModal();
          });
        })(triggers[t]);
      }
      if (closeBtn) {
        closeBtn.addEventListener('click', function () {
          dialog.close();
        });
      }
      dialog.addEventListener('click', function (event) {
        if (event.target === dialog) {
          dialog.close();
        }
      });
      dialog.addEventListener('close', function () {
        activeLightboxShot = null;
      });
    }
  }

  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', init);
  } else {
    init();
  }
})();
