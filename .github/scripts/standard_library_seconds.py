#!/usr/bin/env python3
import argparse
import json
import re
import subprocess
from pathlib import Path

TABLE = Path(__file__).resolve().parents[2] / "stage0" / "test" / "standard_library_seconds.tsv"
PROVED_MODULE = re.compile(r"(\d+\.\d) s, \d+ queries solved: (standard(?:\.\w+)*)$")


def run_gh(*arguments):
    return subprocess.run(["gh", *arguments], check=True, capture_output=True, text=True).stdout


def find_latest_main_run():
    runs = json.loads(
        run_gh(
            "run", "list", "--branch", "main", "--workflow", "ci.yml", "--status", "success",
            "--limit", "1", "--json", "databaseId",
        )
    )
    return str(runs[0]["databaseId"])


def read_seconds(run):
    jobs = json.loads(run_gh("run", "view", run, "--json", "jobs"))["jobs"]
    seconds = {}
    for job in jobs:
        if not job["name"].startswith("proofs"):
            continue
        for line in run_gh("run", "view", run, "--job", str(job["databaseId"]), "--log").splitlines():
            match = PROVED_MODULE.search(line)
            if match:
                seconds[match.group(2)] = match.group(1)
    return seconds


def main():
    parser = argparse.ArgumentParser(
        description="Write the seconds that each module of the standard library took to prove in a CI run."
    )
    parser.add_argument("run", nargs="?", help="the CI run, by default the latest that passed on main")
    run = parser.parse_args().run or find_latest_main_run()
    seconds = read_seconds(run)
    if not seconds:
        raise SystemExit(f"run {run} logged no module's proof")
    TABLE.write_text("".join(f"{module}\t{seconds[module]}\n" for module in sorted(seconds)))
    print(f"wrote the seconds of {len(seconds)} modules from run {run} to {TABLE}")


main()
