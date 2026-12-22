# Native backend

This tree compiles MIR to machine code without a C compiler. It shares no
code with `codegen`, so either tree can be deleted without editing the other.
Each package's types and public functions are final enough to implement
against. A body that is `todo` is unimplemented.

```text
MIR ─► elaboration ─► executable ─► resolution ─► procedure ─► translation ─► ssa ─► optimization ─► ssa
            instances ─┘                 │  glue ───┘              │                                  │
                                         ├─► expansion             │                           ┌──────┼──────┐
                                         └─► evidence              │                         arm64  x86_64  wasm
                                              structural, runtime ─┴─► emission                └──┬───┘
                                                                                               object ─► linker ─► image
```

## From MIR to SSA

`procedure` is a program format of its own: values with layouts, places, and
operations that name their failures, with no type of the front end. It separates
two questions. `elaboration` states in an `ExecutableGraph` which function a call
reaches and which evidence it passes. `resolution` answers how each type is laid
out, and where evidence and captured values are stored. `translation` answers how the machine does it.

| Package | Input | Output | Never imports |
|---|---|---|---|
| `resolution` | An `ExecutableGraph`, and the body of it to resolve | `procedure.Procedure` | `ssa`, `emission`, `regions` |
| `glue` | An instance without a MIR body | `procedure.Procedure`, or a `Datum` for a table | `mir`, `ssa`, `emission` |
| `expansion` | One foreign or runtime operation | Operations of `procedure` | `core`, `mir`, `type_properties`, `ssa`, `emission` |
| `evidence` | The parts of an evidence record or a capability table | Operations of `procedure` | `core`, `mir`, `type_properties`, `ssa`, `emission` |
| `translation` | `procedure.Procedure` | `emission.Body` | `core`, `mir`, `type_properties`, `instances` |
| `emission` | Calls of `Writer` | `emission.Body`, and an `ssa.Draft` for a body | Every package except `scalar`, `symbol`, `meaning`, `ssa`, and `regions` |

- **Capabilities and closures are not special after `resolution`.** Evidence is
  a record in a local, a closure is a record of a code address and an
  environment, and a call through either is a `procedure.Callee`.
- **Decisions are in the program.** No table beside a `Procedure` says what an
  operation means.
- **A procedure names items, not symbols.** An `Item` is an instance, a text, a
  literal, or a part of the runtime. `Procedure.list_items` and
  `Datum.list_instances` derive what a unit references, so a unit cannot name
  what it does not reference.
- **A check belongs to its operation.** `Checked` holds an operation with the block
  that it continues at when it fails, or states that it is proven not to fail.
- **A local declares what it depends on.** `Dependencies` lists the origins of the
  memory that the local's pointers reach. The writer rejects a store of a pointer
  whose origin the local does not declare.
- **An operation on a buffer is one effect.** `translation` writes a push,
  for example, as a resize when the buffer is full and a store. `expansion`
  writes the operations that call C or the runtime.
- **An address converted to an integer is exposed.** `translation` relates the
  memory that it reaches to `External`, and an access through an integer address
  is an access to `External`.
- **Hidden parameters have fixed positions.** The environment of a closure and the
  evidence record of a method come first. The evidence of a direct call and the
  capability table of a closure come after the declared parameters.
- **`emission.Writer` builds every function but `Panic`.**
  `translation`, `structural`, and `runtime` use it, and see no region, contents
  value, or block under construction. `runtime` builds `Panic` with
  `ssa.Builder`, because a call of `ReadFramePointer` must stay in the function
  that makes it.
- **A routine names memory of the runtime `External`.** The records of threads,
  tasks, and coroutines, and the slots whose addresses C receives, are one
  region. An access through a parameter names the parameter, so `finish`
  compares it with the signature. `RunRoot` never accesses its environment
  itself, and relates it to `External`, because the task that it runs does.
- **An access is described once.** An operation of the writer names the place
  that it touches. `thread` partitions the places that were used into regions
  and gives each region its contents along every path. `relate` states that two
  places can name the same memory, as for the sources of a loan.
- **A call takes its effects from the callee's signature.** `Writer.call` takes
  the callee, the arguments, and the places that each argument may point to, and
  no effects. It requires `emission.accepts`: if the signature names memory behind a
  parameter, in an effect, an alias, or the source of a result, then the argument
  names memory too.
- **An inferred footprint narrows the declared effects.** `thread` takes the
  footprints of the callees. It cuts each declared effect down to the places that the
  callee's footprint names, in the callee's own names, and then replaces them by the
  places of the arguments. The access is the weaker of the declared and the inferred
  one. A footprint records one access for a whole region, so a place that the callee
  only reads is listed as written if the callee writes other memory of its region.
  An effect that ends or creates memory stays as declared,
  except a partial free of a callee that frees nothing. No address is analyzed to
  find where an argument points.
- **`finish` compares the body with its signature.** The two are written by
  different code. An access through a parameter's own place must lie inside a
  place whose declared access permits it, and otherwise `finish` returns
  `UndeclaredEffect`. The effects describe a value that passes by address
  in pieces: its bytes, and the memory behind each pointer. `Signature.readable`
  states that the pieces add up to all that the parameter reaches, so the function
  can pass it to a callee that reads everything. It is not an effect, because an
  effect on everything would join the value and its heap memory in each caller.
- **The comparison is incomplete.** For a pointer that the function loaded from
  its own memory, `finish` knows only the region that it reaches. If the function
  also put memory of its own into that region, an access counts as an access to
  that memory, and an undeclared write to a parameter is not reported. `finish`
  cannot detect a false signature that the body does not contradict, or a missing
  `relate`. Only a run after the release passes finds those.
- **`adopt` and `discard` move ownership.** After `adopt`, only the owner's place
  names the memory. `discard` ends memory that the function did not allocate.
- **A step names its places and nothing else about memory.** The writer records a
  body without regions and contents. A call keeps its arguments, the places that
  each may point to, and the places of its results. Its effects are derived from
  them and from the callee's signature, and are not stored.
- **`finish` returns a body, and `thread` turns it into SSA with memory.** `finish`
  checks the ownership of memory and the declared effects. `thread` divides the
  memory into regions and gives every region its contents along every path. It is a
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
- **What to inline is a policy of `build`.** `inline` asks once for each call. The
  answer is a body, or the call remains. `build` offers the body of a function
  without a loop or recursion, with at most 40 instructions, to its callers. The
  offered body has its own calls inlined, unless it then has more than 80
  instructions. The inlined bodies of one caller have at most 1000.
- **Inlining loses little disjointness.** On the harness's 76 functions and 12
  programs, an inlined callee keeps 15,461 pairs of memory apart of which one is
  written, and 1,397 of them (9 %) share a region of the caller. There are
  therefore no alias scopes. None of 66,401 steps that end a region kept it because
  another name is used later, so that rule stays coarse. Inlining makes the bodies
  2.04 times as large before optimization.
- **A runtime routine is inlined by the same policy.** Only `Panic` has no body
  and always remains a call.
- **Only `finish` can fail.** It reports a block without an end, heap memory that
  is neither freed nor reached from the result, an access to memory that `adopt`
  moved, and an undeclared effect.

## The printed form of a procedure

A procedure is written like an executable graph, one line for each statement. The
head names what several lines use: layouts, items, callees, places, and locals. What a
line does not say, its statement does not hold.

```text
fn sum_lengths(texts: List[String]) -> UInt64 {
  var total: UInt64 = 0
  for index in 0..texts.length() {
    total = total + texts[index].length()
  }
  total
}
```

```text
fn i0 (p0: read %1) -> %0
  layouts   %0 = i64
            %1 = {%2}
            %2 = view buffer of %3
            %3 = {%4}
            %4 = owned buffer of %5
            %5 = i8
            %6 = ptr to nothing
            %7 = view buffer of %5
  items     i0 = sum_lengths
            i1 = List[String].length
            i2 = String.length
            i3 = routine Panic
            i4 = "index out of bounds"
            i5 = "arithmetic overflow"
  callees   c0 = i1 (read %1) -> %0
            c1 = i2 (read %3) -> %0
            c2 = i3 (%6, %0, %6) -> never
  locals    p0: %1 in register   holds incoming p0
            l0: %0 in register
            l1: %0 in register
  loops     w0 at b1
b0:
  l0 = 0                                                    @2
  v0: %0 = call c0 (copy p0)                                @3
  l1 = 0                                                    @3
  jump b1                                                   @3
b1 in w0:
  v1: %0 = copy l1                                          @3
  v2: %5 = less.u64 v1, v0                                  @3
  branch v2, b2, b5                                         @3
b2 in w0:
  v3: %0 = index p0.0, v1 else b3                           @4
  v4: %0 = call c1 (in p0.0[v3])                            @4
  v5: %0 = add.u64 copy l0, v4 else b4                      @4
  l0 = v5                                                   @4
  v6: %0 = wrapping_add.64 v1, 1                            @3
  l1 = v6                                                   @3
  jump b1                                                   @3
b3:
  v7: %7 = text i4                                          @4
  v8: %6 = copy v7.address                                  @4
  v9: %0 = copy v7.length                                   @4
  v10: %6 = site @4                                         @4
  diverge c2 (v8, v9, v10)                                  @4
b4:
  v11: %7 = text i5                                         @4
  v12: %6 = copy v11.address                                @4
  v13: %0 = copy v11.length                                 @4
  v14: %6 = site @4                                         @4
  diverge c2 (v12, v13, v14)                                @4
b5:
  return copy l0                                            @6
```

| Written | Meaning |
|---|---|
| `v3: %0 = ...` | The definition of a value. Its layout stands here and nowhere else |
| `p0.0`, `l2.v1.0`, `l2.*` | A field, a field of a variant, and what a pointer points at |
| `p0.0[v3]` | An element. `v3` is the result of an `index`, so the place needs no check |
| `v7.address`, `v7.length` | A field of the header of a buffer |
| `copy l0`, `move l0`, `v4`, `1` | An operand |
| `in p0.0[v3]` | An argument that is passed in place |
| `else b3` | The block that a failed check goes to. A check that is proven has no `else` |
| `call v5 as c1 (...)` | A call of a computed address with the interface of `c1` |
| `holds l1`, `behind external` | The origins of the pointers in a local, and of those behind them |

The form decides what the types hold:

- **A layout is an entry of the table of layouts.** A place, a value, a parameter, and
  an element hold its id. A comparison of two layouts is a comparison of two ids.
- **A step holds no offset and no size.** `.0` is field 0 of the layout of its base,
  and that layout states the offset. Whoever needs the offset has the table.
- **A place is an entry of the procedure**, a root or a step from an earlier place. A
  statement holds its id, and the printed form writes the path out.
- **A value is a number.** Its layout is an entry of the procedure, which its
  definition writes. An operand holds the number only.
- **A callee is an entry of the procedure:** a function, with its name and its
  interface, or the interface alone if the address is computed. A call holds the
  function's id, or the address and the id of its interface.
- **An item is an entry of the procedure.** What a unit references is the list in the
  head, and no walk over the statements finds it.
- **A record of words that no type of the program names is a slot, not a layout.** An
  environment, a record of evidence, and the outputs of a foreign call are written as
  `v1: ptr = slot 24 bytes`. Its words are `v1.* + 8`: a pointer, an offset, and a scalar
  or a pointer. There is no place for the whole slot, so nothing copies or passes it.
- **A wide statement stands behind one indirection**, with its operands. A record of ten
  fields does not set the size of an addition.

This is the form that the types change to. Callees and places have it. A place that a
statement holds is the id of its entry and its layout, and an operand that moves a value
names the value, not a place. Today a place, a value, and an element hold a whole
layout, items stand in the operations, and a wide statement has no indirection.

## Rules

1. Only `instances`, `elaboration`, `resolution`, `glue`, `foreign`, `runtime`,
   and `build` import a package of the compiler. `strat.toml` enforces this and
   the table above. Every other package depends on `standard` and on `backend`
   packages.
2. No package receives a grant of `Panic` or `RunForever`, except in
   `[test-dependencies]`. `driver` grants `RunForever` to `build`, whose
   discovery of instances has no measure: the front end rejects unbounded
   instantiation, but no contract states the bound. `elaboration` wraps the drop
   elaboration of `mir`, which uses `Panic` and `RunForever`, so it and `build`,
   its only caller, receive both. Only `interpreter` and `examples` use `Panic`, and
   only tests depend on them.
3. A public function takes exactly the values it reads. No type is named
   `Context`, `State`, or `Environment`.
4. A target is a value that `build` matches once. A package other than
   `build`, a generator, `image`, and `foreign` never names an architecture.
5. Wasm shares nothing below SSA. `wasm` defines its own fragments and
   assembles its own modules, so `object`, `linker`, and `image` contain nothing
   about Wasm.
6. The backend assumes that every contract is proven. A program built with
   `--skip-proofs` whose contracts are false has no defined behavior.
7. A search is untrusted and its checker is trusted. A pass returns an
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

A graph has a printed form, one line for each statement. The head of a function
names what several lines use: types, evidence, callees, and locals. What a line does
not say, its statement does not hold.

`backend.description` makes the graph from checked MIR, in front of the compilation of a
function. The graph and the declarations of its types in `backend.compilation_input` are
all that the later passes read. They see neither MIR nor the program.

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
| `l2[l4]`, `l2[l4]!@12` | An element whose index is proven in range, and one whose index is checked at node 12 |
| `copy l1`, `move l1` | An operand of the type of its place |
| `convert view l1 as t8` | A view of a wrapper, stored as a wrapper of views |
| `view l1`, `mut l1` | An argument that is passed in place, or a borrow |
| `s0` | A literal, which the head lists |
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
- **A step holds a source position only if it is checked.** A step that is proven in
  range cannot fail there.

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
| Which operation a check guards | `procedure` | `ssa` | The check patterns of `SimplifyExpressions` |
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
- **A function returns the contents that it changed.** `ssa.check` rejects a
  `Return` that omits them, because dead store elimination would delete the
  store.
- **Loads move up and never down.** A load is a pinned step. It can move to
  any point that its address and contents dominate, which needs no alias
  analysis. Loop-invariant loads follow from the same rule.
- **Locks and tasks need no construct.** A lock creates the contents of the
  shared region and an unlock consumes them. A task is a procedure, and its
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
  function and returns that or an `ssa.Violation`. `optimize` stops at the first
  violation and reports the pass and the function as a `Defect`. The build then
  starts from the stored function again without that pass.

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
   for itself is a defect. The budgets of `UnrollLoops`, the three bounds of inlining, and the
   free strides of `ReduceStrength` are such defects.
4. A legality decision uses no chosen number, except a search limit that can
   only keep code as it was.

Executed instructions, counted by cause, are the evidence. Times only confirm it:
the order of functions alone changes the time of a program by up to 9%, so a
time is a median over random orders.

## Proven facts in SSA

`Refine` defines a new value equal to its input with a narrower range or a
known dereferenceable extent. An operation whose safety rests on a proof takes
the refined value. A division takes a refined divisor, and an indexed access
takes a refined address. `Refine` is pinned below the branch that justifies
it, so no dependent operation can move above that branch.

`translation` must therefore refine every address that is valid only under a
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
  undefined value. This applies wherever a sum is constructed: in `translation`,
  `structural`, and `data`.
- **`structural.Component`** depends on the operation. Drop ignores `Trivial`,
  `Bytes`, and `Scalar`. Copy moves the bytes of `Bytes` and `Scalar`.
  Equality, order, and hash accept `Scalar` for a scalar and reject `Bytes`,
  so a nested aggregate is `Calls`. A view, a shared value, and a handle have
  no `Subject`, and `glue` writes their operations.

## Control flow

Control flow is reducible, and each block follows a predecessor in the list
of blocks. An edge to an earlier block targets a dominator. The dominators
therefore follow from one pass, and `ssa.check` rejects any other graph.

## Checked functions

`ssa.check` establishes that each value has one definition that dominates its
uses, that types match, that guarded operands are proven, and that contents
are linear. `Function.draft` states that every reference is in range, so a pass
can index a checked function without `Panic`. `Function.homes` gives the point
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

A frame can begin after the entry, but always before the first call.
`registers.place_frames` decides where, from an accepted allocation, and proves
that every block that uses a spill slot or a preserved register has one. A
generator names only the blocks that call or address the stack.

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

The caller drives a build in batches. `Discovery.start` finds the units to examine,
`next_request` names the code of the next batch, and `lower` compiles or stores each
function of the batch and finds the units that it references. The caller drops the
batch before it loads the next one. `compile_change` then needs nothing of the front
end. No table of the program's code exists: a function is in memory while one job
works on it, and in the artifact store otherwise.

The key of a lowered unit is the digest of the unit, of the checked MIR of its
enclosing function, and of the declarations that its lowering read. A key needs no
elaboration.

A read of a declaration records itself. `declarations` holds the program and the
type facts, and gives no access to either except through accessors that take a
`mut Reads`. An accessor records the definition that it looks up. `instances` and
`elaboration` pass a `Reads` along, and `representation.Types` holds one for
`resolution` and `glue`. `build` takes it after each unit, so no pass returns a list
of dependencies. A `Memo` keeps the reads that computed each value and
records them again on a hit, so a cached layout has the dependencies of a computed
one. The digest of a type covers its type facts. The front end reports a type as
changed when its facts change, also when only the type of a field was edited. The
expansion of the MIR belongs to the front end and lists its own reads.

A function is lowered together with its lambdas and tasks, from one elaboration. A
stage runs workers that take one function at a time from a queue, so no function waits
for others that a worker holds. A worker of the lowering keeps a cache of the types
that it describes. The cache is a memo and does not change the dependencies that a
function records, and a stage returns its results in the order of its input, so the
results do not depend on the schedule. A worker also settles what it lowers: it makes
the record of the unit, its key, and its sites.

In development the same job threads, optimizes, and generates each function, and
stores only its machine code. In a release the job stores the lowered body. A walk
from the callees upwards then visits each group of functions that call each other: it
inlines the bodies that the callees offer, threads the result with the callees'
footprints, and infers the footprints, escapes, and result ranges of the group. A
recursive group is threaded a second time with its own footprints. The published
relations of a function are these three and the body that it offers, with the
relations of the functions that this body calls. A caller depends on the published
relations of its callees and on nothing else, so an edit that leaves them unchanged
does not visit the callers. At the end each function whose code or callees changed is
optimized and generated by itself.

A build that misses a stored body of an unchanged function reports `EvictedCode` and
leaves the state as it was. The caller then builds with `Changes.Unknown`, which
examines every unit and lowers what the store lacks.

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

If the image has no stamp, or the rows do not belong to it, the build starts from an
empty program. It reuses the artifacts of `store`, links the whole image, and replaces
every row.

`publish_build` does these steps. It takes the compilation as a function, which it
calls again with an empty program when the linked program, the placements, or the
image is damaged. The compilation returns the new
baseline with the change, so the baseline names the revision that was compiled.

The linked program has four indexes: the units of a definition's body, its readers,
the units with positions in it, and the callers of a symbol. The callers of a release
are the units that call the symbol in their written body or in their threaded code. An
edit rewrites an entry only when a unit enters or leaves it.

Of the units that reference a symbol, and of the units that own a fragment, the
program holds only the number. The edges of a unit before and after an edit say how
the number changes, so an edit costs work proportional to the edges of the edited
units and not to the number of units that share a symbol or a fragment. A runtime
routine calls program functions that it does not reference, so a caller does not
count as a referrer.

A count finds every unreachable function except one that a cycle of unreachable
functions references. An incremental development image can hold such functions. They
cost space, an edit selects them like any other unit, and a new reference to one
therefore finds current code. A release lists the whole program and holds none. A test
that compares an incremental image with a clean one compares what is reachable.

A development build costs work proportional to the change. Discovery starts at the changed
instances and explores a reference only when no earlier build reached it, so an
unchanged instance is neither read nor visited.

A relocated definition moves in its file and keeps its body. The linked unit names
the record of its lowering by digest. The build reads the positions from that
record and renders the sites of the unit again. It computes no key and lowers
nothing. If the store holds another record, the build settles the unit as a changed
one.

Declared effects come from a signature. An inferred footprint comes from a body
and only narrows them. A development build uses only declared effects, so an
edit of a body recompiles the instances of that function and nothing else. A release build
also uses the summary of each callee and the two other relations of `relations`.
Each is stored separately, so a changed escape does not invalidate a consumer of a
range.

A release starts at the changed functions and works towards their callers. A caller
enters when the output digest of a callee's relation changes, and not before. The
summaries propagate first, along the calls of the written bodies. The escapes and
the result ranges follow, along the calls of the threaded code, because an inlined
body brings calls into a function that its source does not contain. The index of
callers holds the calls of both.

A function enters together with its recursive group, which the linked unit records.
An added call can create a group. The build then searches from the callee downwards
and from the caller upwards in turn, and stops when one side is exhausted. If the two
meet, all transitive callers of the caller enter.

A release refuses a program that reaches a `todo`, an `echo`, or an unfinished
proof. `LinkedProgram.trace` lists what the program reaches, so the compiler
knows it only after it has generated the changed units. A refused release
therefore costs a compilation. It leaves the previous executable in place.

## The address space

`linker` divides the address space into regions. A region has a section and a
length, and its start is the sum of the lengths before it, so regions cannot overlap.
`AddressSpace` states the origin, the page size, and the limit of a target.

- **A release has exact regions.** `arrange_release` reserves every block before it
  computes an address, so a region is as long as its blocks.
- **A development image has reserved regions.** `arrange` adds a quarter of the length
  and 64 KiB. A later link appends a region when no region has room, and no address
  moves.
- **A stub serves the callers of its own region.** An arm64 code region is shorter
  than the reach of `Arm64Branch26`, so each call reaches its stub. The stub reaches
  every address of the image. x86-64 calls reach the whole image without a stub.
- **A development image has a stub for each region and callee from the start.** Its calls are
  direct until the callee moves. The link then writes the stub again and
  relinks the direct callers. A changed caller whose region has no room for its new stubs
  moves to another region.
- **The entry of an image is a stub at the origin.** It branches to the entry function, so
  the entry's address never changes.
- **`RegionMap` is all that `image` learns of the addresses.** It holds the number of pages
  of each region and no address. The first region is code by its type, and begins
  with the stub of the entry. `image` derives the addresses, the file offsets, and the
  entry from it.
- **Damaged rows are `DamagedPlacements`.** The caller links the whole program again
  from an empty `ProgramState`.

## The image of a development build

Each region of the linker is one segment of the file, and the file holds the whole
region. `image.render` writes a release, whose regions have no reserved space.
`image.render_patchable` writes a development image, which a later build changes
in place of its copy:

| Part of the file | Contents | Written by a patch |
|---|---|---|
| Header | Load commands or program headers, the entry, the stamp | Whole |
| Segments | Code, read-only data, and writable data, each followed by reserved zeros | The changed bytes in ELF, the changed pages of 16 KiB in Mach-O |
| Tables | The imports, the starts of the fixup chains, and the map of the file, followed by reserved zeros | Whole |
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
- **A development image has no symbol table.** Its names would be stale after a
  patch.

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
