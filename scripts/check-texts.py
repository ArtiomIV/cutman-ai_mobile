#!/usr/bin/env python3
"""Are all the texts of the app in Italian and in English? (T16.36)

    python3 scripts/check-texts.py          # fails and says what is wrong
    python3 scripts/check-texts.py --keys   # every key of the code, with its place

How the texts work. The key is the Italian sentence, written in the code; the
two languages are in App/Localizable.xcstrings (and App/InfoPlist.xcstrings).
There is ONE catalog, in the app: also the packages read `Bundle.main`, which
is what `String(localized:)` does by itself. `swift test` does not compile a
catalog: there a text is its key, today's Italian, as the package tests expect.

Rules for the code, which this script reads without a compiler:
- a text is a literal inside `String(localized: "…")`, or the first argument,
  alone, of `Text("…")`, `Button("…")` and the like (`KEYED` below);
- what goes into it, `\\(…)`, is a String: a number is `\\(String(fps))`. The one
  exception is the count of a plural in App/, an Int called `count` or
  `minutes`: the catalog has its two forms;
- no `%` in a sentence: `ScreenFormat.percent`;
- a literal that looks like words and is not for the operator says so on its
  line, or on the one above: `// not translated: why`.

Plurals. In App/ they are variations of the catalog. In the packages they are
two whole sentences, one for 1 and one for the others, chosen in the code:
`swift test` has no catalog to choose with. That is right for Italian and
English; a language with more than two forms needs a change there.

Fails for: a text outside those forms, a key that is not in the catalog, a key
without Italian or English, placeholders that differ, a key nobody uses.
"""

import json
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
CATALOG = "App/Localizable.xcstrings"
INFO_CATALOG = "App/InfoPlist.xcstrings"
LANGUAGES = ("it", "en")

# Not in what the operator installs, or never on a screen.
SKIPPED = {
    "App/Fixtures/": "the screens of the tests, Debug only",
    "App/Glue/ReportHeader.swift": "the file of the errors, for who looks for them",
    "Packages/CutmanProtocol/Sources/CutmanInteropSupport/": "tests only",
    # Saved next to a stopped video and read by the tests; the screens say
    # `StopPresentation` (CutmanAppModel).
    "Packages/CutmanTransfer/": "diagnostics, on no screen",
    # The names of keys, files, routes and shaders. An error of theirs has a
    # case, and the sentence is made where it is shown.
    "Packages/CutmanLibrary/": "no text for the operator",
    "Packages/CutmanProtocol/Sources/CutmanProtocol/": "no text for the operator, but for `KEPT`",
    "Packages/CutmanCamera/Sources/CutmanCamera/Capture/": "no text for the operator",
    "Packages/CutmanCamera/Sources/CutmanCamera/Recording/": "no text for the operator",
    "Packages/CutmanCamera/Sources/CutmanCamera/LUT/AppleLog": "no text for the operator",
    "Packages/CutmanCamera/Sources/CutmanCamera/LUT/HLG": "no text for the operator",
    "Packages/CutmanCamera/Sources/CutmanCamera/LUT/WideLight": "no text for the operator",
    "Packages/CutmanCamera/Sources/CutmanCamera/LUT/CubeLUT": "no text for the operator",
    "Packages/CutmanCamera/Sources/CutmanCamera/LUT/LUTRenderer": "no text for the operator",
    "Packages/CutmanCamera/Sources/CutmanCamera/LUT/LoadedLUT": "no text for the operator",
}
# Read although their folder is skipped.
KEPT = ("Packages/CutmanProtocol/Sources/CutmanProtocol/Errors/APIError.swift",)

# Their first argument, when it is a literal, is a key for SwiftUI.
KEYED = (
    r"(?:(?<![\w.])(?:Text|Button|TextField|Picker|ProgressView|Label|Toggle|Section|Link|Menu)"
    r"|\.(?:confirmationDialog|alert|navigationTitle|accessibilityLabel|accessibilityValue|accessibilityHint))\($"
)
LOCALIZED = r"(?<![\w.])String\(\s*localized:$"
# Their literals are names for the code or for iOS.
TECHNICAL = (
    r"(?<![\w.])(?:systemName|systemImage|svg|identifier|id|forKey|format|withName|extension|forResource|ofType"
    r"|DispatchQueue\(label|named|debugDescription|kind|tag|page|for|defaultValue"
    r"|subsystem|category|rawValue|event):$"
    r"|(?<!\w)(?:accessibilityIdentifier|appendingPathComponent|appendingPathExtension|fatalError|preconditionFailure"
    r"|assertionFailure|precondition|Logger|slide|watchValues|keyframes|write|read|named|hasPrefix|hasSuffix"
    r"|Selector|invalidArgument|CodingKeys|Data|set|tolerant|dataCorrupted|Regex)\($"
    r"|\.(?:appending\(path|coordinateSpace\(name):$|(?:write\(\w+|numbered\(\w+),$|pathExtension ==$|(?:info\?|info|values|headers)\[$|(?:static let \w*(?:[kK]ey|[pP]refix|[iI]dentifier)) =$"
)
# Written the same in both languages.
NEUTRAL = {
    "ISO", "LUT", "SSD", "PRO", "Log", "LOG", "ProRes", "PRORES", "Standard", "Preset", "Auto", "Kelvin", "Zebra",
    "K", "x", "fps", "FPS", "min", "h", "s", "REC", "STOP", "Hz", "MB", "GB", "TB", "kB", "p", "CutManAI", "Wi", "Fi",
    "CTM", "CUT", "MOV", "mov", "byte", "App", "HEVC", "HDR", "Proxy", "LT", "HQ", "Mb",
}
# Where a single word is always a name: of a key, a file, a shader.
NAMES = ("Packages/CutmanProtocol/", "App/UI/Icons/")
PLACEHOLDER = "\0"


def swift_string(source, start):
    """The literal that begins at `start`: (end, pieces, literals inside it)."""
    i = start
    hashes = 0
    while source[i] == "#":
        hashes += 1
        i += 1
    quote = '"""' if source.startswith('"""', i) else '"'
    i += len(quote)
    end = quote + "#" * hashes
    escape = "\\" + "#" * hashes
    text, values, inner = [], [], []
    while not source.startswith(end, i):
        if source.startswith(escape + "(", i):
            begin = j = i + len(escape) + 1
            depth = 1
            while depth:
                if source[j] == '"' or re.match(r'#+"', source[j:j + 4]):
                    stop, *rest = swift_string(source, j)
                    inner.append((j, stop, *rest[:2]))
                    inner.extend(rest[2])
                    j = stop
                    continue
                depth += {"(": 1, ")": -1}.get(source[j], 0)
                j += 1
            text.append(PLACEHOLDER)
            values.append(source[begin:j - 1].strip())
            i = j
        elif source.startswith(escape + "u{", i):
            stop = source.index("}", i)
            text.append(chr(int(source[i + len(escape) + 2:stop], 16)))
            i = stop + 1
        elif source.startswith(escape, i):
            mark = source[i + len(escape)]
            text.append({"n": "\n", "t": "\t", "0": "", "r": "\r"}.get(mark, mark))
            i += len(escape) + 1
        else:
            text.append(source[i])
            i += 1
    return i + len(end), "".join(text), values, inner


def literals(source):
    """Every literal of a Swift file: (start, end, text, values)."""
    found = []
    i = 0
    while i < len(source):
        if source.startswith("//", i):
            stop = source.find("\n", i)
            i = len(source) if stop < 0 else stop
        elif source.startswith("/*", i):
            i = source.index("*/", i) + 2
        elif source[i] == '"' or (source[i] == "#" and re.match(r'#+"', source[i:i + 4])):
            stop, text, values, inner = swift_string(source, i)
            found.append((i, stop, text, values))
            found.extend(inner)
            i = stop
        else:
            i += 1
    return sorted(found)


def journal_calls(source, found):
    """Where the journal of the camera is written: it has one language."""
    inside = {start: end for start, end, *_ in found}
    ranges = []
    for call in re.finditer(r"\bjournal\?\.add\(", source):
        i, depth = call.end(), 1
        while depth:
            if i in inside:
                i = inside[i]
                continue
            depth += {"(": 1, ")": -1}.get(source[i], 0)
            i += 1
        ranges.append((call.end(), i))
    return ranges


def is_name(text, file):
    """`camera.lut.add`, `file_too_large`: written for the code."""
    if re.search(r"\s", text) or not text.isascii():
        return False
    return re.search(r"\w[._/{<-]+\w", text) is not None or file.startswith(NAMES)


def looks_like_words(text):
    words = re.findall(r"[^\W\d_]+", text)
    # The quotation marks are not the same in the two languages.
    return "«" in text or any(word not in NEUTRAL for word in words)


def is_count(value):
    return re.fullmatch(r"count|minutes", value) is not None


def is_number(value):
    """A value that is an Int as far as its name tells: it would be `%lld`."""
    return re.fullmatch(
        r"(?:\w+[.?])*(?:count|\w*[cC]ount|fps|\w*FPS|minutes|left|line|lines|httpStatus|seconds|"
        r"max\w*|added|already|refused|unreadable|originals|haveStandard|live|waiting|removed|delivered|failed|"
        r"found|files|has|wants)",
        value,
    ) is not None


class Text:
    def __init__(self, place, text, values):
        self.place, self.text, self.values = place, text, values
        parts = text.split(PLACEHOLDER)
        key = parts[0]
        for value, part in zip(values, parts[1:]):
            key += ("%lld" if is_count(value) else "%@") + part
        self.key = key


def read_code():
    """(the texts, what is wrong in the code)"""
    texts, wrong = [], []
    listed = subprocess.run(
        ["git", "ls-files", "-co", "--exclude-standard", "App", "Packages"], cwd=ROOT, capture_output=True, text=True, check=True
    ).stdout.splitlines()
    for name in sorted(listed):
        if not name.endswith(".swift") or "/Tests/" in name or name.endswith("Package.swift"):
            continue
        if (name not in KEPT and any(name.startswith(skipped) for skipped in SKIPPED)) or not (ROOT / name).exists():
            continue
        source = (ROOT / name).read_text(encoding="utf-8")
        lines = source.split("\n")
        found_here = literals(source)
        journal = journal_calls(source, found_here)
        for twice in re.finditer(r"localized:\s*String\(", source):
            number = source.count("\n", 0, twice.start())
            wrong.append(f"{name}:{number + 1}: String(localized:) in another one")
        for start, end, text, values in found_here:
            if any(begin <= start < stop for begin, stop in journal):
                continue
            number = source.count("\n", 0, start)
            place = f"{name}:{number + 1}"
            before = source[:start].rstrip()[-80:]
            after = source[end:end + 200].lstrip()
            if re.search(LOCALIZED, before):
                if re.match(r",\s*defaultValue:", after):
                    continue  # a name with its two values, `ScreenLanguage`
                if not after.startswith(")"):
                    wrong.append(f"{place}: only the literal goes into String(localized:): {shown(text)}")
                    continue
            elif re.search(KEYED, before) and after[:1] in (",", ")"):
                if not looks_like_words(text):
                    continue
            else:
                marked = "// not translated:" in lines[number] or "// not translated:" in lines[max(0, number - 1)]
                if marked or is_name(text, name) or re.search(TECHNICAL, before):
                    continue
                if looks_like_words(text):
                    wrong.append(f"{place}: a text that is not translated: {shown(text)}")
                continue
            found = Text(place, text, values)
            if "%" in text:
                wrong.append(f"{place}: «%» in a sentence, use ScreenFormat.percent: {shown(text)}")
            for value in values:
                if is_number(value) and not (is_count(value) and name.startswith("App/")):
                    wrong.append(f"{place}: a number goes in as String({value}): {shown(text)}")
            texts.append(found)
    return texts, wrong


def shown(text):
    return "«" + text.replace(PLACEHOLDER, "…").replace("\n", " ") + "»"


def placeholders(text):
    """`%@` and `%lld` by position: `%2$@ of %1$@` has the same as `%@ of %@`."""
    found = {}
    order = 0
    for position, kind in re.findall(r"%(?:(\d+)\$)?(@|lld)", text):
        order += 1
        found[int(position) if position else order] = kind
    return found


def forms(localization):
    """The sentences of a language: one, or one for each form of the plural."""
    if "stringUnit" in localization:
        return {"": localization["stringUnit"]}
    return {form: value["stringUnit"] for form, value in localization["variations"]["plural"].items()}


def read_catalog(name):
    wrong = []
    catalog = json.loads((ROOT / name).read_text(encoding="utf-8"))
    for key, entry in catalog["strings"].items():
        for language in LANGUAGES:
            localization = entry.get("localizations", {}).get(language)
            if localization is None:
                wrong.append(f"{name}: no «{language}» for {shown(key)}")
                continue
            sentences = forms(localization)
            if "%lld" in key and set(sentences) != {"one", "other"}:
                wrong.append(f"{name}: «{language}» needs one and other for {shown(key)}")
            for form, unit in sentences.items():
                value = unit.get("value", "")
                if not value.strip() or unit.get("state") != "translated":
                    wrong.append(f"{name}: «{language}» is empty or not translated for {shown(key)}")
                elif name == CATALOG and placeholders(value) != placeholders(key):
                    # «1 video» may leave its number out.
                    if not (form == "one" and {**placeholders(key), **placeholders(value)} == placeholders(key)):
                        wrong.append(f"{name}: other placeholders in «{language}» for {shown(key)}")
        italian = entry.get("localizations", {}).get("it")
        whole = (forms(italian).get("") or forms(italian).get("other") or {}).get("value") if italian else key
        if name == CATALOG and whole != key and not by_name(entry):
            wrong.append(f"{name}: the Italian is not its key: {shown(key)}")
    return catalog["strings"], wrong


def by_name(entry):
    """Asked with a name instead of the Italian sentence."""
    return entry.get("comment", "").startswith("By name:")


def main():
    texts, wrong = read_code()
    if "--keys" in sys.argv:
        for text in texts:
            print(f"{text.place}\t{text.key}")
        return 0
    known, more = read_catalog(CATALOG)
    wrong += more
    info, more = read_catalog(INFO_CATALOG)
    wrong += more
    used = {text.key for text in texts}
    for text in texts:
        if text.key not in known:
            wrong.append(f"{text.place}: not in the catalog: {shown(text.key)}")
    for key in known:
        if key not in used and not by_name(known[key]):
            wrong.append(f"{CATALOG}: nobody uses {shown(key)}")
    asked = set(re.findall(r"^\s+(NS\w+UsageDescription):", (ROOT / "project.yml").read_text(encoding="utf-8"), re.M))
    for key in sorted(asked ^ set(info)):
        wrong.append(f"{INFO_CATALOG}: {key} is only here or only in project.yml")
    for line in wrong:
        print(line)
    print(f"check-texts: {len(used)} texts, {len(info)} permissions, {len(wrong)} problems")
    return 1 if wrong else 0


if __name__ == "__main__":
    sys.stdout.reconfigure(encoding="utf-8")
    sys.exit(main())
