#!/usr/bin/env python3
"""Export layer1 data bundle + parity fixtures for the Swift port.

Run: /Library/Frameworks/Python.framework/Versions/3.14/bin/python3 ios/tools/export_layer1.py
Each output file has its own emitter function; add new ones to EMITTERS.
"""
import json
import os
import re
import sys
from pathlib import Path

# layer1._alt orders equal-length alternatives by set iteration, i.e. by the
# per-process string hash seed. Pin it so the bundle is byte-reproducible.
if os.environ.get("PYTHONHASHSEED") != "0":
    os.environ["PYTHONHASHSEED"] = "0"
    os.execv(sys.executable, [sys.executable, *sys.argv])

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT))

import context_signals  # noqa: E402
import layer1  # noqa: E402

RES_DIR = ROOT / "ios/SilentHelpCore/Sources/SilentHelpCore/Resources"
FIX_DIR = ROOT / "ios/SilentHelpCore/Tests/SilentHelpCoreTests/Fixtures"
EVAL_SET = ROOT / "tests/detection/eval_set.json"
EXTRA = ROOT / "ios/tools/parity_extra.json"

_NAMED_GROUP = re.compile(r"\(\?P<([A-Za-z_]\w*)>")
_NAMED_REF = re.compile(r"\(\?P=([A-Za-z_]\w*)\)")
# Constructs Python accepts but ICU (NSRegularExpression) rejects or reads differently.
_FORBIDDEN = [
    (re.compile(r"\(\?\((?:\d+|\w+)\)"), "conditional group (?(id)...)"),
    (re.compile(r"\\Z"), r"\Z (Python end-of-string; ICU \Z differs, use \z)"),
    (re.compile(r"(?<!\\)\{,\d+\}"), "{,n} quantifier (ICU needs {0,n})"),
    (re.compile(r"\(\?[aLu]+[:)]"), "Python-only inline flag a/L/u"),
    (re.compile(r"\(\?P>"), "(?P>...) recursion"),
]
TRANSLATED = {}  # kind -> count, reported at the end


def _bump(k):
    TRANSLATED[k] = TRANSLATED.get(k, 0) + 1


# Python's str-regex \w is exactly [\p{L}\p{N}_] (checked over all code points).
# ICU's \w also takes marks (U+FE0F after an emoji is one), so ICU's \b sees no
# boundary in "\u2764\ufe0fkms" where Python does. Spell the Python meaning out.
_PYW = r"\p{L}\p{N}_"
_OUTSIDE = {
    "b": f"(?:(?<=[{_PYW}])(?![{_PYW}])|(?<![{_PYW}])(?=[{_PYW}]))",
    "B": f"(?:(?<=[{_PYW}])(?=[{_PYW}])|(?<![{_PYW}])(?![{_PYW}]))",
    "w": f"[{_PYW}]",
    "W": f"[^{_PYW}]",
}
_INSIDE = {"w": _PYW, "W": f"[^{_PYW}]", "b": r"\x08"}


def python_word_semantics(src: str) -> str:
    r"""Rewrite \b \B \w \W to Python's meaning, and escape '[' / '&' inside a
    class (ICU reads them as nested-set / intersection syntax, Python as literals)."""
    out, i, in_cls, n = [], 0, False, len(src)
    while i < n:
        c = src[i]
        if c == "\\" and i + 1 < n:
            e = src[i + 1]
            table = _INSIDE if in_cls else _OUTSIDE
            if e in table:
                out.append(table[e])
                _bump(f"\\{e} -> Python word class")
            else:
                out.append(src[i:i + 2])
            i += 2
            continue
        if in_cls:
            if c == "]":
                in_cls = False
            elif c in "[&":
                out.append("\\")
            out.append(c)
            i += 1
            continue
        if c == "[":
            in_cls = True
            out.append(c)
            i += 1
            if i < n and src[i] == "^":
                out.append("^")
                i += 1
            if i < n and src[i] == "]":  # leading ']' is a literal in Python
                out.append("\\]")
                i += 1
            continue
        out.append(c)
        i += 1
    return "".join(out)


def convert_pattern(name: str, pat: re.Pattern) -> str:
    src = pat.pattern
    if _NAMED_GROUP.search(src):
        src = _NAMED_GROUP.sub(lambda m: f"(?<{m.group(1)}>", src)
        _bump("(?P<name> -> (?<name>")
    if _NAMED_REF.search(src):
        src = _NAMED_REF.sub(lambda m: f"\\k<{m.group(1)}>", src)
        _bump("(?P=name) -> \\k<name>")
    for rx, what in _FORBIDDEN:
        if rx.search(src):
            raise SystemExit(f"{name}: unsupported construct for ICU: {what}")
    src = python_word_semantics(src)
    flags = pat.flags
    prefix = ""
    if flags & re.IGNORECASE:
        prefix += "i"
    if flags & re.MULTILINE:
        prefix += "m"
    if flags & re.DOTALL:
        prefix += "s"
    if flags & re.VERBOSE:
        prefix += "x"
        _bump("re.VERBOSE -> (?x)")
        if re.search(r"\[[^\]]*[ #][^\]]*\]", src):
            print(f"WARNING {name}: whitespace/# inside a character class under (?x); "
                  "ICU ignores it there, Python does not", file=sys.stderr)
    if flags & re.ASCII:
        raise SystemExit(f"{name}: re.ASCII has no ICU equivalent")
    return f"(?{prefix}){src}" if prefix else src


def _collect(modname, varname, obj, out, tables):
    if isinstance(obj, re.Pattern):
        out[varname] = convert_pattern(varname, obj)
    elif isinstance(obj, (list, tuple)):
        for i, x in enumerate(obj):
            if isinstance(x, re.Pattern):
                out[f"{varname}[{i}]"] = convert_pattern(f"{varname}[{i}]", x)
            elif isinstance(x, (list, tuple)) and x and isinstance(x[0], re.Pattern):
                key = f"{varname}[{i}]"
                out[key] = convert_pattern(key, x[0])
                repl = x[1] if len(x) > 1 and isinstance(x[1], str) else None
                if repl is not None:
                    # Python \1 -> ICU template $1
                    tables.setdefault(varname, {})[key] = re.sub(r"\\(\d)", r"$\1", repl.replace("$", "\\$"))


def emit_patterns():
    out, tables = {}, {}
    for mod in (layer1, context_signals):
        for k, v in vars(mod).items():
            if k.startswith("__"):
                continue
            if mod is context_signals and k in out and k in vars(layer1):
                raise SystemExit(f"duplicate pattern name {k}")
            _collect(mod.__name__, k, v, out, tables)
    return out, tables


def _compiled_db(level):
    def src(p):
        return convert_pattern(level["file"], p) if p is not None else None
    return {
        "rules": [[i, src(p)] for i, p in level["rules"]],
        "templates": [[i, src(p)] for i, p in level["templates"]],
        "exact_re": src(level["exact_re"]),
        "roots_re": src(level["roots_re"]),
        "pair_re": src(level["pair_re"]),
        "neg": [src(p) for p in level["neg"]],
    }


def emit_bundle():
    db = []
    for (fname, severity, category), level in zip(layer1._DB_FILES, layer1._LEVELS):
        assert level["file"] == fname
        with (layer1._DB_DIR / fname).open(encoding="utf-8") as f:
            doc = json.load(f)
        # Swift reads this raw doc value; layer1 applies bool() to it, so only a
        # real bool (or absence) means the same thing on both sides.
        gate = doc.get("bypasses_four_day_trend_gate")
        assert gate is None or isinstance(gate, bool), f"{fname}: bypasses_four_day_trend_gate={gate!r}"
        assert bool(gate) == level["bypasses_gate"], fname
        db.append({
            "file": fname, "level": severity, "category": category,
            "name": level["name"], "doc": doc,
            # Python-built per-level regexes (derived from doc at import), exported
            # verbatim so Swift need not rebuild them.
            "compiled": _compiled_db(level),
        })
    patterns, tables = emit_patterns()
    return {
        "version": 1,
        "db": db,
        "db_phrases": sorted(layer1._DB_PHRASES),
        "common_words": sorted(layer1._COMMON_WORDS),
        "typo_guard_words": sorted(layer1._TYPO_GUARD),
        # exactly layer1._load_system_words() (alpha, len>=3, lowercased, deduped)
        "system_words": sorted(layer1._SYSTEM_WORDS),
        "patterns": patterns,
        "pattern_replacements": tables,
        "tables": emit_tables(),
        # The bundle is written with sort_keys, which loses dict insertion
        # order; Python results depend on it (e.g. _FUZZY_WORDS first match).
        "table_key_order": emit_table_key_order(),
    }


# Module-level non-regex tables the Swift port reads (controller ruling R6).
# Walked automatically so a new table in layer1/context_signals flows through.
# Left out: loop leftovers, runtime counters, data exported under its own key,
# and indexes Swift rebuilds deterministically from exported tables
# (_SQUEEZED_VOCAB, _DELETE_INDEX, _DESPACED_DEL: list order never matters,
# every reader sorts or takes a min).  _DESPACED_SQ is exported because it is
# built with setdefault over dict insertion order.
_TABLE_SKIP = {
    "_w", "_b", "_d", "_ph", "_ws", "_k", "STATS", "_DB_FILES", "_DB_DIR", "_LEVELS",
    "_DB_PHRASES", "_SYSTEM_WORDS", "_TYPO_GUARD", "_COMMON_WORDS",
    "_SQUEEZED_VOCAB", "_DELETE_INDEX", "_DESPACED_DEL",
}


def _jsonable(name, v):
    if isinstance(v, bool) or isinstance(v, (int, float, str)):
        return v
    if isinstance(v, (set, frozenset)):
        return [_jsonable(name, x) for x in sorted(v)]
    if isinstance(v, (list, tuple)):
        return [_jsonable(name, x) for x in v]
    if isinstance(v, dict):
        if name == "_LEET":  # str.maketrans table: ord -> str
            return {chr(k): x for k, x in sorted(v.items())}
        return {str(k): _jsonable(name, x) for k, x in v.items()}
    raise TypeError(type(v).__name__)


def emit_tables():
    out = {}
    for mod in (layer1, context_signals):
        for k, v in vars(mod).items():
            if k.startswith("__") or k in _TABLE_SKIP or callable(v):
                continue
            if not isinstance(v, (bool, int, float, str, set, frozenset, list, tuple, dict)):
                continue
            try:
                j = _jsonable(k, v)
            except TypeError:
                continue  # holds regexes / paths: not a plain table
            if k in out:
                raise SystemExit(f"duplicate table name {k}")
            out[k] = j
    return out


def emit_table_key_order():
    out = {}
    for mod in (layer1, context_signals):
        for k, v in vars(mod).items():
            if k.startswith("__") or k in _TABLE_SKIP or not isinstance(v, dict):
                continue
            try:
                _jsonable(k, v)
            except TypeError:
                continue
            out[k] = [chr(x) if k == "_LEET" else str(x) for x in v]
    return out


def _history_strings(h):
    out = []
    for m in h or []:
        out.append(m if isinstance(m, str) else m.get("text", ""))
    return out


def emit_parity():
    items = json.loads(EVAL_SET.read_text(encoding="utf-8"))["items"]
    extra = json.loads(EXTRA.read_text(encoding="utf-8"))
    fixtures = []
    for src, rows in (("eval", items), ("extra", extra)):
        for r in rows:
            if isinstance(r, str):
                r = {"text": r}
            fid = r.get("id") or f"extra-{len(fixtures):03d}"
            hist = _history_strings(r.get("history"))
            res = layer1.scan(r["text"], history=hist or None)
            fixtures.append({
                "id": fid, "text": r["text"], "history": hist,
                "expected": {
                    "level": res["level"], "tier3": res["tier3"],
                    "matched": res["matched"], "categories": res["categories"],
                },
            })
    ids = [f["id"] for f in fixtures]
    assert len(ids) == len(set(ids)), "duplicate fixture ids"
    return fixtures


# Hand-picked inputs that stress normalization beyond the parity texts.
PREP_EXTRA = [
    "\u2764\ufe0fkms", "kms\u2764\ufe0f", "i want to k\u200bms", "ΣΟΦΟΣ ΟΔΟΣ", "dïe sùicide ŞEN",
    "ﬁnals ｋｍｓ", "i ran 5 kms", "ran 5.5km today", "it’s ok ´cause", "\t tab\x1c sep\u3000 x ",
    "İstanbul", "k-i-l-l m-y-s-e-l-f", "s*icide", "k**l myself", "@jordan says hi", "@nym0re",
    "h a v i n g a bad day", "#killmyself", "killmself", "selfarm tonite", "5th 10pm 3nd",
    "i wanna unalive", "relapsed sh again", "ill b fine", "kyyyys", "depresssed and alon",
    "i'll be gone 2nite", "he'll know", "imma head out", "won't", "😭😭 kms fr fr",
]


def emit_prep(fixtures):
    """Python's text prep on every parity text (and history line) + PREP_EXTRA."""
    seen, rows = set(), []
    texts = [t for f in fixtures for t in [f["text"], *f["history"]]] + PREP_EXTRA
    for t in texts:
        if t in seen:
            continue
        seen.add(t)
        n = layer1._normalize(t)
        d = layer1._deobfuscate(n)
        rows.append({"input": t, "normalized": n, "deobfuscated": d, "defilled": layer1._defill(d)})
    return rows


def _raw_expected(r):
    return {
        "level": r["level"], "tier3": r["tier3"], "categories": r["categories"],
        "hits": [{"phrase": h["phrase"], "category": h["category"], "tier": int(h["tier"])}
                 for h in r["hits"]],
        "joking": r["joking_context"], "received_threat": r["received_threat"],
        "always_serious": r["always_serious"],
    }


# Synthetic `_scan_core` inputs (already normalized) that drive the guard
# branches the parity texts never reach. emit_raw asserts each branch fired.
RAW_EXTRA = [
    # benign idiom swallows a db hit that does not end where the idiom ends
    "i cut myself some slack today",
    "i cut myself a slice of cake",
    # a level's own negative-context guard overlaps a hit
    "i want it to end the meeting already",
    "i wish i was dead of laughter at that",
    # ambiguous root explained away by a mundane referent / a nearby laugh
    "there is no way out of this parking garage",
    "no way out lol",
    "i give up on this puzzle lmao",
    # ambiguous root followed by an innocent completion
    "i want it to stop raining",
    "i want it all to stop in this group chat",
    # fuzzy: one-letter substitution / deletion / insertion / transposition
    "i feel so depressad",
    "i feel so lonly",
    "i feel so hopelessy",
    "im so exhuasted",
    "i am so stresssed",
    # several fuzzy words in one message
    "i feel so depresed and lonley and hopless",
    # violent action + person target (pair_re)
    "i want to stab him",
    "im going to make him disappear",
    # received threat laughed off / not laughed off
    "i will kill you lol",
    "i'll beat you up 😂",
    "you should die nobody likes you",
]


class _BranchCoverage:
    """Counts the `_scan_core` guard branches parity must exercise, by tracing
    layer1 (source lines located by their text, so line edits don't break it)."""

    def __init__(self):
        import inspect
        src_lines, first = inspect.getsourcelines(layer1._scan_core)
        bs_lines, bs_first = inspect.getsourcelines(layer1._benign_swallows)
        lv_lines, lv_first = inspect.getsourcelines(layer1._lev1)

        def after(lines, base, marker):
            for i, l in enumerate(lines):
                if marker in l:
                    return base + i + 1
            raise SystemExit(f"coverage marker not found: {marker!r}")

        def at(lines, base, marker):
            return after(lines, base, marker) - 1

        self.lines = {
            "benign_swallow": after(bs_lines, bs_first, "continue"),
            "neg_span_drop": after(src_lines, first, "any(s < m.end() and m.start() < e for s, e in neg_spans)"),
            "ambiguous_mundane_or_laugh_drop": after(src_lines, first, "if mundane or _near_laugh(m.span()):"),
            "innocent_completion_drop": after(src_lines, first, "_INNOCENT_COMPLETION_RE.match(text, m.end())"),
            "lev1_substitution_true": after(lv_lines, lv_first, "if a[i + 1:] == b[i + 1:]:"),
        }
        self.returns = {
            "lev1_transposition_true": at(lv_lines, lv_first, "return (i + 1 < la and a[i] == b[i + 1]"),
            "lev1_insertion_true": at(lv_lines, lv_first, "return a[i:] == b[i + 1:]"),
            "lev1_deletion_true": at(lv_lines, lv_first, "return a[i + 1:] == b[i:]"),
        }
        self.file = layer1._scan_core.__code__.co_filename
        self.funcs = {"_scan_core", "_keep", "_keep_lvl", "_benign_swallows", "_lev1"}
        self.hits = {k: [] for k in [*self.lines, *self.returns,
                                      "pair_re_hit", "received_threat_laughed_off",
                                      "received_threat_kept", "multi_word_fuzzy"]}
        self._id = None
        self._ret_line = {}

    def _local(self, frame, event, arg):
        if event == "line":
            for k, ln in self.lines.items():
                if frame.f_lineno == ln:
                    self._mark(k)
            self._ret_line[id(frame)] = frame.f_lineno
        elif event == "return" and arg is True:
            ln = self._ret_line.get(id(frame), frame.f_lineno)
            for k, rl in self.returns.items():
                if ln == rl:
                    self._mark(k)
        return self._local

    def _global(self, frame, event, arg):
        c = frame.f_code
        if c.co_filename == self.file and c.co_name in self.funcs:
            return self._local
        return None

    def _mark(self, k):
        if not self.hits[k] or self.hits[k][-1] != self._id:
            self.hits[k].append(self._id)

    def scan(self, rid, text):
        self._id = rid
        sys.settrace(self._global)
        try:
            r = layer1._scan_core(text)
        finally:
            sys.settrace(None)
        pair_hit = False
        for lvl in layer1._LEVELS:
            if lvl["pair_re"] is not None:
                ph = {m.group(0) for m in lvl["pair_re"].finditer(text)}
                if any(h["phrase"] in ph and h["category"] == lvl["category"] for h in r["hits"]):
                    pair_hit = True
        if pair_hit:
            self._mark("pair_re_hit")
        if layer1._RECEIVED_THREAT_RE.search(text):
            self._mark("received_threat_kept" if r["received_threat"] else "received_threat_laughed_off")
        if sum(h["category"] == "fuzzy" for h in r["hits"]) >= 2:
            self._mark("multi_word_fuzzy")
        return r

    def check(self):
        missing = [k for k, ids in self.hits.items() if not ids]
        if missing:
            raise SystemExit(f"raw.json leaves _scan_core branches unexercised: {missing}")
        return {k: ids for k, ids in self.hits.items()}


RAW_COVERAGE = {}


def emit_raw(prep):
    """Python `_scan_core` on every spelling scan() feeds it (the normalized,
    de-obfuscated and de-filled form of each prep text) plus RAW_EXTRA; asserts
    every guard branch in _BranchCoverage fired at least once."""
    cov = _BranchCoverage()
    seen, rows = set(), []

    def add(t, kind):
        if not t or t in seen:
            return
        seen.add(t)
        rid = f"raw-{len(rows):04d}-{kind}"
        rows.append({"id": rid, "text": t, "expected": _raw_expected(cov.scan(rid, t))})

    for p in prep:
        for kind in ("normalized", "deobfuscated", "defilled"):
            add(p[kind], kind[:3])
    for t in RAW_EXTRA:
        n = layer1._normalize(t)
        assert n == t, f"RAW_EXTRA must be normalized already: {t!r} -> {n!r}"
        add(t, "xtr")
    RAW_COVERAGE.update(cov.check())
    return rows


def _write(path, obj, **kw):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(obj, ensure_ascii=False, sort_keys=True, **kw) + "\n", encoding="utf-8")


def main():
    bundle = emit_bundle()
    _write(RES_DIR / "layer1_bundle.json", bundle, separators=(",", ":"))
    fx = emit_parity()
    _write(FIX_DIR / "parity.json", fx, indent=1)
    prep = emit_prep(fx)
    _write(FIX_DIR / "prep.json", prep, indent=1)
    raw = emit_raw(prep)
    _write(FIX_DIR / "raw.json", raw, indent=1)
    print(f"db roots: {len(bundle['db_phrases'])} phrases across {len(bundle['db'])} levels")
    print(f"patterns: {len(bundle['patterns'])}")
    print(f"system_words: {len(bundle['system_words'])} common_words: {len(bundle['common_words'])} "
          f"typo_guard: {len(bundle['typo_guard_words'])}")
    print(f"fixtures: {len(fx)} prep rows: {len(prep)} raw rows: {len(raw)} tables: {len(bundle['tables'])}")
    print("translations:", TRANSLATED or "none")
    for k, ids in RAW_COVERAGE.items():
        print(f"  covered {k}: {len(ids)} rows, e.g. {', '.join(ids[:3])}")


if __name__ == "__main__":
    main()
