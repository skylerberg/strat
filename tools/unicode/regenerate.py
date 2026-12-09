import argparse
import hashlib
import urllib.request
from pathlib import Path

here = Path(__file__).resolve().parent
repository = here.parents[1]
library_table_path = repository / "standard" / "text" / "unicode_data" / "unicode_data.truss"
forbidden_characters_path = repository / "stage1" / "toolchain" / "lexer" / "forbidden_characters.truss"

grapheme_break_names = ["CR", "LF", "Control", "Extend", "ZWJ", "Regional_Indicator", "Prepend", "SpacingMark", "L", "V", "T"]
conjunct_break_names = ["Consonant", "Extend", "Linker"]
alias_kinds = ["correction", "control", "figment"]
table_row_length = 12
forbidden_row_length = 3


def download(data):
    data.mkdir(parents=True, exist_ok=True)
    for line in (here / "sources.txt").read_text().splitlines():
        expected, url = line.split()
        file = data / url.rsplit("/", 1)[1]
        if not file.is_file():
            with urllib.request.urlopen(url) as response:
                file.write_bytes(response.read())
        actual = hashlib.sha256(file.read_bytes()).hexdigest()
        if actual != expected:
            raise SystemExit(f"{file}: expected SHA-256 {expected}, found {actual}")


class Database:
    def __init__(self, data):
        self.data = data

    def read_records(self, name):
        records = []
        for line in (self.data / name).read_text(encoding="utf-8").split("\n"):
            line = line.removeprefix("﻿").split("#", 1)[0]
            if line.strip():
                records.append([field.strip() for field in line.split(";")])
        return records


def parse_code_point(text):
    return int(text, 16)


def parse_code_points(text):
    return [parse_code_point(part) for part in text.split(" ") if part]


def parse_code_point_range(text):
    first, separator, last = text.partition("..")
    return (parse_code_point(first), parse_code_point(last if separator else first))


def merge(ranges):
    merged = []
    for first, last in sorted(ranges):
        if merged and first <= merged[-1][1] + 1:
            merged[-1] = (merged[-1][0], max(last, merged[-1][1]))
        else:
            merged.append((first, last))
    return merged


def subtract(ranges, removed):
    def cut(first, last, rest):
        if not rest:
            return [(first, last)]
        (removed_first, removed_last), *remaining = rest
        if removed_last < first or removed_first > last:
            return cut(first, last, remaining)
        pieces = []
        if removed_first > first:
            pieces += cut(first, removed_first - 1, remaining)
        if removed_last < last:
            pieces += cut(removed_last + 1, last, remaining)
        return pieces

    return merge([piece for first, last in ranges for piece in cut(first, last, removed)])


def select_property(records, name):
    return merge(parse_code_point_range(record[0]) for record in records if len(record) > 1 and record[1] == name)


def flatten(ranges):
    return [bound for first, last in ranges for bound in (first, last)]


def collect_runs(values):
    runs = []
    for code, value in values:
        if runs and runs[-1][1] == code - 1 and runs[-1][2] == value:
            runs[-1][1] = code
        else:
            runs.append([code, code, value])
    return [number for run in runs for number in run]


class Character:
    def __init__(self, code, category, combining=0, decomposition="", upper="", lower=""):
        self.code = code
        self.category = category
        self.combining = combining
        self.decomposition = decomposition
        self.upper = upper
        self.lower = lower


def read_characters(records):
    characters = []
    range_start = None
    for fields in records:
        code = parse_code_point(fields[0])
        name = fields[1]
        category = fields[2]
        if name.endswith(", First>"):
            range_start = code
        elif name.endswith(", Last>"):
            start = code if range_start is None else range_start
            characters += [Character(start + offset, category) for offset in range(code - start + 1)]
            range_start = None
        else:
            characters.append(Character(code, category, int(fields[3]), fields[5], fields[12], fields[13]))
            range_start = None
    return sorted(characters, key=lambda character: character.code)


def number_category(category):
    numbers = {"Cc": 6, "Cf": 7, "Cs": 8, "Co": 9, "Cn": 10}
    if category in numbers:
        return numbers[category]
    classes = {"L": 0, "M": 1, "N": 2, "P": 3, "S": 4, "Z": 5}
    if category[0] not in classes:
        raise SystemExit(f"an unknown category: {category}")
    return classes[category[0]]


def expand(code, mapped):
    if len(mapped) == 2:
        return [code, mapped[0], mapped[1], 0]
    if len(mapped) == 3:
        return [code, *mapped]
    raise SystemExit(f"the expansion of U+{code:04X} has {len(mapped)} code points, not two or three")


def list_special_casing(records, column):
    expansions = []
    for fields in records:
        if len(fields) < 4 or any(fields[4:]):
            continue
        mapped = parse_code_points(fields[3] if column == "upper" else fields[1])
        if len(mapped) > 1:
            expansions.append(expand(parse_code_point(fields[0]), mapped))
    return [number for expansion in sorted(expansions) for number in expansion]


def list_fold_mappings(records):
    return [
        number
        for fields in records
        if len(fields) in (3, 4) and fields[1] == "C"
        for number in (parse_code_point(fields[0]), parse_code_point(fields[2]))
    ]


def list_fold_expansions(records):
    expansions = [
        expand(parse_code_point(fields[0]), parse_code_points(fields[2]))
        for fields in records
        if len(fields) >= 3 and fields[1] == "F"
    ]
    return [number for expansion in sorted(expansions) for number in expansion]


def read_decomposition_steps(characters):
    steps = {}
    for character in characters:
        parts = [part for part in character.decomposition.split(" ") if part]
        if not parts:
            continue
        if parts[0].startswith("<"):
            steps[character.code] = ("compatibility", [parse_code_point(part) for part in parts[1:]])
        else:
            steps[character.code] = ("canonical", [parse_code_point(part) for part in parts])
    return steps


def decompose_fully(steps, code, is_compatibility):
    kind, parts = steps.get(code, (None, []))
    if kind == "canonical" or (kind == "compatibility" and is_compatibility):
        return [whole for part in parts for whole in decompose_fully(steps, part, is_compatibility)]
    return [code]


def pool_decompositions(decompositions):
    index = []
    pool = []
    for code, parts in decompositions:
        index += [code, len(pool), len(parts)]
        pool += parts
    return index, pool


def list_composition_pairs(characters, steps, excluded):
    pairs = []
    for character in characters:
        kind, parts = steps.get(character.code, (None, []))
        is_excluded = any(first <= character.code <= last for first, last in excluded)
        if kind == "canonical" and len(parts) == 2 and not is_excluded:
            pairs.append([parts[0], parts[1], character.code])
    return [number for pair in sorted(pairs) for number in pair]


def list_grapheme_ranges(breaks, core, emoji):
    properties = {}

    def add(number, ranges):
        for first, last in ranges:
            for code in range(first, last + 1):
                properties[code] = number | properties.get(code, 0)

    for index, name in enumerate(grapheme_break_names):
        add(index + 1, select_property(breaks, name))
    for index, name in enumerate(conjunct_break_names):
        conjunct = [parse_code_point_range(fields[0]) for fields in core if fields[1:3] == ["InCB", name]]
        add(16 * (index + 1), merge(conjunct))
    add(64, select_property(emoji, "Extended_Pictographic"))
    return collect_runs(sorted(properties.items()))


def render_table(name, numbers):
    lines = [f"internal let {name}: Array[UInt32, {len(numbers)}] = ["]
    for start in range(0, len(numbers), table_row_length):
        lines.append("  " + ", ".join(str(number) for number in numbers[start : start + table_row_length]) + ",")
    lines.append("]")
    return "\n".join(lines) + "\n"


def render_library_tables(database):
    unicode_data = database.read_records("UnicodeData.txt")
    core = database.read_records("DerivedCoreProperties.txt")
    property_list = database.read_records("PropList.txt")
    width = database.read_records("EastAsianWidth.txt")
    normalization = database.read_records("DerivedNormalizationProps.txt")
    breaks = database.read_records("GraphemeBreakProperty.txt")
    emoji = database.read_records("emoji-data.txt")
    special_casing = database.read_records("SpecialCasing.txt")
    case_folding = database.read_records("CaseFolding.txt")
    characters = read_characters(unicode_data)
    steps = read_decomposition_steps(characters)

    def list_in_categories(categories):
        return flatten(merge((character.code, character.code) for character in characters if character.category in categories))

    def list_simple_mappings(select_mapping):
        return [
            number
            for character in characters
            if select_mapping(character)
            for number in (character.code, parse_code_point(select_mapping(character)))
        ]

    canonical_index, canonical_pool = pool_decompositions(
        (character.code, decompose_fully(steps, character.code, False))
        for character in characters
        if steps.get(character.code, (None,))[0] == "canonical"
    )
    compatibility_index, compatibility_pool = pool_decompositions(
        (character.code, decompose_fully(steps, character.code, True))
        for character in characters
        if decompose_fully(steps, character.code, True) != decompose_fully(steps, character.code, False)
    )
    tables = [
        ("alphabetic_ranges", flatten(select_property(core, "Alphabetic"))),
        ("numeric_ranges", list_in_categories({"Nd", "Nl", "No"})),
        ("uppercase_ranges", flatten(select_property(core, "Uppercase"))),
        ("lowercase_ranges", flatten(select_property(core, "Lowercase"))),
        ("cased_ranges", flatten(select_property(core, "Cased"))),
        ("case_ignorable_ranges", flatten(select_property(core, "Case_Ignorable"))),
        ("wide_ranges", flatten(merge(select_property(width, "W") + select_property(width, "F")))),
        ("zero_width_ranges", list_in_categories({"Mn", "Me", "Cf", "Cc"})),
        ("xid_start_ranges", flatten(select_property(core, "XID_Start"))),
        ("xid_continue_ranges", flatten(select_property(core, "XID_Continue"))),
        ("bidi_control_ranges", flatten(select_property(property_list, "Bidi_Control"))),
        ("uppercase_mappings", list_simple_mappings(lambda character: character.upper)),
        ("lowercase_mappings", list_simple_mappings(lambda character: character.lower)),
        ("fold_mappings", list_fold_mappings(case_folding)),
        ("uppercase_expansions", list_special_casing(special_casing, "upper")),
        ("lowercase_expansions", list_special_casing(special_casing, "lower")),
        ("fold_expansions", list_fold_expansions(case_folding)),
        ("category_ranges", collect_runs((character.code, number_category(character.category)) for character in characters)),
        (
            "combining_class_ranges",
            collect_runs((character.code, character.combining) for character in characters if character.combining),
        ),
        ("canonical_decomposition_index", canonical_index),
        ("canonical_decomposition_pool", canonical_pool),
        ("compatibility_decomposition_index", compatibility_index),
        ("compatibility_decomposition_pool", compatibility_pool),
        (
            "composition_pairs",
            list_composition_pairs(characters, steps, select_property(normalization, "Full_Composition_Exclusion")),
        ),
        ("grapheme_ranges", list_grapheme_ranges(breaks, core, emoji)),
    ]
    return "\n".join(render_table(name, numbers) for name, numbers in tables)


def list_forbidden_ranges(database):
    core = database.read_records("DerivedCoreProperties.txt")
    property_list = database.read_records("PropList.txt")
    general_categories = database.read_records("DerivedGeneralCategory.txt")
    bidi_control = select_property(property_list, "Bidi_Control")
    control = select_property(general_categories, "Cc")
    ignorable = subtract(
        select_property(core, "Default_Ignorable_Code_Point"),
        [(0x200C, 0x200D)] + select_property(property_list, "Variation_Selector"),
    )
    return merge(bidi_control + subtract(control, [(0x09, 0x0A), (0x0D, 0x0D)]) + ignorable)


def list_forbidden_names(database, forbidden):
    aliases = {}
    for fields in database.read_records("NameAliases.txt"):
        if len(fields) == 3:
            aliases.setdefault((parse_code_point(fields[0]), fields[2]), fields[1])
    names = []
    for fields in database.read_records("UnicodeData.txt"):
        code = parse_code_point(fields[0])
        if not any(first <= code <= last for first, last in forbidden):
            continue
        alias = next((aliases[(code, kind)] for kind in alias_kinds if (code, kind) in aliases), None)
        name = alias if alias is not None else None if fields[1].startswith("<") else fields[1]
        if name is not None:
            names.append((code, name))
    return names


def render_forbidden_characters(database):
    forbidden = list_forbidden_ranges(database)
    ranges = [f"CodeRange(start: 0x{first:04X}, stop: 0x{last:04X})" for first, last in forbidden]
    lines = ["type CodeRange(start: UInt32, stop: UInt32)", ""]
    lines.append(f"let forbidden_ranges: Array[CodeRange, {len(ranges)}] = [")
    for start in range(0, len(ranges), forbidden_row_length):
        lines.append("  " + ", ".join(ranges[start : start + forbidden_row_length]) + ",")
    lines += ["]", "", "fn find_forbidden_name(code: UInt32) -> Option[view String] {", "  match code {"]
    lines += [f'    0x{code:04X} => Some("{name}")' for code, name in list_forbidden_names(database, forbidden)]
    lines += ["    _ => None", "  }", "}"]
    return "\n".join(lines) + "\n"


def main():
    parser = argparse.ArgumentParser(
        description="Download the Unicode Character Database files that sources.txt pins, and write the "
        "standard library's Unicode tables and the lexer's table of forbidden characters from them."
    )
    parser.add_argument("--data", type=Path, default=here / "data", help="the directory that holds the downloaded files")
    arguments = parser.parse_args()
    download(arguments.data)
    database = Database(arguments.data)
    library_table_path.write_text(render_library_tables(database))
    forbidden_characters_path.write_text(render_forbidden_characters(database))


main()
