#!/usr/bin/env python3
"""Writes the official TOML test suite as Blood code.

    python3 -I make_cases.py PATH/TO/toml-test COMMIT

The suite is https://github.com/toml-lang/toml-test (MIT, see LICENSE-toml-test). Its files are
only read. Every expected value is written in the plain form that `suite.blood` also makes, so a
test compares two texts.
"""
import json
import pathlib
import struct
import sys

CASES_PER_FUNCTION = 100
HERE = pathlib.Path(__file__).resolve().parent


def quoted(text):
    out = []
    for byte in text.encode():
        out.append(chr(byte) if 32 <= byte < 127 and byte not in b'"\\' else "\\x%02x" % byte)
    return '"' + "".join(out) + '"'


def moment(text):
    """A date or time the way it is shown: upper case, no zeros at the end of a fraction."""
    text = text.replace("t", "T").replace("z", "Z").replace(" ", "T").replace("+00:00", "Z")
    if "." in text:
        head, tail = text.split(".")
        digits = len(tail) - len(tail.lstrip("0123456789"))
        fraction = tail[:digits].rstrip("0")
        text = head + ("." + fraction if fraction else "") + tail[digits:]
    return text


def plain(node):
    if isinstance(node, list):
        return "[" + ",".join(plain(n) for n in node) + "]"
    if set(node) == {"type", "value"} and isinstance(node["type"], str):
        kind, value = node["type"], node["value"]
        if kind == "string":
            return quoted(value)
        if kind == "float":
            number = float(value)
            bits = struct.unpack(">Q", struct.pack(">d", number))[0]
            return "float:nan" if number != number else "float:%d" % bits
        if kind in ("datetime", "datetime-local", "date-local", "time-local"):
            return kind + ":" + moment(value)
        assert kind in ("integer", "bool"), kind
        return kind + ":" + value
    pairs = sorted(node.items(), key=lambda pair: pair[0].encode())
    return "{" + ",".join(quoted(k) + ":" + plain(v) for k, v in pairs) + "}"


def bytes_literal(data):
    names = {10: "\\n", 9: "\\t", 13: "\\r", 34: '\\"', 92: "\\\\", 36: "\\x24"}
    return 'b"' + "".join(names.get(c) or (chr(c) if 32 <= c < 127 else "\\x%02x" % c) for c in data) + '"'


def raw_literal(text):
    fence = "#"
    while '"' + fence in text:
        fence += "#"
    return f'r{fence}"{text}"{fence}'


def main():
    root = pathlib.Path(sys.argv[1]) / "tests"
    lists = {name: set((root / f"files-toml-{name}").read_text().split()) for name in ("1.0.0", "1.1.0")}
    names = sorted(n[:-5] for n in lists["1.0.0"] | lists["1.1.0"] if n.endswith(".toml"))
    calls = []
    for name in names:
        file = name + ".toml"
        specs = ".Both" if all(file in l for l in lists.values()) else ".Old" if file in lists["1.0.0"] else ".New"
        toml = bytes_literal((root / file).read_bytes())
        if name.startswith("valid/"):
            want = plain(json.loads((root / (name + ".json")).read_text()))
            calls.append(f'    all.push(good("{name}", {specs}, {toml}, {raw_literal(want)}))')
        else:
            calls.append(f'    all.push(bad("{name}", {specs}, {toml}))')
    parts = [calls[at : at + CASES_PER_FUNCTION] for at in range(0, len(calls), CASES_PER_FUNCTION)]
    out = [
        f"/// Made by `make_cases.py` from toml-test at commit {sys.argv[2]}. Do not edit.",
        "/// Copyright (c) 2018 TOML authors, MIT, see `LICENSE-toml-test`.",
        "namespace bloodytoml_suite",
        "",
        "/// Every case of the suite for TOML 1.0 and 1.1, in the order of their names.",
        "pub fn cases() -> Vec<Case> {",
        "    let all: Vec<Case> = []",
    ]
    out += [f"    push_part_{number}(mut all)" for number in range(1, len(parts) + 1)] + ["    all", "}"]
    for number, part in enumerate(parts, 1):
        out += ["", f"priv fn push_part_{number}(mut all: Vec<Case>) {{"] + part + ["}"]
    (HERE / "cases.blood").write_text("\n".join(out) + "\n")
    print(len(names), "cases")


main()
