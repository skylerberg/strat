import argparse
import dataclasses
import re
import sqlite3
import subprocess
import sys
import tomllib
from collections import defaultdict
from pathlib import Path

repository = Path(__file__).resolve().parents[2]
toolchain = repository / "stage1" / "toolchain"
compare = repository / "stage1" / "compare"
checked_kinds = {"Function", "Method", "Constant", "Member_constant"}
public_visibilities = {"Public", "Public_opaque"}


@dataclasses.dataclass(frozen=True)
class Encoding:
    kinds: list
    visibilities: list
    check_body_stage: int
    definition_target: int
    references_marker: int


@dataclasses.dataclass(frozen=True)
class Definition:
    path: str
    kind: str
    visibility: str
    package: str
    module: str
    file: int | None
    offset: int | None
    must_be_used: bool


@dataclasses.dataclass(frozen=True)
class Database:
    definitions: list
    uses: list
    files: dict


def find_main_checkout():
    listing = subprocess.run(
        ["git", "-C", str(repository), "worktree", "list", "--porcelain"],
        capture_output=True,
        text=True,
        check=True,
    ).stdout
    return Path(listing.splitlines()[0].removeprefix("worktree "))


def read_list(text, binding, source):
    match = re.search(rf"\blet {binding}\b[^=]*=\s*\[([^\]]*)\]", text)
    if match is None:
        sys.exit(f"{source} no longer defines the list {binding}.")
    return [entry.strip() for entry in match.group(1).split(";") if entry.strip()]


def find_rank(values, value, source):
    if value not in values:
        sys.exit(f"{source} no longer lists {value}.")
    return values.index(value)


def read_number(text, pattern, source):
    match = re.search(pattern, text)
    if match is None:
        sys.exit(f"{source} no longer matches {pattern}.")
    return int(match.group(1))


def read_encoding(truss):
    sources = truss.resolve().parents[1] / "database"
    kind_source = sources / "kind.ml"
    declarations_source = sources / "declarations.ml"
    if not kind_source.is_file() or not declarations_source.is_file():
        sys.exit(
            f"{sources} lacks kind.ml or declarations.ml, which decode the database of {truss}. "
            "Pass a truss.exe that dune built."
        )
    kind_text = kind_source.read_text()
    declarations_text = declarations_source.read_text()
    stages = read_list(kind_text, "stages", kind_source)
    entities = read_list(kind_text, "entities", kind_source)
    entity_base = read_number(kind_text, r"\| Entity entity -> (\d+) \+ rank_entity entity", kind_source)
    return Encoding(
        kinds=read_list(declarations_text, "kinds", declarations_source),
        visibilities=read_list(declarations_text, "visibilities", declarations_source),
        check_body_stage=find_rank(stages, "Check_body", kind_source),
        definition_target=entity_base + find_rank(entities, "Definition", kind_source),
        references_marker=read_number(kind_text, r"\| References -> (\d+)", kind_source),
    )


def check(truss, project):
    completed = subprocess.run([str(truss), "check", "-C", str(project)], stdout=sys.stderr)
    if completed.returncode != 0:
        sys.exit(
            f"truss check failed in {project.relative_to(repository)}. "
            "A body that fails to check records no references, so fix its errors first."
        )


def is_entry_point(path, package, module):
    return module == package and path == f"{package}.main"


def read_database(project, encoding):
    location = project / ".truss" / "database.sqlite"
    connection = sqlite3.connect(f"{location.as_uri()}?mode=ro", uri=True)
    definitions = []
    paths_by_id = {}
    paths_by_path_id = defaultdict(list)
    rows = connection.execute(
        "select d.id, d.path, d.name, d.package, m.name, d.kind, d.visibility, d.ordinal, "
        "d.container, d.file, d.base from definition d left join module m on m.id = d.module"
    )
    for definition_id, path_id, path, package, module, kind, visibility, ordinal, container, file, offset in rows:
        kind_name = encoding.kinds[kind]
        definitions.append(
            Definition(
                path=path,
                kind=kind_name,
                visibility=encoding.visibilities[visibility],
                package=package,
                module=module,
                file=file,
                offset=offset,
                must_be_used=kind_name in checked_kinds
                and ordinal == 0
                and container is None
                and not is_entry_point(path, package, module),
            )
        )
        paths_by_id[definition_id] = path
        paths_by_path_id[path_id].append(path)
    references = connection.execute(
        "select distinct source, target from edge "
        "where source_kind = ? and target_kind = ? and (markers & ?) != 0",
        (encoding.check_body_stage, encoding.definition_target, encoding.references_marker),
    )
    uses = [
        (paths_by_id[source], used)
        for source, target in references
        for used in paths_by_path_id.get(target, [])
    ]
    files = {file: (name, text) for file, name, text in connection.execute("select id, name, text from file")}
    connection.close()
    return Database(definitions=definitions, uses=uses, files=files)


def find_unused(databases):
    used_by_user = defaultdict(set)
    paths = set()
    live = set()
    for database in databases:
        for user, used in database.uses:
            used_by_user[user].add(used)
        for definition in database.definitions:
            paths.add(definition.path)
            if not definition.must_be_used:
                live.add(definition.path)
    pending = list(live)
    while pending:
        for used in used_by_user.get(pending.pop(), ()):
            if used not in live:
                live.add(used)
                pending.append(used)
    return paths - live


def list_package_directories():
    return {
        tomllib.loads(manifest.read_text())["package"]["name"]: manifest.parent
        for manifest in toolchain.glob("*/truss.toml")
    }


def locate(definition, database, package_directories):
    file_name, text = database.files[definition.file]
    module_directories = definition.module.split(".")[1:]
    source = package_directories[definition.package].joinpath(*module_directories, f"{file_name}.truss")
    return source.relative_to(repository), text[: definition.offset].count(b"\n") + 1


def print_section(title, located):
    print(f"{title}: {len(located)}")
    for (source, line), definition in sorted(located, key=lambda entry: entry[0]):
        kind = definition.kind.lower().replace("_", " ")
        print(f"  {source}:{line}  {kind} {definition.path}")


def main():
    parser = argparse.ArgumentParser(
        description="List the functions and constants of stage1/toolchain that no definition in "
        "stage1/toolchain or stage1/compare uses, public ones included."
    )
    parser.add_argument(
        "--truss",
        type=Path,
        help="the truss.exe that checks the projects; its dune build directory holds the stage0 "
        "sources that decode its database (default: the main checkout's)",
    )
    arguments = parser.parse_args()
    truss = arguments.truss or find_main_checkout() / "_build/default/stage0/driver/truss/truss.exe"
    encoding = read_encoding(truss)
    for project in (toolchain, compare):
        check(truss, project)
    toolchain_database = read_database(toolchain, encoding)
    unused = find_unused([toolchain_database, read_database(compare, encoding)])
    package_directories = list_package_directories()
    located = [
        (locate(definition, toolchain_database, package_directories), definition)
        for definition in toolchain_database.definitions
        if definition.path in unused
    ]
    print_section(
        "Unused public functions and constants",
        [entry for entry in located if entry[1].visibility in public_visibilities],
    )
    print()
    print_section(
        "Unused private and internal functions and constants",
        [entry for entry in located if entry[1].visibility not in public_visibilities],
    )


if __name__ == "__main__":
    main()
