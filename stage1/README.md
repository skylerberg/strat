# Stage 1

This directory holds stage1, the Truss toolchain written in Truss.

| Path | Contents |
|---|---|
| `toolchain/` | A Truss project: the toolchain, one package per directory |
| `smoketest/` | A program that CI tests and runs with each compiler that it builds |
| `REGRESSIONS.md` | The claims of the retired OCaml compiler's tests that stage1 does not meet |
| `GHOST_STATE.md` | The design of ghost state in MIR |

## Updating state

Truss has no persistent data structures: `copy()` of a `List`, a `Map`, or a
record that holds them takes time in proportion to their size. A loop that
updates a value by copying it through a helper therefore takes quadratic
time. Update in place instead:

| Instead of | Write |
|---|---|
| `fn f(x: T, ...) -> T` that copies `x` to change it, called as `x = f(x, ...)` | `fn f(x: mut T, ...)`, or `fn f(x: own T, ...) -> T` that returns `own x with (...)` |
| A map value copied out, changed, and inserted again | `mut map.get_or_insert(key, default: ...).push(...)` |
| `var item = items[i].copy()`, changed, then `items[i] = own item` | `mut items[i].push(...)` |
| A list rebuilt to drop elements | `mut items.retain(...)` |
| A list rebuilt to insert one element | `mut items.insert_at(i, item: ...)` |
| `let saved = s.f.copy()`, then `s.f = []` | `let saved = own s.f`, then `s.f = []` |
| A visited list copied into each recursive call | A `mut` list, pushed before the call and popped after it |
| A lookup that returns a copy of a table's entry | `-> view T`, or `-> Option[view T]` |
| A record that copies a table's entries to serialize them | A record of `view` fields that derives `serialization.Serialize`, beside the record of owned fields that is deserialized |
| A decoded record copied into a table | An `own` parameter, whose fields move into the table |

Copy where the old value must survive, as when a scope splits into two
branches; the `.copy()` then shows the cost where it is paid.
