#!/usr/bin/env python3
import argparse
import json
import posixpath
import re
import subprocess
import tomllib
from collections import Counter
from collections.abc import Callable
from dataclasses import dataclass, field
from typing import ClassVar, Generic, TypeVar

SECTION_BEGIN = "<!-- change summary -->"
SECTION_END = "<!-- /change summary -->"

PARTS = [
    "Source",
    "Tests",
    "Fixtures",
    "Standard library source",
    "Standard library tests",
    "Stage 1 source",
    "Stage 1 tests",
    "Documents",
    "Other",
]

DUNE_TOKEN = re.compile(r'[()]|"(?:[^"\\]|\\.)*"|[^\s()"]+')


@dataclass(frozen=True)
class Library:
    name: str
    directory: str
    includes_subdirectories: bool
    dependencies: frozenset[str]


@dataclass(frozen=True)
class Package:
    includes_subdirectories: ClassVar[bool] = True
    name: str
    directory: str
    grants: dict[str, frozenset[str]]


Owner = TypeVar("Owner", Library, Package)


@dataclass(frozen=True)
class Comparison(Generic[Owner]):
    base: dict[str, Owner]
    head: dict[str, Owner]
    former_names: dict[str, str]

    @property
    def renamed_to(self) -> dict[str, str]:
        return {former: name for name, former in self.former_names.items()}

    def predecessor(self, name: str) -> Owner | None:
        return self.base.get(self.former_names.get(name, name))


@dataclass
class LineCount:
    added: int = 0
    removed: int = 0

    @property
    def churn(self) -> int:
        return self.added + self.removed

    def add(self, other: "LineCount") -> None:
        self.added += other.added
        self.removed += other.removed


@dataclass
class OwnerRow:
    name: str
    note: str = ""
    source: LineCount = field(default_factory=LineCount)
    tests: LineCount = field(default_factory=LineCount)

    @property
    def churn(self) -> int:
        return self.source.churn + self.tests.churn


def run(command: list[str], stdin: bytes | None = None) -> str:
    return subprocess.run(command, input=stdin, stdout=subprocess.PIPE, check=True).stdout.decode()


def is_test_code(path: str) -> bool:
    return path.startswith(("stage0/test/", "stage1/toolchain/probes/")) or path.endswith(".tests.truss")


def find_part(path: str) -> str:
    if path.endswith(".md"):
        return "Documents"
    if path.startswith("stage0/test/"):
        is_fixture = not path.endswith((".ml", ".mli")) and posixpath.basename(path) != "dune"
        return "Fixtures" if is_fixture else "Tests"
    if path.startswith("stage0/"):
        return "Source"
    if path.startswith("standard/"):
        return "Standard library tests" if is_test_code(path) else "Standard library source"
    if path.startswith("stage1/"):
        return "Stage 1 tests" if is_test_code(path) else "Stage 1 source"
    return "Other"


def parse_line_count(numstat_field: str) -> int:
    return 0 if numstat_field == "-" else int(numstat_field)


def list_line_counts(merge_base: str, head: str) -> list[tuple[str, LineCount]]:
    numstat = run(["git", "diff", "--numstat", "-z", "--no-renames", merge_base, head])
    counts = []
    for record in filter(None, numstat.split("\0")):
        added, removed, path = record.split("\t", 2)
        counts.append((path, LineCount(parse_line_count(added), parse_line_count(removed))))
    return counts


def list_renamed_files(merge_base: str, head: str) -> list[tuple[str, str]]:
    name_status = run(["git", "diff", "--name-status", "-z", "-M", merge_base, head])
    fields = name_status.split("\0")
    renamed = []
    index = 0
    while index < len(fields) and fields[index]:
        if fields[index].startswith("R"):
            renamed.append((fields[index + 1], fields[index + 2]))
            index += 3
        else:
            index += 2
    return renamed


def list_files_named(revision: str, file_name: str) -> list[str]:
    tree = run(["git", "ls-tree", "-r", "-z", "--name-only", revision])
    return [path for path in filter(None, tree.split("\0")) if posixpath.basename(path) == file_name]


def parse_dune(text: str) -> list:
    stack: list[list] = [[]]
    for token in DUNE_TOKEN.findall(text):
        if token == "(":
            stack.append([])
        elif token == ")":
            completed = stack.pop()
            stack[-1].append(completed)
        else:
            stack[-1].append(token)
    return stack[0]


def read_dependency(entry) -> str | None:
    if isinstance(entry, str):
        return entry
    if entry[:1] == ["re_export"]:
        return entry[1]
    return None


def read_libraries(revision: str) -> dict[str, Library]:
    libraries = {}
    for path in list_files_named(revision, "dune"):
        dune_file = parse_dune(run(["git", "show", f"{revision}:{path}"]))
        stanzas = [stanza for stanza in dune_file if isinstance(stanza, list) and stanza]
        includes_subdirectories = any(
            stanza[0] == "include_subdirs" and stanza[1:] != ["no"] for stanza in stanzas
        )
        for stanza in stanzas:
            if stanza[0] != "library":
                continue
            fields = {entry[0]: entry[1:] for entry in stanza[1:] if isinstance(entry, list) and entry}
            dependencies = map(read_dependency, fields.get("libraries", []))
            library = Library(
                name=fields["name"][0],
                directory=posixpath.dirname(path),
                includes_subdirectories=includes_subdirectories,
                dependencies=frozenset(filter(None, dependencies)),
            )
            libraries[library.name] = library
    return libraries


def read_packages(revision: str) -> dict[str, Package]:
    packages = {}
    for path in list_files_named(revision, "truss.toml"):
        manifest = tomllib.loads(run(["git", "show", f"{revision}:{path}"]))
        if "package" not in manifest:
            continue
        package = Package(
            name=manifest["package"]["name"],
            directory=posixpath.dirname(path),
            grants={
                dependency: frozenset(capabilities)
                for dependency, capabilities in manifest.get("dependencies", {}).items()
            },
        )
        packages[package.name] = package
    return packages


def index_by_directory(owners: dict[str, Owner]) -> dict[str, Owner]:
    return {owner.directory: owner for owner in owners.values()}


def find_owner(path: str, by_directory: dict[str, Owner]) -> Owner | None:
    directory = posixpath.dirname(path)
    if directory in by_directory:
        return by_directory[directory]
    while directory:
        directory = posixpath.dirname(directory)
        if directory in by_directory:
            enclosing = by_directory[directory]
            return enclosing if enclosing.includes_subdirectories else None
    return None


def find_former_names(
    base_owners: dict[str, Owner],
    head_owners: dict[str, Owner],
    renamed_files: list[tuple[str, str]],
) -> dict[str, str]:
    names_only_in_head = head_owners.keys() - base_owners.keys()
    names_only_in_base = base_owners.keys() - head_owners.keys()
    base_by_directory = index_by_directory(base_owners)
    head_by_directory = index_by_directory(head_owners)
    evidence: Counter[tuple[str, str]] = Counter()
    for name in names_only_in_head:
        predecessor = base_by_directory.get(head_owners[name].directory)
        if predecessor is not None and predecessor.name in names_only_in_base:
            evidence[(name, predecessor.name)] += 1
    for old_path, new_path in renamed_files:
        successor = find_owner(new_path, head_by_directory)
        predecessor = find_owner(old_path, base_by_directory)
        if (
            successor is not None
            and predecessor is not None
            and successor.name in names_only_in_head
            and predecessor.name in names_only_in_base
        ):
            evidence[(successor.name, predecessor.name)] += 1
    former_names: dict[str, str] = {}
    for (name, former), _ in evidence.most_common():
        if name not in former_names and former not in former_names.values():
            former_names[name] = former
    return former_names


def compare(
    read: Callable[[str], dict[str, Owner]],
    merge_base: str,
    head: str,
    renamed_files: list[tuple[str, str]],
) -> Comparison[Owner]:
    base_owners = read(merge_base)
    head_owners = read(head)
    return Comparison(base_owners, head_owners, find_former_names(base_owners, head_owners, renamed_files))


def format_net(count: LineCount) -> str:
    net = count.added - count.removed
    return f"{net:+d}" if net else "0"


def format_counts(count: LineCount) -> str:
    return f"{count.added} | {count.removed} | {format_net(count)}"


def format_count_row(label: str, count: LineCount) -> str:
    return f"| {label} | {format_counts(count)} |"


def format_names(names: frozenset[str]) -> str:
    return ", ".join(f"`{name}`" for name in sorted(names))


def summarize_size(line_counts: list[tuple[str, LineCount]]) -> list[str]:
    by_part = {part: LineCount() for part in PARTS}
    total = LineCount()
    for path, count in line_counts:
        by_part[find_part(path)].add(count)
        total.add(count)
    changed_parts = [part for part in PARTS if by_part[part].churn]
    if not changed_parts:
        return ["## Size", "", "No lines changed."]
    lines = ["## Size", "", "| Part | Added | Removed | Net |", "|---|--:|--:|--:|"]
    lines += [format_count_row(part, by_part[part]) for part in changed_parts]
    if len(changed_parts) > 1:
        lines.append(format_count_row("Total", total))
    return lines


def summarize_owners(
    heading: str,
    column: str,
    line_counts: list[tuple[str, LineCount]],
    owners: Comparison[Owner],
) -> list[str]:
    names_only_in_head = owners.head.keys() - owners.base.keys()
    names_only_in_base = owners.base.keys() - owners.head.keys()
    base_by_directory = index_by_directory(owners.base)
    head_by_directory = index_by_directory(owners.head)
    renamed_to = owners.renamed_to
    new_names = names_only_in_head - owners.former_names.keys()
    removed_names = names_only_in_base - renamed_to.keys()

    rows = {name: OwnerRow(name, "new") for name in new_names}
    rows |= {name: OwnerRow(name, "removed") for name in removed_names}
    rows |= {name: OwnerRow(name, f"renamed from `{former}`") for name, former in owners.former_names.items()}
    for name in owners.head.keys() & owners.base.keys():
        if owners.head[name].directory != owners.base[name].directory:
            rows[name] = OwnerRow(name, f"moved from `{owners.base[name].directory}`")

    for path, count in line_counts:
        owner = find_owner(path, head_by_directory) or find_owner(path, base_by_directory)
        if owner is not None:
            name = renamed_to.get(owner.name, owner.name)
            row = rows.setdefault(name, OwnerRow(name))
            (row.tests if is_test_code(path) else row.source).add(count)

    if not rows:
        return []
    lines = [
        f"## {heading}",
        "",
        f"| {column} | Source added | Source removed | Source net | Tests added | Tests removed | Tests net |",
        "|---|--:|--:|--:|--:|--:|--:|",
    ]
    for row in sorted(rows.values(), key=lambda row: (-row.churn, row.name)):
        label = f"`{row.name}` ({row.note})" if row.note else f"`{row.name}`"
        lines.append(f"| {label} | {format_counts(row.source)} | {format_counts(row.tests)} |")
    return lines


def summarize_library_dependencies(libraries: Comparison[Library]) -> list[str]:
    renamed_to = libraries.renamed_to
    rows = []
    for name, library in sorted(libraries.head.items()):
        predecessor = libraries.predecessor(name)
        before = (
            frozenset(renamed_to.get(dependency, dependency) for dependency in predecessor.dependencies)
            if predecessor is not None
            else frozenset()
        )
        after = library.dependencies
        if before != after:
            rows.append(f"| `{name}` | {format_names(after - before)} | {format_names(before - after)} |")
    if not rows:
        return []
    return ["## Library dependencies", "", "| Library | Added | Removed |", "|---|---|---|", *rows]


def summarize_package_dependencies(packages: Comparison[Package]) -> list[str]:
    renamed_to = packages.renamed_to
    no_capabilities: frozenset[str] = frozenset()
    rows = []
    for name, package in sorted(packages.head.items()):
        predecessor = packages.predecessor(name)
        before = (
            {renamed_to.get(dependency, dependency): grants for dependency, grants in predecessor.grants.items()}
            if predecessor is not None
            else {}
        )
        after = package.grants
        for dependency in sorted(before.keys() | after.keys()):
            granted = after.get(dependency, no_capabilities) - before.get(dependency, no_capabilities)
            revoked = before.get(dependency, no_capabilities) - after.get(dependency, no_capabilities)
            if dependency not in before:
                label = f"`{dependency}` (new)"
            elif dependency not in after:
                label = f"`{dependency}` (removed)"
            elif granted or revoked:
                label = f"`{dependency}`"
            else:
                continue
            rows.append(f"| `{name}` | {label} | {format_names(granted)} | {format_names(revoked)} |")
    if not rows:
        return []
    return [
        "## Package dependencies",
        "",
        "| Package | Dependency | Granted | Revoked |",
        "|---|---|---|---|",
        *rows,
    ]


def summarize(base: str, head: str) -> str:
    merge_base = run(["git", "merge-base", base, head]).strip()
    line_counts = list_line_counts(merge_base, head)
    renamed_files = list_renamed_files(merge_base, head)
    libraries = compare(read_libraries, merge_base, head, renamed_files)
    packages = compare(read_packages, merge_base, head, renamed_files)
    sections = [
        summarize_size(line_counts),
        summarize_owners("Libraries", "Library", line_counts, libraries),
        summarize_library_dependencies(libraries),
        summarize_owners("Packages", "Package", line_counts, packages),
        summarize_package_dependencies(packages),
    ]
    return "\n\n".join("\n".join(section) for section in sections if section)


def splice(body: str, section: str) -> str:
    begin = body.find(SECTION_BEGIN)
    if begin == -1:
        text = body.rstrip()
        return f"{text}\n\n{section}" if text else section
    end = body.find(SECTION_END, begin)
    suffix = "" if end == -1 else body[end + len(SECTION_END) :]
    return body[:begin] + section + suffix


def write_into_description(pull_request: str, summary: str) -> None:
    endpoint = f"repos/{{owner}}/{{repo}}/pulls/{pull_request}"
    body = json.loads(run(["gh", "api", endpoint]))["body"] or ""
    updated = splice(body, f"{SECTION_BEGIN}\n{summary}\n{SECTION_END}")
    if updated != body:
        request = json.dumps({"body": updated}).encode()
        run(["gh", "api", "--method", "PATCH", endpoint, "--input", "-", "--silent"], request)


def main() -> None:
    parser = argparse.ArgumentParser(
        description="Summarize the lines that a change adds and removes, and the stage0 libraries and Truss "
        "packages that it changes with their source counted apart from their tests, from the merge base of BASE "
        "and HEAD to HEAD."
    )
    parser.add_argument("base")
    parser.add_argument("head")
    parser.add_argument(
        "--pull-request",
        help="write the summary into this pull request's description instead of printing it",
    )
    arguments = parser.parse_args()
    summary = summarize(arguments.base, arguments.head)
    if arguments.pull_request:
        write_into_description(arguments.pull_request, summary)
    else:
        print(summary)


if __name__ == "__main__":
    main()
