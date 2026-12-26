#!/usr/bin/env python3
import argparse
import subprocess
from dataclasses import dataclass

import pull_request_description

SECTION = "types and signatures"
HEADING = "## Public types and signatures"
LISTED_CHANGE_LIMIT = 50
TABLE_HEADINGS = {"type": "Type", "signature": "Signature", "capability": "Capability"}


@dataclass(frozen=True)
class Change:
    action: str
    kind: str
    name: str
    former_name: str | None = None

    @property
    def description(self) -> str:
        return f"moved from `{self.former_name}`" if self.former_name else self.action


def parse_change(line: str) -> Change:
    action, kind, name, *origin = line.split(" ")
    if action == "moved":
        return Change(action, kind, name, former_name=origin[1])
    return Change(action, kind, name)


def count(number: int, singular: str, plural: str) -> str:
    return f"{number} {singular if number == 1 else plural}"


def summarize_changes(changes: list[Change]) -> str:
    if not changes:
        return ""
    listed = changes[:LISTED_CHANGE_LIMIT]
    lines = [HEADING]
    for kind, table_heading in TABLE_HEADINGS.items():
        rows = [f"| `{change.name}` | {change.description} |" for change in listed if change.kind == kind]
        if rows:
            lines += ["", f"| {table_heading} | Change |", "|---|---|", *rows]
    if len(changes) > len(listed):
        types = count(sum(change.kind == "type" for change in changes), "public type", "public types")
        signatures = count(
            sum(change.kind == "signature" for change in changes), "public signature", "public signatures"
        )
        capabilities = count(
            sum(change.kind == "capability" for change in changes), "public capability", "public capabilities"
        )
        lines += [
            "",
            f"This pull request adds, changes, moves, or removes {types}, {signatures}, and {capabilities}. "
            f"The tables list the first {len(listed)}.",
        ]
    return "\n".join(lines)


def summarize(base: str, head: str, strat_diff: str) -> str:
    merge_base = subprocess.run(
        ["git", "merge-base", base, head], stdout=subprocess.PIPE, check=True
    ).stdout.decode().strip()
    completed = subprocess.run([strat_diff, merge_base, head], capture_output=True)
    if completed.returncode != 0:
        message = completed.stderr.decode().strip().removeprefix("error: ")
        reason = message or f"it exited with status {completed.returncode}"
        return f"{HEADING}\n\n`strat-diff` could not compare the revisions: {reason}"
    return summarize_changes([parse_change(line) for line in completed.stdout.decode().splitlines()])


def main() -> None:
    parser = argparse.ArgumentParser(
        description="Summarize the public types and signatures that a change adds, changes, moves, or removes, "
        "from the merge base of BASE and HEAD to HEAD, as strat-diff lists them."
    )
    parser.add_argument("base")
    parser.add_argument("head")
    parser.add_argument("--strat-diff", required=True, help="the strat-diff program to run")
    parser.add_argument(
        "--pull-request",
        help="write the summary into this pull request's description instead of printing it",
    )
    arguments = parser.parse_args()
    summary = summarize(arguments.base, arguments.head, arguments.strat_diff)
    if arguments.pull_request:
        pull_request_description.write_section(arguments.pull_request, SECTION, summary)
    else:
        print(summary)


if __name__ == "__main__":
    main()
