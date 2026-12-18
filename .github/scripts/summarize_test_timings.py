import json
import os
import sys
from collections import defaultdict


def module_of(test_name: str) -> str:
    prefix, separator, _ = test_name.partition(".test ")
    if separator:
        return prefix
    prefix, separator, _ = test_name.partition('."')
    if separator:
        return prefix
    if "/" in test_name:
        return test_name.rsplit("/", 1)[0]
    parts = test_name.rsplit(".", 1)
    return parts[0] if len(parts) == 2 else test_name


def format_seconds(microseconds: int) -> str:
    return f"{microseconds / 1_000_000:.3f}s"


def main() -> None:
    if len(sys.argv) != 3:
        sys.stderr.write("usage: summarize_test_timings.py REPORT_JSON TITLE\n")
        sys.exit(2)
    report_path, title = sys.argv[1], sys.argv[2]
    if not os.path.exists(report_path):
        sys.stderr.write(f"missing test report: {report_path}\n")
        return
    with open(report_path, "r", encoding="utf-8") as handle:
        raw = handle.read().strip()
    if not raw:
        return
    try:
        report = json.loads(raw)
    except json.JSONDecodeError:
        sys.stderr.write(raw + "\n")
        return

    diagnostics = report.get("diagnostics", [])
    for diagnostic in diagnostics:
        sys.stderr.write(json.dumps(diagnostic) + "\n")

    tests = report.get("tests", [])
    passed = report.get("passed", 0)
    failed = report.get("failed", 0)

    for entry in tests:
        if entry.get("outcome") != "passed":
            outcome = entry.get("outcome", "failed")
            name = entry.get("name", "")
            microseconds = entry.get("microseconds", 0)
            print(f"{outcome} {name} ({microseconds} us)")
            message = entry.get("message")
            if message:
                print(f"  {message}")
            output = entry.get("output")
            if output:
                print("  output:")
                print(output, end="" if output.endswith("\n") else "\n")
        echoed = entry.get("echoed")
        if echoed:
            print(echoed, end="" if echoed.endswith("\n") else "\n")

    total_microseconds = sum(entry.get("microseconds", 0) for entry in tests)
    print(
        f"{passed} passed, {failed} failed "
        f"(total test time: {format_seconds(total_microseconds)} across {len(tests)} tests)"
    )

    by_module: dict[str, list[int]] = defaultdict(list)
    for entry in tests:
        by_module[module_of(entry.get("name", ""))].append(entry.get("microseconds", 0))

    sorted_modules = sorted(
        by_module.items(),
        key=lambda item: sum(item[1]),
        reverse=True,
    )
    print("\nModule totals:")
    for module_name, durations in sorted_modules[:20]:
        print(
            f"  {format_seconds(sum(durations)):>8}  "
            f"({len(durations):>4} tests, max {format_seconds(max(durations))})  {module_name}"
        )

    slowest = sorted(tests, key=lambda entry: entry.get("microseconds", 0), reverse=True)[:25]
    print("\nSlowest tests:")
    for entry in slowest:
        microseconds = entry.get("microseconds", 0)
        cached_note = " [cached]" if entry.get("cached") else ""
        print(
            f"  {format_seconds(microseconds):>8}  ({microseconds:>10} us){cached_note}  "
            f"{entry.get('name', '')}"
        )

    summary_path = os.environ.get("GITHUB_STEP_SUMMARY")
    if summary_path:
        lines = [
            f"### {title}",
            "",
            f"{passed} passed, {failed} failed — total test time {format_seconds(total_microseconds)} across {len(tests)} tests.",
            "",
            "| Module | Tests | Total | Max |",
            "| --- | ---: | ---: | ---: |",
        ]
        for module_name, durations in sorted_modules[:15]:
            lines.append(
                f"| `{module_name}` | {len(durations)} | {format_seconds(sum(durations))} | {format_seconds(max(durations))} |"
            )
        lines.extend(
            [
                "",
                "| Test | Microseconds | Seconds |",
                "| --- | ---: | ---: |",
            ]
        )
        for entry in slowest[:20]:
            microseconds = entry.get("microseconds", 0)
            escaped_name = entry.get("name", "").replace("|", "\\|")
            lines.append(
                f"| `{escaped_name}` | {microseconds} | {format_seconds(microseconds)} |"
            )
        lines.append("")
        with open(summary_path, "a", encoding="utf-8") as handle:
            handle.write("\n".join(lines))


if __name__ == "__main__":
    main()
