#!/usr/bin/env python3
"""Export layer1 data bundle + parity fixtures for the Swift port.

Run: /Library/Frameworks/Python.framework/Versions/3.14/bin/python3 ios/tools/export_layer1.py
Each output file has its own emitter function; add new ones to EMITTERS.
"""
import json
import re
import sys
from pathlib import Path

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
    }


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


def _write(path, obj, **kw):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(obj, ensure_ascii=False, sort_keys=True, **kw) + "\n", encoding="utf-8")


def main():
    bundle = emit_bundle()
    _write(RES_DIR / "layer1_bundle.json", bundle, separators=(",", ":"))
    fx = emit_parity()
    _write(FIX_DIR / "parity.json", fx, indent=1)
    print(f"db roots: {len(bundle['db_phrases'])} phrases across {len(bundle['db'])} levels")
    print(f"patterns: {len(bundle['patterns'])}")
    print(f"system_words: {len(bundle['system_words'])} common_words: {len(bundle['common_words'])} "
          f"typo_guard: {len(bundle['typo_guard_words'])}")
    print(f"fixtures: {len(fx)}")
    print("translations:", TRANSLATED or "none")


if __name__ == "__main__":
    main()
