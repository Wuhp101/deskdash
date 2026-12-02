# Translating deskdash Widgets

The desktop widgets, deskdash Widgets.app and the widgets' Edit sheets take their words from strings tables, one folder
per language:

```
Widget/Words/
  en.lproj/Localizable.strings        English (and Localizable.stringsdict: its plurals)
  zh-Hant.lproj/Localizable.strings   Traditional Chinese (Taiwan)
  ja.lproj/Localizable.strings        Japanese (machine-drafted, waiting for a native speaker's review)
```

Adding a language is adding a folder: no code changes. The build scripts copy every folder into the app and the
widget extension, and the app's General tab lists every language there is a table for.

The dock screen's own dashboard (`deskdash` without `widgets`) has its words elsewhere (`Sources/deskdash/L10n.swift`)
and stays in English and Traditional Chinese.

## Adding a language

1. Copy `Widget/Words/en.lproj` to `Widget/Words/<code>.lproj`, where `<code>` is the language as macOS names it:
   `ja`, `ko`, `de`, `fr`, `es`, `zh-Hans` (Simplified Chinese), `pt-BR`.
2. In `Localizable.strings`, translate each value (the right side). Never change a key (the left side): it is the
   English the code looks up.
3. Set the two lines at the top: `"@locale"`, the locale its dates and numbers use (`de-DE`, `ko-KR`), and `"@name"`,
   the language's name in itself (`Deutsch`, `한국어`), as the app's language menu shows it.
4. Plurals: English keeps "1 day" / "4 days" in `Localizable.stringsdict`. A language with one form (Chinese,
   Japanese, Korean) needs no `.stringsdict`: put those keys in `Localizable.strings` like any other. A language with
   other forms copies the `.stringsdict` and fills in the forms its rules have (`one`, `few`, `many`, `other`...).
5. Run `swift test --filter WordsTests`: it fails on a key your table lacks or has extra, and on a value whose
   placeholders do not match its key's.
6. See it: render the widgets and the app in your language, and look at every picture. Widgets are small, and a
   translation that does not fit is cut off.

   ```sh
   sh -c '. scripts/widget-sources.sh; xcrun swiftc -D SNAPSHOT -parse-as-library Widget/Extension/*.swift $WIDGET_SHARED Widget/snapshot.swift -o /tmp/widget-snapshot'
   /tmp/widget-snapshot /tmp/widgets --language <code>
   /tmp/widget-snapshot /tmp/widgets-empty --language <code> --no-feed
   sh -c '. scripts/widget-sources.sh; xcrun swiftc -D SNAPSHOT -parse-as-library Widget/Host/*.swift $WIDGET_SHARED Widget/welcome-snapshot.swift -o /tmp/welcome-snapshot'
   mkdir -p /tmp/home /tmp/welcome && /tmp/welcome-snapshot /tmp/welcome /tmp/home --resources Widget/Host/Resources --tabs --language <code>
   ```

   Run them from the checkout (they read `Widget/Words` there). The welcome's picture of widgets on a desktop is
   `Widget/Host/Resources/welcome-widgets-<code>.png`, made with `/tmp/widget-snapshot --language <code>
   --welcome-picture Widget/Host/Resources/welcome-widgets-<code>.png`; without one, the English picture shows.

## Reading the tables

- **Keys are the English text.** Where one English text needs two translations, the key starts with a context in
  brackets: `"[macs] TODAY"` (the Macs page) beside `"TODAY"` (the tokens page). The English table words it without
  the context; translate it for where it shows. The `/* Widget/... */` comments say which file uses the keys below
  them.
- **Placeholders.** `%@` is a value (a number, a duration, a name), `%lld` a count, `%%` a percent sign. Keep each of
  them. Where your language puts the values in another order, number them: the key `"Add a tile at column %1$@, row
  %2$@"` is `"在第 %2$@ 列第 %1$@ 欄新增格子"` in Chinese. A translation may leave out a value the sentence does not need:
  `"%1$@ WEEK"` gets a model's name in capitals as `%1$@` and as written as `%2$@`, so English writes `FABLE WEEK` and
  Chinese `Fable 本週`.
- **Short forms.** `"%@d"`, `"%@h"`, `"%@m"` are the widgets' durations ("4d 2h", "3h 20m"). Keys starting with
  `[short]` are for the narrowest tiles: make them as short as the language allows.
- **Capitals.** Small headers on the widgets are written in capitals with their letters spaced out ("WORKING",
  "LEFT WEEK"). For a language without capitals, write it as it is normally written; the spacing is turned off for
  Chinese and Japanese scripts by themselves.
- **Names stay as they are:** deskdash, Claude Code, ChatGPT, Codex, iCloud Drive, file names, JSON keys and commands.
  Use Apple's own names for macOS's places in your language (System Settings, Login Items).

## How the language is chosen

- The app uses `language` in `~/.config/deskdash/config.json` (General → Language), or else macOS's preferred
  languages, matched to the tables there are (`zh-TW` and `zh-HK` find `zh-Hant`; a language without a table, English).
- The feeder (`deskdash widgets`) reads the same setting and writes the language into the widgets' data
  (`feed.json`'s `language`; `chinese` stays beside it for widgets from before), and the widgets follow it: a widget
  cannot see the app's setting itself.
- The widgets' Edit sheet (right-click → Edit) is drawn by macOS, in macOS's language, from the same tables.

Each process loads its language's table itself (`Sources/deskdash/Words.swift`), whatever language macOS runs it in.
