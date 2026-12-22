# Localization

Dayline's texts live in String Catalogs (`*.xcstrings`), one per feature, with English as the
source language. The app follows the system's preferred language for Dayline (Settings ›
Dayline › Language on iPhone, System Settings › General › Language & Region › Applications on
the Mac); there is no language switch in the app.

## Languages

`scripts/l10n/languages.json` lists them:

- The current build includes English, German, Simplified Chinese (`zh-Hans`, issue #80),
  Spanish (`es`), French (`fr`), Italian (`it`), Brazilian Portuguese (`pt-BR`), Japanese (`ja`),
  Korean (`ko`), Traditional Chinese (`zh-Hant`), Arabic (`ar`), Hindi (`hi`), Russian
  (`ru`), Turkish (`tr`), Dutch (`nl`) and Polish (`pl`).
- **Planned**: none at the moment. A planned language is never in a catalog. A language
  moves to shipped only together with its complete translation: Xcode builds every language
  any catalog contains, and a half-translated one would show a mix of it and English.
- **pendingCatalogs**: while a shipped language is added slice by slice, the catalogs it is
  not in yet. Those screens show English. A catalog is translated whole, never in part.
- **internalCatalogs** (DesignLab, Labs) are not in the Release app and are not required.

## Checks

`scripts/ci/localization_coverage.py` runs in lint (`scripts/ci/lint.sh`) and fails on a
shipped language missing from a catalog, a placeholder that changes position or type, a
plural category the language doesn't have (or misses one it needs, such as Russian `few`),
an App Shortcut phrase without `${applicationName}`, a state other than `translated`, an
empty text, and a planned or unknown language in a catalog. `--report` prints the coverage
of every language per catalog.

`scripts/ci/intent_texts.py` separately refuses "Apple" in any language of an App Intent text
(ITMS-90626).

Run `ProductNameTests` and `LocalizationTests` with SwiftPM too. Review each new use of
OpenTodo before adding a phrase to the product name test. Dayline is the app, while
OpenTodo names the server, web client or project.

## Adding translations

Translate into a JSON file `{key: text}` per catalog (a plural entry as
`{"one": …, "other": …}` with the language's categories), then:

```sh
python3 scripts/l10n/catalog_text.py export <catalog> de      # English, German and comments
python3 scripts/l10n/catalog_text.py apply <catalog> <language> <file.json>
python3 scripts/ci/localization_coverage.py --report
```

`apply` inserts the language as text in each entry, in the layout the file already uses, so
Xcode's next save and the diff show only the new language.

On the Watch and widgets, “As of %@” shows when the list last updated. The value can
include a day and a time. The same move confirmation appears for one task or a selection
of tasks, so use wording that works for both. In the When catalog, the placeholder in
“Moved to %@” is a date. In the app and Mac catalogs, it names a destination.

Conventions for Simplified Chinese: Apple's zh-Hans terms (存储 Save, 拷贝 Copy, 设置
Settings, 快捷指令 Shortcuts, 聚焦搜索 Spotlight), a space between Chinese and Latin
letters or numbers (`%lld 个任务`, `OpenTodo 服务器`), full-width punctuation, and the
feature names 任务 task, 项目 project, 分区 section, 标签 label, 收件箱 Inbox, 今天 Today,
即将到来 Upcoming, 某天 Someday, 今晚 This Evening, 截止日期 deadline, 时间 When,
地点 Where. Product names (Dayline, OpenTodo, Ramble, Cloudflare) stay as they are.

Conventions for Spanish: neutral Spanish with tú, Apple's es terms (Ajustes Settings,
Ajustes del Sistema on the Mac, Atajos Shortcuts, Spotlight, llavero Keychain, globos
badges, combinación de teclas keyboard shortcut, Mapas de Apple), and the feature names
tarea task, proyecto project, sección section, etiqueta label, Entrada Inbox, Hoy Today,
Próximo Upcoming, Algún día Someday, Esta noche This Evening, fecha límite deadline,
Cuándo When, Dónde Where, Añadido rápido Quick Add, Entrada rápida Quick Entry, franja de
tiempo time sector. A done task is *completada* (feminine, after *tarea*). OpenTodo's own
web app terms that the user must find there (Settings › Integrations › API tokens, Full
access) and the English repeat-rule grammar stay in English.

Conventions for French: vous, Apple's fr terms (Réglages Settings, Réglages Système and
Ouverture on the Mac, Raccourcis Shortcuts, Spotlight, trousseau Keychain, pastilles
badges, raccourci clavier, Plans for Apple Maps, Pile intelligente Smart Stack), French
punctuation (« » with a no-break space inside, a no-break space before : ; ? !) and the
feature names tâche task (a done task is *terminée*), projet project, section, étiquette
label, boîte de réception Inbox, Aujourd’hui Today, À venir Upcoming, Un jour Someday,
Ce soir This Evening, échéance deadline, Quand When, Où Where, ajout rapide Quick Add,
saisie rapide Quick Entry, période time sector. The same web app terms and repeat-rule
grammar as in Spanish stay in English.

Conventions for Italian: tu, Apple's it terms (Impostazioni Settings, Impostazioni di
Sistema and Elementi login on the Mac, Comandi Rapidi Shortcuts, Spotlight, portachiavi
Keychain, badge, abbreviazione da tastiera keyboard shortcut, Mappe for Apple Maps,
Inspector), and the feature names attività task (a done task is *completata*; the
server's activity log is *attività recente* so it never reads as tasks), progetto
project, sezione section, etichetta label, In arrivo Inbox, Oggi Today, In programma
Upcoming, Un giorno Someday, Stasera This Evening, scadenza deadline, Quando When, Dove
Where, aggiunta rapida Quick Add, Inserimento rapido Quick Entry, periodo time sector.

Conventions for Brazilian Portuguese: você, Apple's pt-BR terms (Ajustes Settings, Ajustes
do Sistema and Itens de Início on the Mac, Atalhos Shortcuts, Spotlight, Chaves Keychain,
indicadores badges, atalho de teclado, Mapas for Apple Maps, Pilha Inteligente Smart Stack,
Inspetor), iniciar sessão / sair for sign in / sign out, and the feature names tarefa task
(a done task is *concluída*), projeto project, seção section, etiqueta label, Entrada Inbox,
Hoje Today, Próximas Upcoming, Algum Dia Someday, Esta Noite This Evening, prazo deadline,
Quando When, Onde Where, Adição Rápida Quick Add, Entrada Rápida Quick Entry, período time
sector. Ordinal weekdays count occurrences of the weekday in a month. Use “primeira
ocorrência” to accommodate weekday names of either gender. The same web app terms and
repeat-rule grammar as in Spanish stay in English.

Conventions for Japanese: polite です／ます sentences and short labels, Apple's ja terms
(設定 Settings, システム設定 and ログイン項目 on the Mac, ショートカット Shortcuts, Spotlight,
キーチェーン Keychain, バッジ badges, キーボードショートカット, マップ / Apple マップ, スマート
スタック Smart Stack, インスペクタ, App for “app”), サインイン / サインアウト, full-width
punctuation and 「」 quotes, a space between Japanese and Latin words (`Dayline を開く`) but
none before a counter (`%lld件`), and the feature names タスク task (完了にする to complete,
完了済み done, 未完了にする to reopen), プロジェクト project, セクション section, ラベル label,
受信箱 Inbox, 今日 Today, 予定 Upcoming, いつか Someday, 今夜 This Evening, 期日 due date,
締め切り deadline, 日時 When, 場所 Where, クイック追加 Quick Add, クイック入力 Quick Entry,
期間 time sector. Japanese has only the `other` plural form. The same web app terms and
repeat-rule grammar as in Spanish stay in English.

Conventions for Korean: polite 합니다／하세요 sentences and noun-ending labels (`동기화 안 됨`),
Apple's ko terms (설정 Settings, 시스템 설정 and 로그인 항목 on the Mac, 단축어 Shortcuts,
Spotlight, 키체인 Keychain, 배지 badges, 키보드 단축키, 지도 / Apple 지도, 스마트 스택 Smart
Stack, 인스펙터, 실행 취소 / 실행 복귀 Undo / Redo, 미리 알림 reminder), 로그인 / 로그아웃,
‘ ’ quotes with particles such as 을(를) after a placeholder, and the feature names 할 일 task
(완료하기 to complete, 완료됨 done, 미완료로 표시 to reopen), 프로젝트 project, 섹션 section,
레이블 label, 수신함 Inbox, 오늘 Today, 예정 Upcoming, 언젠가 Someday, 오늘 저녁 This Evening,
기한 due date, 마감일 deadline, 일정 When, 장소 Where, 빠른 추가 Quick Add, 빠른 입력 Quick
Entry, 기간 time sector. Korean has only the `other` plural form. The same web app terms and
repeat-rule grammar as in Spanish stay in English.

Conventions for Traditional Chinese: terms natural in Taiwan and Apple's zh-Hant (Taiwan)
terms (設定 Settings, 系統設定 and 登入項目 on the Mac, 捷徑 Shortcuts, Spotlight, 鑰匙圈
Keychain, 標記 badges, 鍵盤快速鍵, 地圖 / Apple 地圖, 智慧型堆疊 Smart Stack, 檢閱器 Inspector,
拷貝 Copy, 儲存 Save, 還原 / 重做 Undo / Redo, 回復 to restore a deleted or archived item),
帳號 account, 裝置 device, 伺服器 server, 權杖 token, 登入 / 登出, 你 for the user, full-width
punctuation and 「」 quotes, a space between Chinese and Latin letters or numbers as in
zh-Hans, and the feature names 任務 task (完成 to complete, 已完成 done, 標示為未完成 to
reopen), 專案 project, 區段 section, 標籤 label, 收件匣 Inbox, 今天 Today, 即將到來 Upcoming,
某天 Someday, 今晚 This Evening, 到期日 due date, 截止日期 deadline, 時間 When, 地點 Where,
快速新增 Quick Add, 快速輸入 Quick Entry, 時段 time sector. Chinese has only the `other`
plural form. The same web app terms and repeat-rule grammar as in Spanish stay in English.

Conventions for Arabic: Modern Standard Arabic, written right to left, with verbal nouns for
buttons and commands (إضافة مهمة, فتح الإعدادات, إلغاء) and imperatives in App Shortcut
phrases, Apple's ar terms (الإعدادات Settings, إعدادات النظام and عناصر تسجيل الدخول on the
Mac, الاختصارات Shortcuts, Spotlight, سلسلة المفاتيح Keychain, الشارات badges, اختصار لوحة
المفاتيح, الخرائط / خرائط Apple, المكدس الذكي Smart Stack, المفتش Inspector, تراجع / إعادة
Undo / Redo, زر الإجراء Action Button), تسجيل الدخول / تسجيل الخروج, Arabic punctuation
(، ؛ ؟) and «» quotes, Latin product names and placeholders left as they are inside the
Arabic text, and the feature names مهمة task (إكمال to complete, مكتملة done, وضع علامة
كغير مكتملة to reopen), مشروع project, قسم section, تصنيف label, صندوق الوارد Inbox, اليوم
Today, القادمة Upcoming, يومًا ما Someday, هذا المساء This Evening, تاريخ الاستحقاق due date,
الموعد النهائي deadline, متى When, أين Where, الإضافة السريعة Quick Add, الإدخال السريع Quick
Entry, الفترة الزمنية time sector. Every plural entry has all six forms (`zero`, `one`, `two`,
`few`, `many`, `other`); a count outside a plural entry is written so it needs no agreement
(`المكتملة: %lld`, `%lld من المهام`). A monthly weekday rule reads “كل شهر في %@ الأول”, the
first such weekday of the month. The same web app terms and repeat-rule grammar as in Spanish
stay in English.

Conventions for Hindi: Devanagari with the English loanwords Apple's hi interface uses, आप
and polite imperatives (जोड़ें, खोलें, रद्द करें), Apple's hi terms (सेटिंग्ज़ Settings, सिस्टम
सेटिंग्ज़ and लॉगिन आइटम on the Mac, शॉर्टकट्स Shortcuts, Spotlight, कीचेन Keychain, बैज
badges, कीबोर्ड शॉर्टकट, मैप्स / Apple मैप्स, स्मार्ट स्टैक Smart Stack, इंस्पेक्टर Inspector,
पूर्ववत् करें / फिर से करें Undo / Redo, ऐक्शन बटन Action Button, सूचनाएँ notifications),
साइन इन / साइन आउट, the danda (।) at the end of a sentence and “ ” quotes, and the feature
names कार्य task (पूरा करें to complete, पूरा हुआ done, अधूरा मार्क करें to reopen), प्रोजेक्ट
project, सेक्शन section, लेबल label, इनबॉक्स Inbox, आज Today, आगामी Upcoming, किसी दिन
Someday, आज शाम This Evening, नियत तिथि due date, डेडलाइन deadline, कब When, कहाँ Where,
क्विक ऐड Quick Add, क्विक एंट्री Quick Entry, समय खंड time sector. Hindi's `one` form also
covers 0, so it keeps `%lld`. A monthly weekday rule reads “हर महीने पहले %@ को”, the first
such weekday of the month. The same web app terms and repeat-rule grammar as in Spanish stay
in English.

Conventions for Russian: вы (lowercase) and polite imperatives (Откройте, Повторите попытку),
infinitives for buttons and commands (Добавить задачу, Открыть Настройки), Apple's ru terms
(Настройки Settings, Системные настройки and Объекты входа on the Mac, Быстрые команды
Shortcuts, Spotlight, связка ключей Keychain, наклейки badges, сочетание клавиш keyboard
shortcut, Карты / Apple Карты, смарт-стопка Smart Stack, инспектор Inspector, Отменить /
Повторить Undo / Redo, кнопка действия Action Button, учетная запись account, офлайн /
онлайн), войти / выйти, «» quotes („“ inside them), е rather than ё, and the feature names
задача task (Выполнить to complete, выполнено done, Отметить как невыполненную to reopen),
проект project, раздел section, метка label, Входящие Inbox, Сегодня Today, Предстоящие
Upcoming, Когда-нибудь Someday, Этот вечер This Evening, срок due date, крайний срок deadline,
Когда When, Где Where, быстрое добавление Quick Add, быстрый ввод Quick Entry, период time
sector. Plural entries have `one`, `few`, `many` and `other` (`other` takes the genitive
singular for fractions, `%lld задачи`). A count outside a plural entry is written so it needs no
agreement (`Выполнено: %lld`, `Раз в %lld дн.`). A notification title about a member avoids the
gendered past tense (`%@: задача выполнена`). Weekday names come in the nominative and month
names in the genitive, so an ordinal weekday rule names the occurrence instead of agreeing
with the weekday: “Каждый месяц: %@, первый раз за месяц”, “Каждый год: %1$@, первый раз в
течение %2$@”. The same web app terms and repeat-rule grammar as in Spanish stay in English.

Conventions for Turkish: siz and polite imperatives in sentences (Açın, Yeniden deneyin),
short imperatives on buttons and commands (Görev Ekle, Ayarlar’ı Aç, Vazgeç), Apple's tr terms
(Ayarlar Settings, Sistem Ayarları and Giriş Öğeleri on the Mac, Kestirmeler Shortcuts,
Spotlight, Anahtar Zinciri Keychain, rozetler badges, klavye kısayolu, Harita / Apple Harita,
Akıllı Yığın Smart Stack, Denetçi Inspector, Geri Al / Yinele Undo / Redo, Eylem düğmesi Action
Button, aygıt device, eşzamanlama sync, belirteç token), Giriş Yap / Çıkış Yap, “ ” quotes, an
apostrophe before a suffix on a name (Dayline’ı, Bugün’e), and the feature names görev task
(Tamamla to complete, tamamlandı done, Tamamlanmadı Olarak İşaretle to reopen), proje project,
bölüm section, etiket label, Gelen Kutusu Inbox, Bugün Today, Yaklaşan Upcoming, Bir Gün
Someday, Bu Akşam This Evening, bitiş tarihi due date, son tarih deadline, Ne Zaman When,
Nerede Where, Hızlı Ekle Quick Add, Hızlı Giriş Quick Entry, zaman dilimi time sector. A noun
after a number stays singular, so both plural forms read the same (`%lld görev`). A
placeholder never takes a suffix, whose vowel would depend on the value: the suffix goes on a
fixed word instead (`%@ projesine`, `%@ tarihine kadar`) or the value follows a colon
(`Taşındı: %@`). Ordinal weekday rules read “Her ayın ilk %@ günü” and “Her yıl %2$@ ayının ilk
%1$@ günü”. The same web app terms and repeat-rule grammar as in Spanish stay in English.

Conventions for Dutch: je / jij, imperatives for buttons and commands as Apple's nl interface
writes them (Voeg taak toe, Open Instellingen, Annuleer, Bewaar, Verwijder, Gereed), Apple's nl
terms (Instellingen Settings, Systeeminstellingen and Inlogonderdelen on the Mac, Opdrachten
Shortcuts, Spotlight, sleutelhanger Keychain, badges, toetscombinatie keyboard shortcut,
Kaarten / Apple Kaarten, slimme stapel Smart Stack, infovenster Inspector, Herstel / Opnieuw
Undo / Redo, actieknop Action Button, navigatiekolom sidebar, bewaren to save), inloggen /
uitloggen, “ ” quotes, and the feature names taak task (Voltooi to complete, voltooid done,
Markeer als niet voltooid to reopen), project, sectie section, label, Inbox, Vandaag Today,
Binnenkort Upcoming, Ooit Someday, Vanavond This Evening, vervaldatum due date, deadline,
Wanneer When, Waar Where, Snel toevoegen Quick Add, Snelle invoer Quick Entry, tijdvak time
sector. “It may have been deleted on another device” stays neutral (“Mogelijk is dit …”),
since the item can be a task (de) or a label (het). The same web app terms and repeat-rule
grammar as in Spanish stay in English.

Conventions for Polish: ty forms with Twój / Ciebie capitalised, imperatives for buttons and
commands (Dodaj zadanie, Otwórz Ustawienia, Anuluj, Zachowaj), Apple's pl terms (Ustawienia
Settings, Ustawienia systemowe and Rzeczy otwierane podczas logowania on the Mac, Skróty
Shortcuts, Spotlight, pęk kluczy Keychain, plakietki badges, skrót klawiszowy, Mapy / Mapy
Apple, Inteligentny stos Smart Stack, inspektor Inspector, Cofnij / Przywróć Undo / Redo,
przycisk czynności Action Button, zachowaj to save, uaktualnij to update), zaloguj się /
wyloguj się, „” quotes, and the feature names zadanie task (Ukończ to complete, ukończone
done, Oznacz jako nieukończone to reopen), projekt project, sekcja section, etykieta label,
Skrzynka odbiorcza Inbox, Dzisiaj Today, Nadchodzące Upcoming, Kiedyś Someday, Dziś wieczorem
This Evening, termin due date, ostateczny termin deadline, Kiedy When, Gdzie Where, Szybkie
dodawanie Quick Add, Szybki wpis Quick Entry, przedział czasu time sector, wystąpienie
occurrence. Plural entries have `one`, `few`, `many` and `other`. A count outside a plural
entry is written so it needs no agreement (`Ukończone: %lld`, `Co %lld tyg.`). Text about the
user avoids gendered past forms and participles (`Nie zalogowano`, `Logowanie jest nadal
aktywne`, `%@: zadanie ukończone`). Weekday names come in the nominative and month names in
the genitive, so an ordinal weekday rule names the occurrence: “Co miesiąc: %@, pierwsze
wystąpienie w miesiącu”, “Co roku: %1$@, pierwsze wystąpienie w ciągu %2$@”. The same web app
terms and repeat-rule grammar as in Spanish stay in English.

## Help and demo data

The [27 offline articles](help/README.md) and onboarding demo follow the interface
language in English, German, Simplified Chinese, Traditional Chinese, Spanish, French,
Italian, Brazilian Portuguese, Japanese, Korean, Arabic, Hindi, Russian, Turkish, Dutch
and Polish. Other languages fall back to English.

An explicit Chinese script takes priority. When only a region is available, Taiwan,
Hong Kong and Macao use Traditional Chinese. Mainland China and Singapore use
Simplified Chinese. All Portuguese locales use Brazilian Portuguese.

The demo keeps the same dates, task relationships and links in every language. Linked
blog posts are in German. Automated sample fixtures remain in English and German.

Quick Add's local parser recognizes English and German date expressions. The translated
guides keep working expressions in the examples and translate the surrounding instructions
and project names. `HelpGuideTests` checks the examples against the parser.
