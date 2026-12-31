# Languages

The app speaks the language of iOS: Italian, and English on a phone in English
or in any other language. There is no selector in the app: iOS has one for each
app, in Settings › CutManAI › Language.

- The key of a text is its Italian sentence, written in the code; the two
  languages are in `App/Localizable.xcstrings`, the permission questions in
  `App/InfoPlist.xcstrings`. A new text goes there, in both.
- One catalog, in the app: also the packages read it from `Bundle.main`.
  `swift test` compiles no catalog; there a text is its key, the Italian one
  the package tests expect.
- `python3 scripts/check-texts.py` fails for a text that is not in the catalog,
  a key without English, different placeholders or a key no longer used. It
  runs in `scripts/mac-test.sh`; the rules for the code are in its header.
- A language with more than two plural forms needs a change in the packages,
  where a plural is two whole sentences chosen in the code.
- The tests run in Italian (`-testLanguage it`); `LanguageTests` and
  `LanguageUITests` cover English and a phone in French.
- Never translated: names of files and folders, what is saved, what goes to the
  regia. The names of the regia's own buttons («Camere», «Accetta») stay in
  Italian, as they are on its screen.
