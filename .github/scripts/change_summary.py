#!/usr/bin/env python3
import argparse
import posixpath
import subprocess
import tomllib
from collections import Counter
from dataclasses import dataclass, field

import pull_request_description

SECTION = "change summary"

PARTS = [
    "Standard library source",
    "Standard library tests",
    "Compiler source",
    "Compiler tests",
    "Documents",
    "Other",
]

@dataclass(frozen=True)
class Package:
    name: str
    directory: str
    grants: dict[str, frozenset[str]]


@dataclass(frozen=True)
class Comparison:
    base: dict[str, Package]
    head: dict[str, Package]
    former_names: dict[str, str]

    @property
    def renamed_to(self) -> dict[str, str]:
        return {former: name for name, former in self.former_names.items()}

    def predecessor(self, name: str) -> Package | None:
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
class PackageRow:
    name: str
    note: str = ""
    source: LineCount = field(default_factory=LineCount)


def run(command: list[str]) -> str:
    return subprocess.run(command, stdout=subprocess.PIPE, check=True).stdout.decode()


def is_test_code(path: str) -> bool:
    return path.startswith("integration-tests/") or path.endswith(".tests.strat")


def find_part(path: str) -> str:
    if path.endswith(".md"):
        return "Documents"
    if path.startswith("standard/"):
        return "Standard library tests" if is_test_code(path) else "Standard library source"
    if path.startswith("integration-tests/"):
        return "Compiler tests"
    if path.startswith("strat/"):
        return "Compiler tests" if is_test_code(path) else "Compiler source"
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


def read_packages(revision: str) -> dict[str, Package]:
    packages = {}
    for path in list_files_named(revision, "strat.toml"):
        if path.startswith("integration-tests/"):
            continue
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


def index_by_directory(packages: dict[str, Package]) -> dict[str, Package]:
    return {package.directory: package for package in packages.values()}


def find_package(path: str, by_directory: dict[str, Package]) -> Package | None:
    directory = posixpath.dirname(path)
    while directory not in by_directory:
        if not directory:
            return None
        directory = posixpath.dirname(directory)
    return by_directory[directory]


def find_former_names(
    base_packages: dict[str, Package],
    head_packages: dict[str, Package],
    renamed_files: list[tuple[str, str]],
) -> dict[str, str]:
    names_only_in_head = head_packages.keys() - base_packages.keys()
    names_only_in_base = base_packages.keys() - head_packages.keys()
    base_by_directory = index_by_directory(base_packages)
    head_by_directory = index_by_directory(head_packages)
    evidence: Counter[tuple[str, str]] = Counter()
    for name in names_only_in_head:
        predecessor = base_by_directory.get(head_packages[name].directory)
        if predecessor is not None and predecessor.name in names_only_in_base:
            evidence[(name, predecessor.name)] += 1
    for old_path, new_path in renamed_files:
        successor = find_package(new_path, head_by_directory)
        predecessor = find_package(old_path, base_by_directory)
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


def compare_packages(merge_base: str, head: str, renamed_files: list[tuple[str, str]]) -> Comparison:
    base_packages = read_packages(merge_base)
    head_packages = read_packages(head)
    return Comparison(base_packages, head_packages, find_former_names(base_packages, head_packages, renamed_files))


def format_net(count: LineCount) -> str:
    net = count.added - count.removed
    return f"{net:+d}" if net else "0"


def format_count_row(label: str, count: LineCount) -> str:
    return f"| {label} | {count.added} | {count.removed} | {format_net(count)} |"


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


def summarize_packages(line_counts: list[tuple[str, LineCount]], packages: Comparison) -> list[str]:
    names_only_in_head = packages.head.keys() - packages.base.keys()
    names_only_in_base = packages.base.keys() - packages.head.keys()
    base_by_directory = index_by_directory(packages.base)
    head_by_directory = index_by_directory(packages.head)
    renamed_to = packages.renamed_to
    new_names = names_only_in_head - packages.former_names.keys()
    removed_names = names_only_in_base - renamed_to.keys()

    rows = {name: PackageRow(name, "new") for name in new_names}
    rows |= {name: PackageRow(name, "removed") for name in removed_names}
    rows |= {name: PackageRow(name, f"renamed from `{former}`") for name, former in packages.former_names.items()}
    for name in packages.head.keys() & packages.base.keys():
        if packages.head[name].directory != packages.base[name].directory:
            rows[name] = PackageRow(name, f"moved from `{packages.base[name].directory}`")

    for path, count in line_counts:
        if is_test_code(path):
            continue
        package = find_package(path, head_by_directory) or find_package(path, base_by_directory)
        if package is not None:
            name = renamed_to.get(package.name, package.name)
            rows.setdefault(name, PackageRow(name)).source.add(count)

    if not rows:
        return []
    lines = [
        "## Packages",
        "",
        "| Package | Source added | Source removed | Source net |",
        "|---|--:|--:|--:|",
    ]
    for row in sorted(rows.values(), key=lambda row: (-row.source.churn, row.name)):
        label = f"`{row.name}` ({row.note})" if row.note else f"`{row.name}`"
        lines.append(format_count_row(label, row.source))
    return lines


def summarize_package_dependencies(packages: Comparison) -> list[str]:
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
    packages = compare_packages(merge_base, head, renamed_files)
    sections = [
        summarize_size(line_counts),
        summarize_packages(line_counts, packages),
        summarize_package_dependencies(packages),
    ]
    return "\n\n".join("\n".join(section) for section in sections if section)


def main() -> None:
    parser = argparse.ArgumentParser(
        description="Summarize the lines that a change adds and removes, and the source lines, not counting "
        "tests, that it changes in each Strat package, from the merge base of BASE and HEAD to HEAD."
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
        pull_request_description.write_section(arguments.pull_request, SECTION, summary)
    else:
        print(summary)


if __name__ == "__main__":
    main()
