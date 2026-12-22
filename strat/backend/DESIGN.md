# Native backend

This tree compiles MIR to machine code without a C compiler. It shares no
code with `codegen`, so either tree can be deleted without editing the other.

A function is compiled on its own:

```text
MIR ─► description ─► executable ─► lowering ─► emission ─► ssa ─► optimization ─► ssa
                                       │            ▲                       ┌──────┴──────┐
                                       ├─► expansion┤                     arm64         x86_64
                                       ├─► values ──┤                       └──────┬──────┘
                                       └─► structural                  object ─► linker ─► image
                                           runtime ─┘
```

- `description` runs in front of compilation. It alone reads the program, and it writes
  down everything that the compilation of one function needs.
- What follows reads that input and nothing else. It asks no earlier layer, and keeps
  nothing for the next function.
- The list of the functions to compile is complete before the first one is compiled. It
  comes from the front end, and nothing in this tree adds to it.

## The input of a function

`compilation_input` holds data. None of its types holds the program or MIR, so what is
compiled from it cannot read them.

| Type | States |
|---|---|
| `TypeDeclaration` | The facts of a type, and its form only where the function stores a value of the type or looks inside it |
| `Signature` | The runtime parameters and the result, what the result may borrow from, and the capabilities that are passed as evidence |
| `Data` | What the function addresses and does not call: a constant, the table of a provider, the code of an adapter |

- **The input is the list of dependencies.** A change of something that is not in it does
  not compile the function again.
- **A type behind a pointer is named without a form.** Its facts are there, because they
  say what lies beneath the pointer.
- **A type is deeper than the types that it stores.** So a computation over the parts of
  a type ends, also for a type that contains itself in a box or a buffer.
- **A type is its base type.** Refinements and proof parameters do not exist in the
  input.

## How the input is made

`description` makes the input from the checked body of an instance, the declarations
that it mentions, and `type_properties`.

1. It places the final drops and completes the dependencies of each local
   (`derive_final_bodies`).
2. It names the types and opens those that the body looks inside (`TypeDescriber`).
3. It gives each local its storage, and says where its pointers lead (`describe_locals`).
4. It finds the place, the callee, and the evidence of each operand and call.

- **A fact that MIR does not state is derived by one function that is named after it,**
  such as `derive_drops`. When the front end states the fact, that function is deleted
  and nothing behind `description` changes.
- **Dependencies come from the ownership check,** which collects them at every statement
  that writes a local. A store that MIR does not have adds its own dependency in the
  function that writes it. A source without a name is `External`. A gap therefore
  weakens an alias claim and never makes a wrong one.
- **A name stands for the same thing on both sides.** The list and the graph make a symbol
  from the same `specialization.Named`.

## Generated functions

Some functions of a program are declared nowhere: the entry of the program, of a test,
and of a group of tests, a method of a provider as a table calls it, the same method
under a lock, a function as the value of a function type, and a function that C calls.
`describe_generated` writes each as an executable graph, with the operations that
`description` uses for MIR.

- **`compile` knows no generated function.** It receives a graph and compiles it like any
  other. The copy, drop, comparison, or hash of a type is the exception: it is a
  `Routine`, and `structural` writes it from the layout of the type.
- **The front end lists each of them.** A generated function is a `specialization.Named`,
  and the list holds what it calls.
- **The six functions that the runtime calls have the runtime's symbols.** `symbol_of`
  takes them from `routines`, which declares how the runtime calls them. The tests of
  `lowering` compare each declaration with the interface of the function.
- **The definition and the reference take a symbol from one function.** So
  `compilation_input` names routines, callbacks, and tables of methods for both.
- **An entry creates the capabilities that nothing around it provides.** The entry of the
  program, of a test, and of a step of a group take them from the system's providers and
  drop those after the call (`describe_system_callee`).

### Tests

A group is the list of `test provide` functions around a test. The runner calls a test by
its index and a group by its number: `Target.Test` and `Target.TestGroup` load the
address from the table of tests.

- **The entry of a test has the signature of a closure.** It receives evidence of the
  capabilities that its group provides, so tests with other capabilities have one
  calling convention.
- **The entry of a group nests its providers.** The root calls the first provider with
  lambda 0. Lambda `k` calls the next provider with lambda `k + 1`, the one after the
  last provider calls the library's `serve_group`, and the last lambda calls a test by
  its index.
- **Evidence arrives through signatures.** The type of a provider's function parameter
  lists what the provider gives and what is around it. A lambda therefore captures no
  evidence, only the arguments that `serve_group` takes.
- **A new test does not change its group.** The group knows tests only by index, so a
  build compiles the test, its entry, and the table.

### Constants without a value

A constant whose value reaches a `todo` is a function that reports the `todo` where it is
written. MIR ends a block before its first read of such a constant, and the graph ends
that block with a call that does not return.

An edit can turn a constant from data into this function or back. The symbol stays the
same and is used differently, so the build compiles the readers of a turned constant
again.

## The data of a program

`compilation_input.StaticData` states what a program stores in read-only memory: a
constant, a table of words, or the tests. `data.render_entry` writes it as
fragments, from the layouts that `type_layouts` makes of the entry's types. Rendering
has no error, because an entry that cannot be written cannot be made:

- **A `Constant` fits its type.** Only `TypeDeclarations.state_constant` makes one, and
  it compares the value with the form of the type.
- **A table is a list of words.** No entry has an offset that could lie outside it.
- **A test names the entry of its group.** `data` numbers the groups.
- **Every other symbol follows from the entry.** The symbol of a buffer, a box, or what a
  view points to derives from the symbol and the offset that hold its address. A text
  has the symbol of its bytes.

## From a graph to SSA

A function is lowered in one pass. `lowering` reads the executable graph of the
function and writes `emission.Writer`, and no form is between the two. The other
packages of this table are the parts of that pass.

| Package | What it writes | Never imports |
|---|---|---|
| `lowering` | One body of an `executable.Graph` | `mir`, `type_properties`, `core.program` |
| `expansion` | One operation of the graph: a buffer, a check, a foreign call, a task, or evidence | `executable`, `mir`, `type_properties` |
| `values` | A value of a layout: its reads, writes, parts, and passing in a call | `executable`, `routines` except the growth of a buffer |
| `numbers` | An operation on integers or floats | `layout` |
| `structural` | The copy, drop, comparison, or hash of a type's stored parts | `executable` |
| `emission` | `emission.Body`, and an `ssa.Draft` for a body | Every package except `scalar`, `symbol`, `meaning`, `ssa`, and `regions` |

- **A value is nothing, a scalar, stored memory, or built memory.** `values.Value` holds a scalar with
  its referent, the place that it points to if it is a pointer. An SSA value does not
  say what it points to, and a store of a pointer has to relate the two.
- **A check is written by the operation that needs it.** `expansion` branches to the
  failure and continues where the check passes. `Failures` holds the branches of each
  failure at each origin, and `write_failures` writes one block for them after the body.
  A function that cannot panic has no `Failures` and no checks.
- **A loop carries its own state.** The index of a counting loop is a parameter of its
  head and never a local.
- **Capabilities and closures are not special below `expansion`.** Evidence is a record
  of words in a slot, a closure is a record of a code address and an environment, and a
  call through either is a call of an address.
- **A record of words that no type of the program names is a slot, not a layout.** An
  environment, a record of evidence, and the outputs of a foreign call have no value
  that could be copied or passed.
- **An address converted to an integer is exposed.** `values.convert` relates the
  memory that it reaches to `External`, and an access through an integer address
  is an access to `External`.
- **Hidden parameters have fixed positions.** The environment of a closure and the
  evidence record of a method come first. The evidence of a direct call and the
  capability table of a closure come after the declared parameters.
- **`emission.Writer` builds every function but `Panic`.** `runtime` builds `Panic` with
  `ssa.Builder`, because a call of `ReadFramePointer` must stay in the function
  that makes it.
- **A routine names memory of the runtime `External`.** The records of threads,
  tasks, and coroutines, and the slots whose addresses C receives, are one
  region. An access through a parameter names the parameter. `RunRoot` never accesses its environment
  itself, and relates it to `External`, because the task that it runs does.
- **The writer owns the places.** `name_root`, `extend`, and `reach` return the id of
  a place, and `reserve` and `allocate` a memory with one. Code above `emission` holds
  ids and copies no path. An id belongs to its writer; `finish` reports an unknown one.
- **An access is described once.** An operation of the writer names the place
  that it touches. `thread` partitions the places that were used into regions
  and gives each region its contents along every path. `relate` states that two
  places can name the same memory, as for the sources of a loan.
- **A call takes its effects from the callee's signature.** `Writer.call` takes
  the callee, the arguments, and the places that each argument may point to, and
  no effects. It requires `emission.accepts`: if the signature names memory behind a
  parameter, in an effect, an alias, or the source of a result, then the argument
  names memory too.
- **A call has the effects that its signature declares.** No fact about the body of a
  callee enters the function that calls it, except by inlining the body. No address is
  analyzed to find where an argument points.
- **Nothing here compares a body with its signature.** Ownership and effects come
  from the executable graph, for which the front end proved them. The interpreter
  compares each access with the declared effects as it runs, and finds what a
  comparison of the body cannot, such as a missing `relate`.
- **A signature describes a value that passes by address in pieces:** its bytes, and
  the memory behind each pointer. An effect on everything would join the value and
  its heap memory in each caller.
- **`adopt` and `discard` move ownership.** After `adopt`, only the owner's place
  names the memory. `discard` ends memory that the function did not allocate.
- **A step names its places and nothing else about memory.** The writer records a
  body without regions and contents. A call keeps its arguments, the places that
  each may point to, and the places of its results. Its effects are derived from
  them and from the callee's signature, and are not stored.
- **`finish` returns a body, and `thread` turns it into SSA with memory.** `finish`
  closes the blocks and analyzes nothing. `thread` divides the memory into regions and gives every region its contents along every path. It is a
  total function: a doubt about an alias makes a region larger and is never an
  error.
- **An access can name several places.** They are the alternatives that it may
  touch, and the partition puts them into one region.
- **A step ends a region only when no other name reaches it later.** `Adopt`,
  `Free`, `Discard`, and a call that consumes memory end a region of one object with
  one owner. A region can hold a second name of the same memory. If a later step uses
  that name, the region keeps its contents: `Free` becomes a call of the buffer
  routine, `Discard` does nothing, a call creates the region again, and the
  partition puts the memory and the owner of an `Adopt` into one region. After an
  `Adopt`, a use of the same name counts as well, until a step establishes the
  memory. No step therefore reads the empty contents of memory that has another name.
- **Who adopts memory adopts what lies beneath it.** `relate_adopted` relates each
  pointer in the adopted memory that the body uses to the same pointer in the owner.
  Without that relation the memory behind it has no name of the caller, and the
  return discards its contents.
- **Each region is searched for such a name by itself.** `list_events` goes over the
  steps once and gives each region the steps that touch it. The search starts at the
  steps that end the region and visits only blocks from which its last access can be
  reached, so its cost is the part of the graph in which the region is live.
- **Moves join regions in a disjoint set.** A move whose memory or owner cannot stay
  a region of its own joins the two. Only the joined region is searched again, and
  only its moves are decided again. A join leaves one region less, so the worklist
  ends.
- **Inlining is substitution, and it cannot fail.** `inline` works on bodies, before
  memory has regions. It renames values, slots, and blocks, replaces a place under a
  parameter by the places that the argument may point to, and replaces a place under
  a result by the places that the caller gave the result. An argument with several
  referents gives an access several places. An access through an argument that names
  no memory cannot run, and gets memory of its own. The slots of the callee are
  discarded at each of its returns.
- **What to inline is a policy of the caller of `inline`.** It is asked once for each
  call. The answer is a body, or the call remains. No stage calls `inline` yet.
- **Inlining loses little disjointness.** On the harness's 76 functions and 12
  programs, an inlined callee keeps 15,461 pairs of memory apart of which one is
  written, and 1,397 of them (9 %) share a region of the caller. There are
  therefore no alias scopes. None of 66,401 steps that end a region kept it because
  another name is used later, so that rule stays coarse. Inlining makes the bodies
  2.04 times as large before optimization.
- **A runtime routine is inlined by the same policy.** Only `Panic` has no body
  and always remains a call.
- **Only `finish` can fail,** when a block has no end or a place is unknown.

## Rules

1. Only `description` imports `core.program`, `type_properties`, or `mir`.
2. No package receives a grant of `Panic` or `RunForever`, except in
   `[test-dependencies]`. `description` is the exception, because the functions of the
   front end that it calls use both. Only `interpreter` and `examples` use `Panic`
   besides, and only tests depend on them.
3. A public function takes exactly the values it reads. No type is named
   `Context`, `State`, or `Environment`.
4. A target is a value that `build` matches once. A package other than
   `build`, a generator, `image`, and `foreign` never names an architecture.
5. The backend assumes that every contract is proven. A program built with
   `--skip-proofs` whose contracts are false has no defined behavior.
6. A search is untrusted and its checker is trusted. A pass returns an
   `ssa.Draft`, and only `ssa.check` constructs an `ssa.Function`. The register
   allocator returns a `Proposal`, and only `registers.check` constructs an
   `Allocation`. A rejected result is a defect of the compiler, which crashes
   with the name of the function.

## Total compilation

The front end decides whether a program is valid. From a checked program to
its machine code nothing fails: no function of the backend returns an error
for a program that the front end accepted, and no construct is "unhandled".
A program that the C backend compiles and this one does not is a defect.

- A combination that cannot occur has no representation. If a type of MIR or
  of the front end still allows it, that type changes.
- Where a type cannot say it, an invariant does, and the prover shows the
  other case unreachable. A crash that names a compiler bug marks a proof
  that is missing.
- The front end knows nothing of sizes, layouts, or limits of a target. A type
  can have more elements than memory has bytes, by the length of an array or
  by records that nest. Such a program compiles, and a function whose locals
  do not fit into memory ends as any function does whose frame is too large:
  the stack is exhausted.
- The distance of a call is the linker's matter. It reaches a far target
  through a stub. An arm64 function longer than `object.longest_branching_fragment`
  has no `Arm64Branch26`: its calls go through a register that holds the address,
  and so do its jumps that a branch does not reach. An image holds at most 2 GiB, since the rows of the function
  table hold signed distances of 32 bits.
- Only the edges can fail: the store, and writing the image, when the disk or
  the system refuses.

The error types that are left are a debt. Each change removes some and adds
none.

## The printed form of an executable graph

`executable` is the body of a function with every fact stated: it has the control flow of
MIR, and each operand, callee, and evidence by id. It has a printed form, one line for
each statement. The head of a function names what several lines use: types, evidence,
callees, and locals. What a line does not say, its statement does not hold.

```text
fn measure(message: Message, path: Path) -> Result[UInt64, SystemError]
  uses Tasks, FileRead
{
  concurrent {
    let text = FileRead.read_text(path)?
    let size = match message {
      Text(body) => body.length()
      Number(value) => value
      Stop => 0
    }
  }
  Ok(text.length().wrapping_add(size))
}
```

```text
fn measure (l0: read t3, l1: read t4) -> t5
  types     t0 = UInt64, t1 = String, t2 = SystemError, t3 = Message, t4 = Path,
            t5 = Result[t0, t2], t6 = Result[t1, t2], t7 = UInt32
  evidence  e0 = received 0: Tasks
            e1 = received 1: FileRead
  callees   c0 = method e1.2 (read t4) -> t6
            c1 = String.length (read t1) -> t0
            c2 to c5 = open, spawn, join, and cancel of e0
  locals    l2: t6
            l3: t1  borrowed
            l4: t0  borrowed
            l5: t5
            l6: t7
            l7: bound t1  viewed  holds l0.v0.0
            l8: t0
            l9: t5
b0:
  group g0 using c2, c3, c4, c5, winner l6                  @1
    task 0: owns l2, environment [group, e1, l1, l3, l5]
    b0:
      l2 = call c0 (view l1)                                @2
      match l2 [0: b1, 1: b2]                               @2
    b1:
      l3 = move l2.v0.0                                     @2
      finish                                                @2
    b2:
      l5 = variant 1 (move l2.v1.0)                         @2
      cancel to 1                                           @2
    task 1: owns l7, environment [group, l0, l4]
    b0:
      match l0 [0: b1, 1: b2, 2: b3]                        @4
    b1:
      bind l7 = l0.v0.0                                     @5
      l4 = call c1 (view l7)                                @6
      finish                                                @4
    b2:
      l4 = copy l0.v1.0                                     @7
      finish                                                @4
    b3:
      l4 = 0                                                @8
      finish                                                @4
  then b1
b1:
  switch l6 [1: b3], rest b2                                @1
b2:
  l8 = call c1 (view l3)                                    @9
  l8 = wrapping_add (copy l8, copy l4)                      @9
  l9 = variant 0 (copy l8)                                  @10
  drop l3                                                   @1
  return move l9                                            @10
b3:
  return move l5                                            @2
```

| Written | Meaning |
|---|---|
| `l2.v1.0` | Field 0 of variant 1 of the place `l2` |
| `l2.*` | What the pointer in `l2` points at |
| `l2[l4]` | An element. A check before the statement states that the index is in range |
| `copy l1`, `move l1` | An operand of the type of its place |
| `convert view l1 as t8` | A view of a wrapper, stored as a wrapper of views |
| `view l1`, `mut l1` | An argument that is passed in place, or a borrow |
| `s0` | A literal, which the head lists |
| `end l3, l4` | The storage of `l3` and `l4` has no contents from here to their next write |
| `@12` | The node of the source that the statement comes from |

The form decides what the types hold:

- **A place is an entry of its body.** `Body.places` holds each place once, as a root or
  as a step from an earlier place, with the id of its type. A statement holds the id of
  the place, and the printed form writes the path out.
- **An operand holds no type.** It has the type of its place. A conversion is a value of
  its own, because it is rare.
- **A local says whether its address is needed.** `viewed` means that it is only read in
  place, and `borrowed` that something keeps or changes it by address.
- **A path of a dependency is a list of steps.** It ends at the box of a boxed variant,
  because the value holds only a pointer there.
- **An environment is one ordered list,** the same for whoever builds it and for the body
  that reads it.
- **An argument holds only how it is passed.** Its mode and its type are those of the
  callee's parameter.
- **A callee is an entry of its body.** It holds the symbol, the signature, and the
  evidence that it receives. A call holds the callee's id and the arguments.
- **Evidence is an entry of its body.** A callee, a provision, and a task hold its id.
- **A task ends with an exit, not with its group.** The winner's local and the methods
  of `Tasks` that run the group are written once, at the group. Exits are numbered from 1, and 0 means that
  no task left early. The switch after a group is an ordinary switch.
- **A block stands after its predecessors.** Only `repeat` leads back, to the head of its
  loop. A region is opaque and is made only from blocks in this order, so one pass
  sees each block after every block that leads forward to it.
- **A step of a place never fails.** A bounds check is a statement of its own, with its
  own source position. It stands before the statement that uses the place. The checks
  follow the order of the operands, and those of an assignment's target come last, so a
  program reports the same first failure as in the C backend.
  Two reads of one element are one place, and each has its own check.

### The end of a local

`end l3` stands where MIR ends the scope of `l3` with `Dead`. Behind it, another local can
have the same bytes. Three rules keep that sound:

- **No borrow outlives the end.** The ownership check rejects a `Dead` of a local whose
  storage a live local borrows. A local that is bound to a view copies the view, because
  the check records no borrow of the storage that held it. A local that is bound to any
  other place is an alias of that place, has no storage, and is not in the list.
- **The end clears the drop flags of its local.** Two contracts state it. The ranges of
  `MovePaths.local_ranges` hold every move path of each ended local, and after the writes
  of `DropFlags.write_effects` every flag of a path in `effects.ended` is `false`. The
  same ranges empty the ownership state from which the plan decides whether a drop needs a
  flag, so an unflagged drop never follows an end without a write between them. No
  contract states that `resolve_block` takes the ranges from the locals of the `Dead`, or
  that the flags are cleared before the next statement and its drops.
- **A flagged drop can follow the end of its local, and its flag keeps it from running.**
  In a loop, one turn writes a local and ends it, and the next turn reaches the drop
  without the write, as for a temporary in the second operand of `&&`. With a wrong flag
  the drop would free what another local wrote into the same bytes, so nothing may leave a
  flag set at an end.

`ssa.check` cannot reject the read of such a drop. The same drop is reached in the first
turn with a local that was never written.

These paths have no `end`: one that stops the program, and any path for a parameter, a
captured local, a drop flag, or a temporary that `description` adds. Their storage lasts as
long as the function, which costs bytes and is never wrong.

A slot that is no local of the graph is reserved for the statement or for the function.
`Writer.end_statement` ends what `Writer.reserve_for_statement` reserved, and only
`values.build_value` calls that. Every other slot outlives the statement: an environment, a
record of evidence, the storage of a parameter, the element that the head of a loop pulls,
the header of a range that `locate` writes, and the words that a C call fills.

**A value that a statement built is not a location.** A statement consumes a value, but a
caller can keep a location: `Bind` stores the one that `locate` returns. The types keep
the two apart. `values.build_value` reserves a slot for the statement, lends its location to
the closure that fills it, and returns `Value.Built`, whose `Temporary` only `values` can
open. A `Location` comes from a slot of a local or of the function, from another location,
or from an address by `locate_memory`. `lend_value` lends the memory of a value to a closure
in the same way. A closure could still copy the location that it is lent.

**An address and its memory are one value.** An `emission.Memory` holds an address and the
place that it lies in, and only `emission` makes one: from a slot, an allocation, a root
outside of the function, or another `Memory` of which it is a part. A `values.Held` is a
pointer with the place that it points to, and only `values` makes one. `emission.follow_pointer`
is the one function that takes an address and a place apart from each other. It is for a
pointer whose place no construction knows: one that a call returned, one that `values` holds,
and one that a loop of `runtime` moves through a list. Its caller vouches for the pair.

## Information between layers

A layer never reconstructs what an earlier layer knew. A reconstruction can
disagree with its original, and nothing reports it. When a package has to infer
such a fact, recognize a pattern, or follow a rule that only prose states, the
type between the two layers is wrong, and the type is what changes.

1. **A type carries the fact.** The fact is stored where it is first known, in the
   value that it describes, and every later layer reads it there.
2. **An invalid value has no representation.** Two facts that must agree are one
   field. A contract proves what a type cannot express. A runtime check is for
   input from outside the compiler, and for the result of a search whose
   correctness is not proven.
3. **A checker is a fallback.** A pass whose postcondition proves its result valid
   needs no check of it.

| Fact | Known in | Lost in | Reconstructed by |
|---|---|---|---|
| Which operation a check guards | `expansion` | `ssa` | The check patterns of `SimplifyExpressions` |
| Proven ranges, orders, and disjointness | The prover | The prover's stored result | `SimplifyExpressions`, in part |

Each row is a defect to remove.

## Memory in SSA

A function partitions the memory that it accesses into regions. Two distinct
regions of a function are disjoint, unless the function writes neither: `f(x, x)`
passes one value as two parameters that `f` reads through two regions. An order
of reads is never observable, so no pass needs an alias for them. The contents of a region are an SSA value
of type `Contents(region)`, so memory needs no separate analysis.

| Step | Contents |
|---|---|
| `Load` | Reads one contents value |
| `Store`, `Copy` | Consumes the contents and defines the next |
| `Allocate` | Defines the first contents of a fresh region |
| `Adopt` | Consumes contents, defines contents of other regions, and emits no code. The memory that the consumed contents described belongs to the defined ones, as when an owner stores an owned pointer. |
| `Free` | Consumes contents and defines none. The address is always that of an allocated block, so a caller tests the capacity of a buffer first. |
| `Absent`, `Discard` | Defines or consumes contents and emits no code, so that paths agree where they join |
| `AtomicLoad`, `AtomicUpdate`, `AtomicCompareExchange` | Consumes the contents and defines the next, with sequential consistency |
| `Call` | Reads, writes, consumes, and creates contents, listed separately |

- **A region is a list of places.** A place is a root, a path from it, and an
  extent. `Exact` covers only the bytes at the path, and `Reachable` also covers
  the memory behind the pointers in them. A region lists every place that was
  merged into it, so a footprint derived from it omits none. A footprint also
  consists of places.
- **Regions come from ownership.** `regions.divide` receives the places that a
  function uses. A path steps through fields, owned pointees, and
  elements, so memory reached through one `mut` parameter is disjoint from
  memory reached through another at every depth. When a returned view can
  borrow from two places, the partition merges their regions.
- **A partition has three steps, and each place takes part in each step once.**
  `divide` compares the places of one root with each other and gives cells that do
  not overlap; places of two roots are never compared. `relate` joins two cells in a
  disjoint set and compares nothing. `number_regions` goes over the cells once and
  gives each class a number. A place keeps its cell, so its region is one lookup.
- **Disjointness follows from the cells.** The cells are pairwise apart, and a
  region is a set of cells, so two regions never overlap, whatever is joined.
  `ssa.check` tests the regions of a draft the same way, one root at a time.
- **A join takes the contents that a later step can use.** Its state starts from the
  nearest common dominator of its predecessors. A region that has no contents there
  and no later use is discarded at the end of each predecessor that defined it. The
  number of parameters therefore does not grow with the memory that each arm of a
  match uses by itself.
- **`External` is a region.** Input and output, a panic, and divergence write
  its contents. No instruction carries an effect flag.
- **One rule decides liveness.** A step is dead when nothing uses its outputs
  and it consumes no contents. `Return` and `Unreachable` use the contents
  that outlive the function. Dead store elimination is this rule.
- **Contents are linear.** At each point a region has one current contents
  value, and a step can name only that one. `ssa.check` rejects a stale name.
- **A call that frees part of a region consumes and creates it.** A region can
  merge memory of several owners, and a callee can free some of it. The call then
  lists the region under both `consumes` and `creates` and not under `writes`,
  because a step that only writes is dead when nothing reads the result.
- **A signature states a partial free as one access.** `FreePart` in a signature
  becomes `consumes` and `creates` of the region in a call.
- **Joining paths agree.** A block without a parameter for a region requires
  every predecessor to leave the same contents in it.
- **Heap memory is freed or returned.** At a `Return`, the contents of memory
  behind a pointer are freed, moved by `Adopt`, or listed. When the result
  points to it, its region has a place under `ResultMemory`.
- **A block takes contents only of a region that arrives.** `emission.thread`
  follows each region from the blocks that leave it with contents and stops where
  its contents end. A join or a loop header where a region does not arrive has no
  parameter for it, so a local that ends within an iteration is not live around
  the loop.
- **A function returns the contents that it changed.** `ssa.check` rejects a
  `Return` that omits them, because dead store elimination would delete the
  store.
- **Loads move up and never down.** A load is a pinned step. It can move to
  any point that its address and contents dominate, which needs no alias
  analysis. Loop-invariant loads follow from the same rule.
- **Locks and tasks need no construct.** A lock creates the contents of the
  shared region and an unlock consumes them. A task is a function, and its
  group is a series of calls that write `External`. The callee is reached
  through evidence, so its signature cannot name the captured locals.
- **A consumed function value may be kept.** Whatever keeps it can run it
  later, so an entry alias relates what its environment reaches to `External`.
  The locals that a task captures therefore share a region with `External` in
  the whole enclosing function.
  The function can also have captured the evidence through which its receiver is
  called, so every environment that the callee receives gets the same alias.
- **A task's environment needs no alias with `External`.** Ownership compares the
  effects of sibling tasks, so no other task writes what a task captures by
  borrow. Other tasks do change a shared value, but a function reaches its
  contents only between the calls that lock and unlock it, and both relate them
  to `External`.
- **An alias states when it holds.** An entry alias of a `Signature` holds
  while the body runs, and a return alias holds once the function has returned.
  A body begins with its entry aliases, and a call relates both.
- **Calls cross partitions by signature.** A `Signature` states its effects and
  aliases over parameters and results. `emission` replaces each parameter by the
  places that the argument may point to, and expands them to the caller's regions
  with `Partition.list_overlapping`, because the two partitions can differ.
- **An effect is a permission.** A callee that may change its argument has an
  effect of a read on static data, which never changes. A callee that consumes
  static data is an error.
- **Every drop writes `External`.** A drop can close a file handle, which is an
  integer and names no memory. Without the effect, the call is dead and is
  deleted.

## The printed form of SSA

`Draft.print` writes a function, and `print_step` writes one step. This is
`lower_row_sum` of `examples`, which adds a row of a matrix to a sum:

```text
fn 00000000000000000000000000000001 (ptr, ptr, i64, i64) -> ()
  r0 = p0.0:24
  r1 = p0.0:8.*[]
  r2 = p0.0:8.*[].0:8.*[]
  r3 = p1
values:
  v9: ptr = element v8 + v2 * 24 + 0
  v11: i64 = i64 0
  v14: i8 = less.i64 v12, v3
  v16: ptr = element v15 + v12 * 8 + 0
  v19: i64 = add.i64 v18, v17
  v21: i64 = i64 1
  v22: i64 = add.i64 v12, v21
b0 (v0: ptr, v1: ptr, v2: i64, v3: i64, v4: r0, v5: r1, v6: r2, v7: r3):
  v8: ptr = load v0 [v4]
  v10: ptr = load v9 [v5]
  jump b1 (v11, v7)
b1 (v12: i64, v13: r3):
  branch v14, b2, b3
b2 ():
  v15: ptr = load v9 [v5]
  v17: i64 = load v16 [v6]
  v18: i64 = load v1 [v13]
  store v1, v19 [v13 -> v20]
  jump b1 (v22, v20)
b3 ():
  return () [v13]
```

| Written | Meaning |
|---|---|
| `v8: ptr = ...` | The definition of a value, with its scalar type |
| `v4: r0` | A value that is the contents of the region `r0` |
| `[v4]`, `[v13 -> v20]` | Contents that a step reads, and contents that it replaces |
| `[v3 -> none]`, `[none -> v3]` | Contents that a step consumes, and contents that it creates |
| `call c0 (v1)`, `call v5 as t0 (v1)` | A call of a declared function, and a call of an address |
| `@2` | The site of a call, for backtraces |
| `c0`, `t0`, `y0`, `s0`, `r0`, `@0` | An entry of the head |

The form decides what the types hold:

- **The head holds what lines would repeat.** `Header` holds the callees, the
  signatures of computed callees, the referents whose address is taken, the
  slots, and the sites. A step holds an id. Equal ids are equal entries.
- **A pure operation is a value, not a step.** It is listed under `values`,
  because it belongs to no block.
- **Only a step that calls has a site:** `Allocate`, `Free`, and `Call`. An
  inlined site names the site of its caller, `@2 = ...:0 in @0`, so inlining
  copies no list of sites.
- **A rare and wide step is `indirect`.** A step is as large as its largest inline
  variant, which is `Store` with four ids.
- **An optimization owns its function.** It moves the blocks into the new
  function and returns that or an `ssa.Violation`. `optimize` crashes with
  the pass, the function, and the violation: a rejected result is a defect of the
  pass, and a second way to compile the function would hide it.

## The body before threading

An `emission.Body` has the same header, values, and blocks as SSA. Its steps are a
type of their own, because a step before threading names places and one after it
names contents:

```text
  q0 = p0..
  q1 = s0
  v5: i64 = load v4 at q0
  store v6, v5 at q1
  call c1 (v7 -> q1, v5) @1
```

- **Each distinct place stands once in the table of places,** and a step holds its
  id. An access that names one place is an address and an id. An access of one of
  several objects, which only inlining makes, holds a list behind an indirection.
- **The analysis asks for the regions of a place once,** not for each step.
  `OwnedRegions.overlapping` lists them for each id.

## Changes that keep a function well formed

These methods of `ssa.Function` are planned. Each takes the function as `own` and
returns a function, not a `Result`, because its contract keeps every fact of
`ssa.check`. A pass that is built only from them needs no check and no retry.
None of them changes the header or the regions.

| Method | Requires | Ensures | Used by |
|---|---|---|---|
| `add_value(operation)` | Each operand has the type that the operation takes. The operands are available together at one point. A division or a conversion is guarded | The value exists and nothing uses it. An equal operation gives the value that is there | Expressions, strength, slots |
| `replace_value(value, by)` | Both have the same scalar type. `by` is available where `value` is defined. Each division and conversion that `value` guards accepts `by` | Each use of `value` names `by` | Expressions, loads, slots |
| `remove_step(point)` | Nothing uses its scalar outputs or the contents that it creates. It consumes no contents | Each contents value that it replaced takes the place of its output | Unused steps, slots |
| `move_load(point, block)` | `block` dominates the load. The address is available at its end, and the region of the load has contents there | The load is the last step of `block` and names those contents | Hoisting |
| `add_parameter(block, type, arguments)` | `block` is not the entry. There is one argument for each edge to it, of that type and available at the end of its source | `block` has a new parameter without a use | Slots, strength |
| `change_edges(block, change)` | `change` keeps one of the edges, skips an empty block, or appends the only successor whose only predecessor is `block` | No other block changes. Blocks that are no longer reachable are gone | Control flow, switches |
| `copy_blocks(loop)` | The blocks have one entry. No value that they define is used outside, except as an argument of an edge that leaves | A second copy, with definitions of its own, that the back edges of the first enter | Unrolling |

- **They keep a function well formed, not its meaning.** `replace_value` accepts
  any value of the right type that is available. That it is an equal value is
  what the rule in the pass states, and the interpreter checks it in tests.
- **One call holds many changes,** and its contract bounds its time. A pass gives
  `replace_value` a renaming and `remove_step` a set of points. The time of a call
  is linear in the size of the function, which is its values, steps, edges, and
  arguments, plus the number of changes. A bound names nothing else, so a cost that grows with
  the program cannot enter unseen. `copy_blocks` is linear in the size of the copy too.
- **No pass removes an allocation together with its free.** `Free`, `Adopt`, and
  `Discard` consume contents, so `remove_step` rejects them, and an `Allocate` whose
  contents one of them consumes has a use. An `Allocate` goes only when nothing names
  its contents, as in a block that ends in a panic.
- **The dominator tree is the hard part.** `change_edges` and `copy_blocks` change
  it. The others keep it, and so keep every home that they do not name.

## Choosing optimizations

An optimization answers a cause of slow code, not a slow program.

1. The cause appears in many functions of the corpus: the compiler, the standard
   library, and the tools. A single benchmark is not evidence.
2. The corpus has a held-out part: every module whose path has a SHA-256 digest
   with a first byte divisible by 4, and every added program whose name does. An
   optimization must help it, and no one tunes against it. The native trials and
   the six programs of the first measurements are never held out.
3. A profitability decision uses the cost model: the target's costs, the number
   of live values, block frequency, and code size. A constant that a pass picks
   for itself is a defect.
4. A legality decision uses no chosen number, except a search limit that can
   only keep code as it was.

Executed instructions, counted by cause, are the evidence. Times only confirm it:
the order of functions alone changes the time of a program by up to 9%, so a
time is a median over random orders.

Each pass removes something that a reader of the machine code would call bad:

| Pass | Without it |
|---|---|
| `PromoteSlots` | Each local variable is stored and loaded at every use |
| `SimplifyExpressions` | Constants are computed at run time, and an offset is added to an address that another offset was added to |
| `ForwardLoads` | A field is loaded again right after it was loaded or stored |
| `RemoveUnusedSteps` | The stores of values that nothing reads remain |
| `HoistInvariants` | A loop loads the length and the buffer of its list in each iteration |
| `SimplifyControlFlow` | An inlined body keeps its jumps and its branches on constants |

`PromoteSlots` treats each cell, a scalar at one offset of a slot, as a variable.

1. The loads and stores name the cells. A worklist passes the cells of a copy's
   target on to its source. A region stays in memory if its address escapes, if
   two of its cells overlap, or if a copy covers part of a cell.
2. Each block in the iterated dominance frontier of a cell's definitions takes a
   parameter for the cell. One walk over the blocks keeps the current value of each
   cell in `BlockStates`. A copy between promoted slots gives the target's cell the
   value of the source's cell.
3. A pass back from the loads finds the parameters that a load needs. A region stays
   in memory if a needed cell is unwritten on some path.
4. Two regions with a copy between them are both promoted, or both stay in memory.
5. The function is rewritten once.

**A copy is not a load of each cell that it covers.** It may carry unwritten bytes
along, such as the payload of a variant that has none, and a load may not read
them. A copy between memory and a promoted slot would have to become such loads, so
it stays a copy, and its slot stays in memory. A pass that removes such a copy has to
move the load to where the program reads the cell: `ForwardLoads` can load from the
source of the copy in place of its target, while no store changed the source.

These are not in the list, because the source or the generator already does the work:

- **No range analysis.** A bound or an overflow that the prover discharged has no
  check. A check that it did not discharge is one that the program asked for.
- **No unrolling, no strength reduction of induction variables, no jump table formed
  from branches.** A `match` is a `Switch` from the start.

`SimplifyExpressions` has the rules that apply in a build of the compiler, by a count
of their uses. **It does not simplify a division by a constant.** The lowered code
divides by a refined value, whose claim proves that the division is defined, so the
pass sees no constant there.

### What is to change

**These steps cost more than the function that they compile.** Each has a form
without the product. A step is rewritten when it stops a build, and not before.

| Step | Cost now | Form |
|---|---|---|
| `sequence_moves` in registers | Up to n³ for n parallel moves | Count the pending readers of each location, and keep a worklist of ready moves |
| `insert_spans` in registers | A list insertion for each span of a coalesced bundle | Spans in a sorted map, the smaller bundle into the larger |
| `find_occupied` in registers | Spill slots times slot writes | One walk over the writes that widens the range of each slot |
| `evict` in registers | A search of all bundles live in the block for each eviction | The register table names the occupant at a cell |
| `passes` in registers | Held values times block parameters for each edge | One map from parameter to argument for each edge |
| `find_common_dominator` in both generators | A walk over the dominator tree for each use | Raise the latest point only while it does not dominate the use |
| The choice of a block outside loops in both generators | A walk over each dominator between use and definition | Step from loop header to loop header |
| `relax` in x86_64 | All pieces are measured again until no jump grows | A grown jump rechecks the short jumps that span it |
| `join_moves` in emission | The events of a class are sorted again after each union | Unite what the facts decide first, then analyse each class |
| `number_values` and `find_replacements` in ssa | Passes over all values until nothing changes | A depth-first walk over operands, and a worklist of the users of a replaced value |
| `Cells.find` and `list_overlapping` in regions | Each place against each cell of its root | Cells sorted by path, and a binary search |
| `add_copied_cells` in optimization | The cells of a region times the copies into it | Copies sorted by the offset of their target |

**Two forms wait for the next release.** The backend has to check with the
latest release and its standard library, and with the library of the checkout.
`meaning.wrapping_difference` exists because the two name the wrapping
subtraction differently. Two proofs in layout/interning.strat need the promise
of `Interner.intern` that a new element is the one that was given, which the
library of the release does not state.

## Proven facts in SSA

`Refine` defines a new value equal to its input with a narrower range or a
known dereferenceable extent. An operation whose safety rests on a proof takes
the refined value. A division takes a refined divisor, and an indexed access
takes a refined address. `Refine` is pinned below the branch that justifies
it, so no dependent operation can move above that branch.

`values` must therefore refine every address that is valid only under a
condition, because a pass can move a load out of a loop whose body never runs.
An address that is valid whenever its operands are defined, such as a field of
a parameter, needs no refinement.

| Operand | Claims that `ssa.check` accepts |
|---|---|
| Divisor of an unsigned division | A range without zero |
| Divisor of a signed division | A range without zero and minus one, or `DivisorOf` the same dividend |
| Float converted to an integer | `ConvertsTo` the same integer type |

`DivisorOf` names the dividend because the quotient of the least integer by
minus one traps on x86-64, and only the pair of operands excludes that case.

A generator reads no refinement. `ssa.lower` turns a function into a
`LoweredFunction`, whose steps cannot be a `Refine`, and keeps what a generator needs
in another form:

- **Each use names the refined value.** Values are numbered in the order of their
  homes, so the operands of an operation come before it, through refinements as well.
- **An operation that needs a claim is a step.** A division, a remainder, or a
  conversion to an integer becomes `Compute` where its operands are first available,
  because a generator may move any other pure operation above a branch. A constant
  operand needs no claim, so its operation stays a pure one.

Every operator names the type of its operands, and `meaning` defines its
result. Arithmetic wraps, and a shift counts its amount modulo the width. An
operation has no flag for overflow, because the refined range of its operands
carries that fact.

Pure operations have no block. `Builder.compute` returns the existing value
for an equal operation, so common subexpressions never exist. A generator
places each pure operation at its uses.

## Representation

- **`Encoding.Tag`** stores the index of the variant in declaration order.
- **`Encoding.Niche`** stores `first_value + k` for a variant other than
  `dataful`, where `k` counts the variants other than `dataful` that are
  declared before it. Any other stored value means `dataful`.
- **`Payload.Boxed`** gives the offset of the pointer to the box.
- **`object.Field`** states how the linker writes a reference. An imported
  target resolves to the address of its pointer slot, except in
  `Arm64Branch26`, which reaches a stub.

  | Field | Value |
  |---|---|
  | `Relative32` | `target + addend - address`, where `address` is the field's own. A generator accounts for the distance to the next instruction in the addend. An addend of -4 on code is a call, which can go through a call slot. |
  | `Arm64Branch26` | `(target + addend - address) / 4` in bits 0 to 25 |
  | `Arm64PageHigh21` | The distance in 4 KiB pages from the instruction to `target + addend` |
  | `Arm64PageLow12(scale)` | `(target + addend) mod 4096`, shifted right by `scale`, in bits 10 to 21 |
  | `Absolute64` | `target + addend`, at an address that is a multiple of 8 |

- **Every part of a value that travels in registers is written.** A variant
  without a payload has zeros in the parts that it does not use, so SSA has no
  undefined value. This applies wherever a sum is constructed: in `values`,
  `structural`, and `data`.
- **`structural.Component`** depends on the operation. Drop ignores `Plain` and
  `Scalar`, and copy moves their bytes. Equality, order, and hash reject `Plain`. The
  parts of a value that lie in it are written in place, and a buffer or a box is the
  call of a routine. A copy of a shared value is `Retains`, and its drop is `Releases`.

## Control flow

Control flow is reducible, and each block follows a predecessor in the list
of blocks. An edge to an earlier block targets a dominator. The dominators
therefore follow from one pass, and `ssa.check` rejects any other graph.

## Checked functions

`ssa.check` establishes that each value has one definition that dominates its
uses, that types match, that guarded operands are proven, and that contents
are linear. `Function.draft` states that every reference is in range, so a pass
can index a checked function without `Panic`. `Function.homes` is a proof function that gives the point
where each value becomes available. The theorem `uses_are_available` states for a
block that the home of each scalar operand precedes its use in a step, a
terminator, or an edge. A proof names it where it needs the fact, so the
quantifiers stay out of the context of every other proof.
`computed_values_follow_their_operands` states that a computed value is available
no earlier than its operands, and `definitions_are_homes` that the home of a
parameter is the start of its block and the home of an output the point after its
step. The order of homes is transitive. `edges_follow_the_dominator_tree` states
that the immediate dominator of an edge's target dominates its source. A computed value
that nothing uses can have no home. `blocks_are_typed`,
`computed_values_are_typed`, and `entry_takes_the_parameters` state that types
match: every operand of `Step.operands` is a scalar, every contents operand names
a region, and the arguments of an edge, a call, and a `Return` agree in number and
type with what receives them. `computed_values_are_guarded` states that a divisor is
a constant or has the claim of a `Refine` step that excludes zero, and the same for
a conversion to an integer; the claim is found at the home of the value.
`regions_are_separate` states that no two regions name overlapping places.
The facts speak of `operands_of`, `definitions_of`, and `edges_of`, which are
sequences of the specification. `Step.operands` and the other functions promise to
return them. A proof can therefore reason about a step that no code runs, which the
functions do not allow, because they allocate.
`contents_are_linear` states that contents are linear: each step takes the current
contents of a region, the contents that an edge does not pass agree on both sides,
and an exit lists every change that outlives the function. `Function.trace` is an
erased field with the contents that each block inherits, enters with, and leaves.

`ssa.check` cannot see that two regions name the same memory, because an
address carries no region. Disjointness is a claim of the partition, and each
pass that adds or relates regions must preserve it. The interpreter checks the
claim as it runs: it records the region through which each byte is reached, and
faults when another live region reaches it, when a callee reaches memory of a
region that the call does not list, or when anything reaches memory whose
contents a `Free` of another block consumed. `Adopt` and a call that changes or
consumes a region end the record.

## Runtime

The backend contains no C and no assembly source. The C runtime of `codegen`
divides into three parts:

- **Sequences of libc calls** move into the standard library as Strat code,
  as the scheduler already has. `foreign` describes the layouts and constants
  that C headers define for each target. A test compares them with the headers,
  and it is the only use of a C compiler.
- **Operations that Strat cannot express** are the routines of `runtime`,
  which it writes with `emission.Writer`. A signal handler, a thread's entry point, and `main`
  have the foreign calling convention.
- **Machine routines** switch stacks, start a stack, and check the features of
  the processor. Each native generator emits its own.

| Machine routine | Contract |
|---|---|
| `SwitchStack(save, restore)` | Stores the stack pointer at the address `save` and loads it from the address `restore`. It preserves every register that the native convention preserves. |
| `StartStack(top, entry, argument)` | Returns a stack pointer. Switching to it calls `entry(argument)` with the native convention. The first frame has a frame pointer of zero, which ends a walk of the stack. |
| `RequireFeatures()` | Ends the program with status 126 when the processor lacks a feature that the code assumes. It exists on every target and uses only the baseline instructions. |
| `ReadFramePointer()` | Returns the frame pointer of its caller, and sets up no frame of its own. |

Native code keeps a frame pointer in every function that makes a call, so that a
panic can walk the stack.

A function has a frame from its entry if it calls, addresses its stack, spills a
value, or saves a register. No other function has one.

`stack_slots.place_slots` gives each slot its offset in the frame. Both
generators add the area of their outgoing arguments, and the interpreter uses
the same offsets.

- A slot is live from an access that defines contents of a region that names it
  to the last access that such contents reach, over every block of a loop
  around them. `Absent` and `Discard` have no code and are not accesses. Slots
  whose live ranges are disjoint may share bytes.
- A slot takes no stack if no contents belong to it. `ssa.check` therefore
  rejects an access to a slot through a region that does not name the slot. It
  follows an address through computations, claims, block parameters, and
  results that point into an argument. It does not follow an address that is
  stored and loaded again, or that a call takes without an effect on it.
  `Writer.relate` has to relate the slot to the place that the stored pointer
  points at. A place on each load would not complete the check. `Copy` moves
  bytes, and SSA does not state the pointers in them, so a copied pointer would
  still arrive without its place. To state them, `Copy` would need a place for
  each pointer in the copied layout.
- No check in SSA can tell a read after the end of a slot from a guarded drop.
  Both read contents that `Absent` defined.
- In the interpreter a slot begins unwritten where it takes its bytes from
  another one, and it is unwritten again after its last contents are discarded.

A generator implements `Allocate` and `Free` as calls of
`symbol.buffer_routine_symbol`, with the size and alignment or with the address.

Thread-local values use `pthread_getspecific`, so an image needs no
thread-local relocations. A task can resume on another thread, so no pass may
keep such a value across a suspension. The call writes `External`, which
prevents it. The backend does not support the sanitizers.

## Backtraces

A call passes nothing for a backtrace. A panic walks the frame pointers and
looks up each return address, so only a panic pays for its trace.

- `Header.trace` lists the source site of a step and then the sites of the calls
  that were inlined around it, innermost first.
- A generator adds one `LineEntry` for each of them at the offset that follows a
  call, which is the return address.
- The linker keeps one row for each function that has line entries, with its
  address, its length, the number of its entries, and their address. A panic
  never returns, so its call can be the last instruction: a return address can
  equal the end of its function, and an entry's offset can equal its length. An update patches only
  the rows of the functions that it places. A panic scans the rows.
- `Panic` is the only caller of `ReadFramePointer`. It has no body to inline, and
  its call is never a tail call, because the walk would lose a caller.
- `ResizeBuffer` calls `Panic` when a size overflows. The routine has no row, so
  a walk passes over an innermost frame without a row. Any other frame without a
  row is foreign and ends the walk, because its frame pointer can hold any value.
- A walk ends at a zero frame pointer. It can end early at a foreign frame that
  keeps no frame pointer.
- A walk inside a task or a coroutine ends at the first frame of its own stack.

## Evidence

`examples` holds five functions lowered by hand. `ssa.check` accepts them and
rejects their incorrect variants, and the interpreter executes them.

| Function | Claim |
|---|---|
| `List.push` | Growth reallocates, and `Adopt` moves the elements to the new buffer |
| Sum of a nested row | A store through one parameter leaves the row's header load outside the loop |
| Locked read | A load after the unlock is stale |
| Task group | A load between the spawn and the join is stale |
| Guarded division | A refinement above its guard is false |

## Incremental builds

The front end says what changed and gives the complete list of functions to compile.
Each is described and compiled on its own, and its references are relocations for the
linker.

`stored_program` keeps what the next build needs in one SQLite file beside the
program: a row for each placed fragment, a row for each referrer of a fragment, the
rows of the function table, the layout of the regions, the parts of `build`, and the
baseline. The baseline names the revision of the code database that the program was
built from. The backend stores its bytes and does not read them. The next build
passes the baseline to the front end, which answers with the changed and the
relocated definitions.

`rows` holds the types of a row, of an edge, and of the changes to a table. A package
that owns rows defines their keys and values and does not query. The linker names the
fragments that a change needs, takes their rows, names the fragments that move, takes
the rows of their referrers, and links. A referrer of a fragment that moved relinks
only its sites of that fragment, so an edit reads the rows of what it changes and of
the referrers of what it moves.

The image carries a stamp, and the file names the stamp and the compiler that its rows
belong to. A build goes through these steps:

1. It opens a transaction that holds the write lock of the file until the end.
2. It reads the stamp of the image. The rows count only if they name this stamp.
3. It compiles the change, links it, and writes the changed rows.
4. It writes the new image to a temporary file. The old image does not change.
5. It writes the new stamp, renames the new image over the old one, and commits.

A build that stops before the rename leaves the old image and, since the transaction
rolls back, the old rows. A build that stops between the rename and the commit leaves
the new image with the old rows. Their stamps differ, so the next build is a full one.
The same holds after a loss of power, because SQLite does not sync each commit.

A second build of the same program waits for the lock and then reads the rows that
the first build stored. If SQLite cannot open or write the file, the build publishes
its image without rows, and the next build is a full one.

If the image has no stamp, or the rows do not belong to it, the build compiles the
whole program, links the whole image, and replaces every row.

`publish_build` does these steps. It takes the compilation as a function of the
stored baseline, and calls it without a baseline when the rows or the image cannot
be read or patched. The compilation returns the new baseline with the change, so the
baseline names the revision that was compiled.

## The address space

`linker` divides the address space into regions. A region has a section and a
length, and its start is the sum of the lengths before it, so regions cannot overlap.
`AddressSpace` states the origin, the page size, and the limit of a target.

- **Each region has reserved space.** `arrange` adds a quarter of the length and
  64 KiB. A later link appends a region when no region has room, and no address moves.
- **A stub serves the callers of its own region.** An arm64 code region is shorter
  than the reach of `Arm64Branch26`, so each call reaches its stub. The stub reaches
  every address of the image. x86-64 calls reach the whole image without a stub.
- **An image has a stub for each region and callee from the start.** Its calls are
  direct until the callee moves. The link then writes the stub again and
  relinks the direct callers. A changed caller whose region has no room for its new stubs
  moves to another region.
- **The entry of an image is a stub at the origin.** It branches to the entry function, so
  the entry's address never changes.
- **`RegionMap` is all that `image` learns of the addresses.** It holds the number of pages
  of each region and no address. The first region is code by its type, and begins
  with the stub of the entry. `image` derives the addresses, the file offsets, and the
  entry from it.
- **Rows that cannot be read are `DamagedPlacements`.** `stored_program` then asks for
  the code of the whole program and links it without the rows.

## The image

Each region of the linker is one segment of the file, and the file holds the whole
region. `image.render` writes the first image of a program, and a later build changes
a copy of it in place:

| Part of the file | Contents | Written by a patch |
|---|---|---|
| Header | Load commands or program headers, the entry, the stamp | Whole |
| Segments | Code, read-only data, and writable data, each followed by reserved zeros | The changed bytes in ELF, the changed pages of 16 KiB in Mach-O |
| Tables | The imports, the starts of the fixup chains, the section headers of ELF, and the map of the file, followed by reserved zeros | Whole |
| Symbols | An entry for each function, and the names, each followed by reserved zeros | The changed bytes in ELF, the changed pages of 4 KiB in Mach-O |
| Signature (Mach-O) | The hash of each page of 4 KiB | The hashes of the pages that were written |

- **The map is in the image.** It lists the segments with their addresses and
  lengths, and the imports in the order of their ordinals. The file offset of a segment
  follows from the lengths before it. A Mach-O
  file locates it with `LC_NOTE`, an ELF file with a note.
- **The stamp is `LC_UUID` or the GNU build ID.** A patch derives it from the
  previous stamp and the bytes that it writes, so no build hashes the whole file.
- **Growth is a patch.** A region that the linker appends takes the place of the
  tables, and the tables are written again behind it. They have reserved space of their
  own, and move only when they outgrow it. If the signature of a Mach-O file moves, the
  patch reads the hashes of the old file and hashes only the pages that it writes.
- **The fixup chains of Mach-O are read from the pages.** Bytes that a patch
  replaces leave their chain, and new pointers enter it.
- **An image names its functions.** The linker gives each code fragment an entry, which
  keeps its index while the function exists, and a place for its name, which is that of
  the fragment. A patch writes the entries of the functions that move, enter, leave, or
  change their length, and the names that are new. The entries and the names have a
  reserve of their own behind the tables, and are copied as a whole if they outgrow it or
  if a region takes their place. An unused name keeps its bytes until the next full build.
- **An ELF image has the section headers that tools need.** An entry of a function names
  its section, `perf` looks for the build ID in a section, and `readelf` expects the
  dynamic tables in one.

`image` reads and writes no file. A `PatchPlan` lists the ranges of the old file that
it needs and returns the writes. `image_file` reads the ranges, clones the file,
writes, and renames. It never changes the published file, because macOS can kill a
process whose signed executable changes, and Linux refuses to write to a running one.

| System | Copy |
|---|---|
| macOS | `cp -c`, a clone on APFS, else a copy |
| Linux | `cp --reflink=auto`, a clone on Btrfs and XFS, else a copy in the kernel |

A copy costs work proportional to the image. On ext4, only this step of a patch does.

## Open decisions

- **Element disjointness.** All elements of a buffer share one region. The
  proof that two indices differ is not yet represented.
- **Vectors.** SSA has no vector type.
- **Pass correctness.** `ssa.check` proves that a draft is well formed. It
  does not prove that a pass preserves behavior. Only the rules of `rules`
  carry that proof, and the interpreter tests the rest.
- **`strip`.** It refuses a Mach-O image and breaks an ELF image, because the header page,
  the map, and the reserves lie in no section.
- **Backtraces across tasks.** The C backend passes a trace to the code of a task,
  so its backtrace continues with the calls of the function that started the
  group. A walk of frame pointers does not reach that stack. The native
  backtrace of a task therefore lacks these calls.
