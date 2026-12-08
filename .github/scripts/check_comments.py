#!/usr/bin/env python3
import os
import sys


HASH_NAMES = {".gitignore", ".ocamlformat", ".ocamlformat-ignore"}
HASH_EXTENSIONS = {".sh", ".yml", ".txt", ".tsv", ".toml", ".py"}
DUNE_NAMES = {"dune", "dune-project"}


def find_syntax(path):
    base = os.path.basename(path)
    _, ext = os.path.splitext(base)
    if ext in {".ml", ".mli"}:
        return ("ocaml", ())
    if ext == ".mly":
        return ("markers", ("/*", "//", "(*"))
    if ext in {".c", ".js"}:
        return ("markers", ("/*", "//"))
    if ext == ".css":
        return ("markers", ("/*",))
    if ext in {".html", ".md"}:
        return ("markers", ("<!--",))
    if base in DUNE_NAMES:
        return ("markers", (";", chr(35) + "|"))
    if base in HASH_NAMES or ext in HASH_EXTENSIONS:
        return ("hash", ())
    if ext in {".truss", ".opam"}:
        return ("skip", ())
    return None


def has_hash_at_word_start(line):
    marker = chr(35)
    start = 0
    while True:
        index = line.find(marker, start)
        if index == -1:
            return False
        if index == 0 or line[index - 1] in (" ", "\t"):
            return True
        start = index + 1


def list_ocaml_comment_lines(text):
    lines = []
    length = len(text)
    index = 0
    line = 1
    while index < length:
        character = text[index]
        if character == "\n":
            line += 1
            index += 1
            continue
        if character == '"':
            index += 1
            while index < length:
                if text[index] == "\\":
                    if index + 1 < length and text[index + 1] == "\n":
                        line += 1
                    index += 2
                    continue
                if text[index] == "\n":
                    line += 1
                if text[index] == '"':
                    index += 1
                    break
                index += 1
            continue
        if character == "'" and index + 2 < length:
            if text[index + 1] == "\\":
                end = index + 2
                while end < length and end <= index + 6 and text[end] != "'" and text[end] != "\n":
                    end += 1
                if end < length and text[end] == "'":
                    index = end + 1
                    continue
            elif text[index + 1] != "\n" and text[index + 2] == "'":
                index += 3
                continue
        if character == "{":
            tag_end = index + 1
            while tag_end < length and (text[tag_end].islower() or text[tag_end] == "_"):
                tag_end += 1
            if tag_end < length and text[tag_end] == "|":
                closer = "|" + text[index + 1 : tag_end] + "}"
                end = text.find(closer, tag_end + 1)
                if end != -1:
                    line += text.count("\n", index, end + len(closer))
                    index = end + len(closer)
                    continue
        if character == "(" and index + 1 < length and text[index + 1] == "*":
            lines.append(line)
            depth = 1
            index += 2
            while index < length and depth > 0:
                if text[index] == "\n":
                    line += 1
                    index += 1
                elif text[index : index + 2] == "(*":
                    depth += 1
                    index += 2
                elif text[index : index + 2] == "*)":
                    depth -= 1
                    index += 2
                else:
                    index += 1
            continue
        index += 1
    return lines


def list_comment_lines(path, syntax):
    kind, markers = syntax
    if kind == "skip":
        return []
    with open(path, "r", encoding="utf-8", errors="surrogateescape") as handle:
        text = handle.read()
    if kind == "ocaml":
        return list_ocaml_comment_lines(text)
    if kind == "markers":
        return [
            index + 1
            for index, line in enumerate(text.split("\n"))
            if any(marker in line for marker in markers)
        ]
    shebang = chr(35) + "!"
    return [
        index + 1
        for index, line in enumerate(text.split("\n"))
        if has_hash_at_word_start(line) and not (index == 0 and line.startswith(shebang))
    ]


def main(arguments):
    failures = []
    for path in arguments:
        syntax = find_syntax(path)
        if syntax is None:
            failures.append(
                f"{path}: no comment syntax is known for this type of file; "
                "add it to .github/scripts/check_comments.py"
            )
        else:
            for line_number in list_comment_lines(path, syntax):
                failures.append(f"{path}:{line_number}: remove this comment")
    for failure in failures:
        print(failure)
    return 1 if failures else 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
