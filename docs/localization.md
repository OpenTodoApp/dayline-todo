# Localization

Dayline's texts live in String Catalogs (`*.xcstrings`), one per feature, with English as the
source language. The app follows the system's preferred language for Dayline (Settings ›
Dayline › Language on iPhone, System Settings › General › Language & Region › Applications on
the Mac); there is no language switch in the app.

## Languages

`scripts/l10n/languages.json` lists them:

- **Shipped**: English, German, Simplified Chinese (`zh-Hans`, issue #80) Spanish (`es`), French (`fr`), Italian (`it`) and Brazilian Portuguese (`pt-BR`).
- **Planned**: ja, ko, zh-Hant, ar, hi, ru, tr, nl, pl. None of them is in a
  catalog yet. A language moves to shipped only together with its complete translation:
  Xcode builds every language any catalog contains, and a half-translated one would show a
  mix of it and English.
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
sector. A monthly weekday rule reads “Todo mês, segunda-feira da primeira semana”, so the
weekday's gender never matters. The same web app terms and repeat-rule grammar as in Spanish
stay in English.

## Not localized

- Dayline Help articles (`OpenTodoFeatures/Help/Guide`) exist in English and German only;
  other languages see English.
- The demo data and fixtures are English or German.
- Quick Add's local date grammar reads English and German, as the server's does.
