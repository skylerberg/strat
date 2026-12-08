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
run_or_proven_kinds = {"Test", "Theorem", "Law_proof"}


@dataclasses.dataclass(frozen=True)
class Encoding:
    kinds: list
    visibilities: list
    reference_stages: tuple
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
    is_standalone: bool


@dataclasses.dataclass(frozen=True)
class Database:
    definitions: list
    edges: list
    roots: set
    files: dict


@dataclasses.dataclass(frozen=True)
class Variants:
    declared: dict
    constructions: list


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
        reference_stages=(
            find_rank(stages, "Resolve", kind_source),
            find_rank(stages, "Check_body", kind_source),
        ),
        definition_target=entity_base + find_rank(entities, "Definition", kind_source),
        references_marker=read_number(kind_text, r"\| References -> (\d+)", kind_source),
    )


def locate_variant_tool(truss):
    tool = truss.resolve().parents[2] / "tools" / "variant_constructions" / "variant_constructions.exe"
    if not tool.is_file():
        sys.exit(f"{tool} is missing. Build it with `dune build` in the checkout that built {truss}.")
    return tool


def check(truss, project):
    completed = subprocess.run([str(truss), "check", "--skip-proofs", "-C", str(project)], stdout=sys.stderr)
    if completed.returncode != 0:
        sys.exit(
            f"truss check --skip-proofs failed in {project.relative_to(repository)}. "
            "A body that fails to check records no references, so fix its errors first."
        )


def is_entry_point(path, package, module):
    return module == package and path == f"{package}.main"


def read_database(project, encoding):
    location = project / ".truss" / "database.sqlite"
    connection = sqlite3.connect(f"{location.as_uri()}?mode=ro", uri=True)
    definitions = []
    roots = set()
    paths_by_id = {}
    paths_by_path_id = defaultdict(list)
    containers = []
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
                is_standalone=ordinal == 0 and container is None,
            )
        )
        if kind_name in run_or_proven_kinds or is_entry_point(path, package, module):
            roots.add(path)
        if container is not None:
            containers.append((container, definition_id))
        paths_by_id[definition_id] = path
        paths_by_path_id[path_id].append(path)
    edges = [(paths_by_id[container], paths_by_id[member]) for container, member in containers]
    references = connection.execute(
        "select distinct source, target from edge "
        "where source_kind in (?, ?) and target_kind = ? and (markers & ?) != 0",
        (*encoding.reference_stages, encoding.definition_target, encoding.references_marker),
    )
    edges += [
        (paths_by_id[source], used)
        for source, target in references
        for used in paths_by_path_id.get(target, [])
    ]
    for impl_path_id, type_path_id in connection.execute("select definition, type from impl"):
        for impl in paths_by_path_id[impl_path_id]:
            if type_path_id in paths_by_path_id:
                edges += [(implementing_type, impl) for implementing_type in paths_by_path_id[type_path_id]]
            else:
                roots.add(impl)
    files = {file: (name, text) for file, name, text in connection.execute("select id, name, text from file")}
    connection.close()
    return Database(definitions=definitions, edges=edges, roots=roots, files=files)


def read_variants(tool, project):
    completed = subprocess.run([str(tool), str(project)], stdout=subprocess.PIPE, text=True)
    if completed.returncode != 0:
        sys.exit(f"{tool.name} failed in {project.relative_to(repository)}.")
    declared = {}
    constructions = []
    for row in completed.stdout.splitlines():
        row_kind, *fields = row.split("\t")
        if row_kind == "declared":
            type_path, name, file, line = fields
            declared[(type_path, name)] = (Path(file).resolve().relative_to(repository), int(line))
        elif row_kind == "constructed":
            definition_path, type_path, name = fields
            constructions.append((definition_path, (type_path, name)))
        else:
            sys.exit(f"{tool.name} printed a row of an unknown kind: {row}")
    return Variants(declared=declared, constructions=constructions)


def find_live(databases):
    successors = defaultdict(set)
    live = set()
    for database in databases:
        for predecessor, successor in database.edges:
            successors[predecessor].add(successor)
        live |= database.roots
    pending = list(live)
    while pending:
        for successor in successors.get(pending.pop(), ()):
            if successor not in live:
                live.add(successor)
                pending.append(successor)
    return live


def find_unconstructed(declared, constructions, live):
    constructed = {variant for definition_path, variant in constructions if definition_path in live}
    return sorted(
        (location, (type_path, name))
        for (type_path, name), location in declared.items()
        if type_path in live and (type_path, name) not in constructed
    )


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


def describe(constructor):
    return constructor.lower().replace("_", " ")


def main():
    parser = argparse.ArgumentParser(
        description="List the definitions of stage1/toolchain that the main functions of "
        "stage1/toolchain and stage1/compare cannot reach, and the variants of reachable types "
        "that no reachable definition constructs."
    )
    parser.add_argument(
        "--truss",
        type=Path,
        help="the truss.exe that checks the projects; its dune build directory holds the stage0 "
        "sources that decode its database, and the variant_constructions tool (default: the main "
        "checkout's)",
    )
    arguments = parser.parse_args()
    truss = arguments.truss or find_main_checkout() / "_build/default/stage0/driver/truss/truss.exe"
    encoding = read_encoding(truss)
    variant_tool = locate_variant_tool(truss)
    for project in (toolchain, compare):
        check(truss, project)
    toolchain_database = read_database(toolchain, encoding)
    live = find_live([toolchain_database, read_database(compare, encoding)])
    toolchain_variants = read_variants(variant_tool, toolchain)
    compare_variants = read_variants(variant_tool, compare)
    package_directories = list_package_directories()
    reported_by_position = {}
    for definition in sorted(toolchain_database.definitions, key=lambda definition: definition.kind == "Impl"):
        if definition.is_standalone and definition.path not in live:
            reported_by_position.setdefault((definition.file, definition.offset), definition)
    located = sorted(
        ((locate(definition, toolchain_database, package_directories), definition)
         for definition in reported_by_position.values()),
        key=lambda entry: entry[0],
    )
    print(f"Unused definitions: {len(located)}")
    for (source, line), definition in located:
        print(f"  {source}:{line}  {describe(definition.visibility)} {describe(definition.kind)} {definition.path}")
    unconstructed = find_unconstructed(
        toolchain_variants.declared,
        toolchain_variants.constructions + compare_variants.constructions,
        live,
    )
    print(f"Unconstructed variants: {len(unconstructed)}")
    for (source, line), (type_path, name) in unconstructed:
        print(f"  {source}:{line}  variant {type_path}.{name}")


if __name__ == "__main__":
    main()
