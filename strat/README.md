# The compiler

This directory is a Strat project: the compiler, written in Strat, one
package per directory.

| Path | Contents |
|---|---|
| `REGRESSIONS.md` | The claims of the retired OCaml compiler's tests that the compiler does not meet |
| `GHOST_STATE.md` | The design of ghost state in MIR |
| [File modules](FILE_MODULES.md) | Module paths, ownership and acceptance criteria |
| `DEPENDENCIES.md` | The input relations of each compiler pass and their invalidation rules |
| [Loading dependencies](DEPENDENCY_LOADING.md) | Proposed loading pipeline and open questions for incremental compilation |
| [Core](CORE.md) | Design of typed Strat and the joint design checkpoint |
| [Core syntax](CORE_SYNTAX.md) | Complete proposed abstract syntax and invariants |
| [Core decisions](CORE_DECISIONS.md) | Additional design choices, consumer requirements and regression checks |

## Updating state

Strat has no persistent data structures: a structural copy of a `List`, a `Map`, or a
record that holds them takes time in proportion to their size. A loop that
updates a value by copying it through a helper therefore takes quadratic
time. Update in place instead:

| Instead of | Write |
|---|---|
| `fn f(x: T, ...) -> T` that copies `x` to change it, called as `x = f(x, ...)` | `fn f(x: mut T, ...)`, or `fn f(x: own T, ...) -> T` that returns `own x with (...)` |
| A map value copied out, changed, and inserted again | `mut map.get_or_insert(key, default: ...).push(...)` |
| `var item = copy items[i]`, changed, then `items[i] = own item` | `mut items[i].push(...)` |
| A list rebuilt to drop elements | `mut items.retain(...)` |
| A list rebuilt to insert one element | `mut items.insert_at(i, item: ...)` |
| `let saved = copy s.f`, then `s.f = []` | `let saved = own s.f`, then `s.f = []` |
| A visited list copied into each recursive call | A `mut` list, pushed before the call and popped after it |
| A map of bindings copied into each nested scope | One `mut` map and an undo log of the entries that each binding replaced, restored to a mark when the scope ends, as `Scope` in `type_checker/resolve` does |
| A lookup that returns a copy of a table's entry | `-> view T`, or `-> Option[view T]` |
| A record that copies a table's entries to serialize them | A record of `view` fields for encoding, beside a record of owned fields for decoding |
| A decoded record copied into a table | An `own` parameter, whose fields move into the table |

Copy only where the old value must survive and no log can undo the change;
the `copy` then shows the cost where it is paid.
