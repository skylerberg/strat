# Ownership design

Strat has mutable value semantics. A value owns its resources and carries its dependencies. A loan delegates access to part of a value. Moving a value transfers the resources and dependencies together. The storage occupied by a variable has a separate identity from the value it contains.

## Semantic kernel

Build a standalone package depending only on the standard library. Keep source positions, diagnostics, MIR, type inference, symbol tables, worklists and caches outside the kernel. Use opaque types, invariants, exhaustive matching, proof functions, postconditions and theorems. Separate the specification from efficient representations. Make the set of trusted assumptions explicit.

A place is a root followed by projections. Distinguish fields, tuple elements, variant payloads, indices and ranges. Structural comparison yields disjointness, overlap or an explicit obligation. Distinct indices and nonintersecting ranges can require arithmetic proofs. Distinct fields of indexed elements are disjoint whether the indices coincide or differ. A structural change to a collection can invalidate all its elements.

An authority belongs to an owner or a loan. Shared and exclusive loans delegate authority from a parent. Reborrowing suspends incompatible uses of the parent only on the delegated part. Returning authority requires all dependent delegations to have ended. Preserve the path through which access is exercised.

The primitive operations initialize, read, move, borrow, write, end a loan and destroy storage. Derive access requirements directly from each operation. A projected write needs a valid base. Resolve implicit Plain copies before consumption. Only explicit copies duplicate Copyable values with owned storage. Composite values retain the structure of their dependencies. Distinguish borrowing storage from inheriting dependencies already carried in a value. A missing fact must never silently authorize access.

Specify unique ownership, initialization, valid dependencies, valid delegation, exclusive access and resource conservation. Establish safety of initial configurations and preservation by every admitted step. Show why the invariants exclude dangling and conflicting accesses. Keep conditional decisions distinct from unconditional permissions. Every condition must reach the prover. Rejection produces a semantic witness that reporting can explain later.

## Abstract interpretation

Define which concrete states an abstract state represents. Joins must include both inputs. Possible moves, loans and dependencies accumulate by union. Definite initialization and authority require intersection. Transfer must overapproximate every concrete successor. Admission must imply legality for every represented state. Prove the dataflow laws and that a fixed point accounts for all reachable edges. Use a finite abstraction with no guessed iteration bound. Preserve component precision for records and variants. Summarize dynamic collections conservatively. End loans at last use including transitive uses and reborrows.

## Contracts and interpretation

Verify each function against its signature. Callers rely only on verified contracts. Model reads, consumption, modification footprints, returned loans, and dependency transfer into every output, including mutable parameters. Resolve simultaneous outputs against the same incoming state. The clause `views self` permits borrowing receiver storage. The clause `views in self` permits dependencies carried inside the receiver. The distinction matters for generic containers. Respect `modifies`, stable slice lengths, invariant restoration and `final` at the end of mutable borrows.

Interpret typed MIR exhaustively. Use resolved modes, types, liveness and move paths from earlier stages. Avoid an independently maintained instruction graph. Account for temporaries, pattern bindings, evaluated assertions, closure captures, callable contracts, implicit capability providers and all exit paths. Preserve the external pipeline and lint contract. Return violations, disjointness obligations and borrow resolutions. Keep diagnostic construction and source formatting separate.

Use the same compatibility law for simultaneous arguments, scoped loans and structured tasks. Compare siblings, distinct iterations and the cursor producer. Include accesses through values and captures. Join and cancellation must restore authority and account for outstanding resources.

## Construction and evaluation

1. Build the independent semantic model and safety predicates.
2. Implement primitive operations and check preservation proofs before connecting compiler code.
3. Establish the abstract domain, joins, transfer and refinement.
4. Define modular ownership contracts.
5. Interpret typed MIR.
6. Model structured concurrency.
7. Integrate diagnostics and prover facts.
8. Check packages, then evaluate the finished implementation with active integration tests and CI.
9. Evaluate excluded defects independently at the end.

The design draws on Hylo projections, Swift exclusivity and lifetime dependence, Rust move paths and loan origins, and the value semantics of Aeneas. Passing tests supplies evidence. A soundness claim additionally requires proofs connecting the kernel, abstraction, interpretation and execution.

## Complexity and refinement

Charge a dependency for its source and component projections. Order dependencies by source, relation and component so projection and embedding can stream in order. Look up a holder by binary search. Bound admission by the holders scanned and the active dependencies compared. Require zero allocations for lookup, inclusion and admission. Account for materialization separately. Establish allocation contracts for growing collections before claiming a heap bound.

Bound stored paths by the sum of projection counts across accessed places in the function. Preserve a conservative summary of omitted projections. Prove distinct encodings for distinct bounded facts. Charge a pending block to a new reachable block or a new dependency at its entry. Prove termination and bound transfer calls by final entry facts. Require every reachable successor to include its incoming transfer.

Attach safety and cost contracts to executable operations. Check preservation through every adapter. A conditional permission requires discharge of every outstanding disjointness obligation. Reserve integration tests for the completed design.

## Verification boundary

The kernel models one accessed place relative to its owner. A flow represents the concrete cell when its availability includes the cell's initialization state and its active dependencies account for every conflicting reader and writer. Admission quantifies over all such cells. A conditional admission assumes discharge of the recorded disjointness obligations. The adapter maps their index and slice projections to the prover's expression identifiers. The prover emits a projection event at each relevant index or slice evaluation. Lowering traverses both arms of each branch. At the later endpoint it emits one assertion for every earlier occurrence of the opposite endpoint. The path to the assertion supplies the current execution condition. Each assertion requires separation under the earlier occurrence's guard. Nested selections require every slice offset to be available. Overlapping guards must agree on the offset. A missing endpoint rejects the body.

The postcondition on assertion generation counts checks against the prior occurrences. The argument for coverage relies on Core emitting every evaluation, the command traversal visiting it under the correct condition, and the prover modeling loops and tasks faithfully. A proof of correspondence between concrete executions and that traversal remains open.

The transfer proofs cover kernel operations on dependencies. MIR lowering, type classification, liveness, move paths, contract selection, capture analysis and task scheduling supply semantic inputs. Proving that those inputs cover concrete executions remains a separate obligation. Replay checks inclusion at every reachable control-flow edge.

The solver counts a first visit and each new dependency once per block. The bound on transfer calls uses the final number of such facts. The termination measure uses a representational ceiling only to prove well-foundedness. Path encoding establishes finiteness without fixing an iteration limit. A bound on transfer calls leaves the cost and termination of the callback itself to its implementation.

The release standard library provides no allocation contract for growing a list. Lookup, comparison, inclusion, and admission have zero-allocation contracts. Heap allocation for materialized state and total work across MIR interpretation remain outside these bounds.

## Operations and authority

An operation pairs an action with an address. A direct address names storage. A view permits shared access. A mutable dereference identifies the projection holding the delegate. Admission requires a nonempty set of exclusive sources at that projection. A shared alternative prevents a write, even when another predecessor provided exclusive authority. Only exclusive storage edges supply write targets. A write through an absent or ambiguous delegate cannot replace the binding. A unique static path permits replacement. A set of possible targets or a dynamic target requires accumulation.

A loan retains both storage dependencies and suspensions. Each reborrow projects the ancestor edges and adds a suspension at the immediate exclusive parent. An exclusive suspension excludes reads and writes. A shared suspension freezes writes. Suspension edges convey no write authority and impose no storage lifetime on the handle. Liveness starts from the MIR boundary and active scopes. The kernel follows storage edges to a fixed point so a live loan keeps dependencies inside the borrowed value live. Resolution uses liveness at the program point.

A slice has fixed extent. A summarized projection carries the extent of the original target. A reborrow of the same target retains that extent. Projecting a field or an element selects a new target. Replacement, consumption and unrestricted modification require every possible target of a delegate to permit structural change. A declared mutable list result can designate a slice. For exclusive storage, an explicit `views` clause requires the exact named path on every return. Shared dependencies may originate below that path. A `views in` clause selects carried dependencies. Callers reborrow that address with its existing restrictions. A method returning a generic element cannot construct a slice of that element type for every instantiation.

Core passes a read argument by value when the type permits an implicit copy on read. Evaluation materializes that copy before evaluating later arguments. MIR resolves each operand demand to a read, copy, loan, move or rejected implicit move. A move path can become vacant only for a consuming use. A rejected implicit move leaves the source initialized. Copying a value transfers its dependencies independently of the storage that contained it. Reading through a shared view retains the existing loan. Reborrowing a mutable delegate projects the resource and suspends the parent.

MIR distinguishes invoking a function from passing its value. A closure keeps its captured bindings alive because the environment stores their addresses. Read captures borrow the projected resources that the closure reads. Mutable captures describe effects to activate at invocation. Function values carry their dependencies through storage, copies, moves and returns. The type of an aggregate records whether it can contain a function that modifies captures.

Each call site has one instantiated contract. The solver and replay share it. An indirect contract pairs the callable place with its function signature. A MIR call with a result initializes a whole local. The invocation binds that destination to its possible sources. An argument grants read access to its whole place. An explicit modification clause grants write access only to the listed places. An omitted parameter has an empty write set. A whole parameter grants access to all its fields. MIR retains assignment targets from proof blocks for the same check. Type facts describe the references, function values and type parameters that can carry dependencies through a value. Each modification records the possible sources for its destination before dataflow begins. A function value retains its parameter modes through assignment. A rigid type parameter cannot accept an arbitrary concrete function. An invocation can also transfer dependencies through its result. Unknown sources contribute to every destination that can carry dependencies. An inaccessible field path forces a whole-argument approximation. Core publishes the effective signature with the receiver in its implementation position. A selected method uses its implementation contract. A deferred call uses the declared operation contract during ownership analysis.

A provider scope binds the implementations as simultaneous arguments. Core combines the receiver modification footprints of every provided method. MIR identifies the scope with a loan and ends it on every exit. The scope retains the implementation storage and transitively keeps its contents live. An exclusive loan covers the borrowed place even when only some fields may change. A method cannot transfer dependencies between its implicit receiver and explicit outputs or from its arguments into the receiver. The capability signature has no lifetime for the receiver.

The result combines static storage, borrowed storage, carried dependencies and delegations. The clause `views in` permits carried dependencies. A reborrow of an exclusive reference also suspends its parent. At entry, a reference carried inside an input has a distinct root from the input binding. Stores through that reference update a separate holder. The kernel interprets a list of transfers for every result, provider scope and mutable destination against the same incoming flow. An exact delegation requires a covering write. An implicit delegation summarizes possible projections of each write. A summary cannot lift a length restriction. Only selecting a field, tuple component, payload or element can change the resource.

A signature supplies no independent read footprint, mapping from inputs to individual result components, or per-destination dependency relation. The interpreter includes reads of the actuals. Each result component that can carry a mutable borrow receives all eligible sources. The interpreter summarizes the dependencies inside components whose structure the contract leaves open. Restoration is a separate obligation of every mutable input. Joining move states preserves an outstanding move from either predecessor.

Task and argument comparisons expand operations into effects on bindings and their dependencies. Two callback invocations supplied as sibling arguments can run sequentially. Nested invocations and parallel tasks require compatible accesses. A mutable callback parameter carries its own provenance. Opaque environments keep the identity of the parameter for checking returned dependencies. Their accesses may alias and their stores accumulate in one holder. An invocation that can return a loan on its captures reborrows the resources identified by its mutation effects. The projection from effects to loan sources preserves every mutation and admits only those sources. The ordinary liveness analysis releases the loans. An explicit function type `views` clause excludes captures from the result and constrains the lambda body. A local closure retains the identities of its concrete captures. A write captures the binding for modification. Forwarding a callback reads its binding and activates the effects of the callback. Activation checks each captured mutation against the transitive reads of the same environment. Core distinguishes forwarding, declared modification and an actual write. The lifetime of the enclosing frame is a separate dependency. Accesses through a common exclusive delegate compare projections relative to that delegate. A cursor pull borrows the cursor exclusively. Its effects include the resources held by the cursor. Forks compare sibling effects. A parallel loop compares distinct iterations and producer effects. MIR distinguishes iteration elements from indexed accesses. An iteration can visit any element. Its identity partitions distinct iterations of that loop and provides no arithmetic evidence against a sibling access. The builder records the interval of locals allocated for an iteration, including its nested task results. The task checker still compares effects on their referents. A cancellation transfers the returned value and its dependencies to the resumption slot. MIR checks the winner and slot against the numbered exit. The resumed return checks the function contract. Joining the group selects a winner without granting shared write authority to the returned referents.

## Boundary audit

| Input or event | Interpretation |
| --- | --- |
| Literal or constant | Static storage provides shared access. Constant initialization can reuse constant values without consuming runtime storage. |
| Empty value | No carried dependencies. Dereferencing a local view or delegate still requires a matching source at the selected projection. A suspension alone is insufficient. |
| Immediate operand | MIR constants have no addressable resource. |
| Imprecise component | Selection retains dependencies on enclosing components. A summary in a source path prevents proving disjointness beyond the summary. |
| Full slice | A zero start and absent stop denote the whole sequence. This projection overlaps every subrange and preserves the length obligation. |
| Missing move path | An attempted move without a tracked move effect fails admission. |
| Missing modification clause | Each mutable argument permits modification of its whole place. A range requires a guarantee of element-only mutation. |
| Missing result clause | All eligible arguments and the environment of an indirect call are possible sources. Static storage is also a possible source of a view. |
| Missing formal type | The corresponding actual can supply dependencies whenever its type can carry them. |
| Indirect call | The function type describes effects. Invocation can access captures. Stored closures retain their capture effects across moves and calls. |
| Missing control-flow predecessor | Only the entry is seeded. Replay checks that every edge from a reached block contributes to its successor. |
| Scope end | A binding can be inactive on some paths. Any outstanding move of a borrowed place on any path remains an obligation. |
| Drop | Drop elaboration runs after ownership. Before elaboration the storage boundary is the MIR death of the local. |

The analysis assumes well-typed MIR, including resolved operand types, complete capture lists, explicit dereferences and correct binding modes. A source language hole is outside this input boundary. Changes to these assumptions require a corresponding change to MIR translation. A proof of local admission does not establish completeness of the translation or of the resource effects supplied for foreign code.

## Evaluation order

An operand loan reserves storage during evaluation of later operands. A match guard preserves an already evaluated scrutinee after pattern bindings have acquired their projections. The guard reservation prevents writes to the scrutinee without reading it again. A loop reservation lasts through the body. The iteration binding alone can derive its projected authority from the reservation. Distinguishing reservation from acquisition avoids taking a second loan of storage already delegated to a binding.

## Semantic boundary

Read this document in full after context compaction. Evaluate known defects only after the complete implementation.

Core preserves place identity through widening and refinement. A change of the static type alone neither consumes the place nor creates storage. A conversion to a view borrows the place. A computation that produces a value requires storage before a borrow. A read context distributes over control flow before joining its results.

A call has one set of result sources. An explicit clause specifies each source projection and whether it selects carried dependencies. Without a clause, a read of caller storage can lend the storage, a value argument can transfer its contents, and an indirect call can transfer its environment. A mutable argument always provides access to caller storage, even for a Plain type. Multiple clauses on the same parameter contribute independently. Temporary lifetime extension and ownership use the same sources.

MIR preserves these sources and resolves operand access. A read of a copyable Plain value and consumption of an owned value can transfer dependencies without borrowing the binding. Mutability of a projected slot describes the access path. The stored value has its own type and dependencies.

The signature bounds possible dependencies. A rigid function type parameter can carry a view. Strat excludes mutable borrows from function type arguments. An exclusive output requires a corresponding delegation through the mutation footprint or a carried exclusive reference. A result restriction does not constrain writes into mutable arguments. Application evaluates all transfers against the incoming flow. Diagnostics consume the admission result.

Check the representation at each boundary. Verify preservation of place identity, coverage of declared sources, retention of dependencies under projection, and agreement between move and access decisions. These properties cover individual translations. They do not establish a full compiler refinement theorem.

## Construction and consumption

Core classifies an operand by the storage supplying its value. Widening, refinement and projections preserve a binding's identity. A projection of a freshly computed record can transfer its field without consuming a binding. An implicit acquisition from a binding requires an implicit copy. Explicit consumption commits the move at evaluation. Source locations carry no move permission.

MIR carries the consumption rule on the use of a place. Move analysis resolves the rule before collecting move paths. Only a move can vacate a path. Failure to copy is a rejection even when the path is untracked. The ability to move the source determines whether the diagnostic suggests writing `own`.

A header view has a value representation. A constructor with no runtime fields can supply that representation directly and carries static shared authority. A pointer view requires addressable storage. A constructor with a runtime payload must account for that payload's storage and dependencies.

A mutable parameter supplies direct access to its slot. If the slot holds a view, replacement checks the lifetime of the incoming value. Dereferencing that view still grants only shared access to its referent.

## Resource semantics

Read this document in full after every context compaction. Keep integration tests sealed until implementation is complete. Deliver the redesign in one PR.

Core distributes the demand of a consumer to every producing branch. A binding that copies a value and a binding that aliases storage must have distinct operations. The backend and the checker must agree on that choice. A projection through a borrow must explicitly enter its referent. An evaluated index denotes the same value until the projection ends.

MIR preserves the identity of the resource behind a binding. Authority, initialization and write footprints must follow that identity through patterns, moves, wrappers and delegation. Projection must preserve variant and tuple components, element restrictions and dynamic uncertainty. An unknown projection cannot prove separation. A write replaces only a unique destination. Every possible target must be safe.

A contract relates formal places, captures and providers to accesses and outputs. A result, a mutable parameter and a modified capture can each receive dependencies. Each transfer identifies the source, destination, kind of dependence and restrictions. Instantiate the relation before ownership dataflow. Unknown effects must be approximated conservatively. An operation through a delegated resource cannot increase its authority.

Proof storage participates in access and restoration checks before runtime erasure. Resolution identifies the loan and the resource to restore at a control-flow point. The prover must apply each write once in execution order. Moving a handle does not create a new resource or restore its owner.

Check local preservation contracts on executable operations. Check packages and the compiler against itself before evaluating active and reserved integration cases. Report any remaining gaps between these invariants and the implementation.

## Implementation boundary

MIR records a binding separately from an assignment of a borrow value. A binding delegates storage immediately. A borrow value delegates storage at dereference. A unique static delegation can name the same move path as its source. Access checks still use the original route. An indexed projection retains its iteration identity. Two effects can use relative disjointness only through the same delegate at the same projection.

A move records whether the resource must be restored. A join retains a restoration obligation from either predecessor. Initialization discharges the obligation on the initialized subtree. A borrow resolution carries the projections that may have moved. The prover can equate current and final values only for the remaining components. A proof binding uses the ordinary MIR binding operation. Evaluation and code generation erase it.

A function can receive dependencies through its parameters and its environment. An indirect call can transfer environment dependencies into a mutable parameter. A callback cannot retain an invocation parameter in a captured slot beyond the invocation. Entry and return use the same decomposition into components. The declared result of a generic function distinguishes a borrow of an abstract element from a borrow of a list. A borrow supplied by the caller can have fixed extent even when its type is abstract.

The verifier relies on the correspondence between MIR program points and Core evaluation order.

## Resource identities and operations

Read this plan in full after context compaction. Keep integration cases sealed until implementation and compiler checks are complete.

The concrete state associates initialized storage with a value. An exclusive delegate designates one resource in that state. Several incoming executions can designate different resources. A retained loan can exclude other accesses without conveying the right to write. An outstanding move belongs to the resource, including a move made through a delegate. Restoration initializes the same resource. A discriminant selects an inhabited payload. Selection cannot turn a retained dependency into a delegate.

A local and its projected handle identify a binding. Record each possible target when the binding acquires a loan. A use queries this relation without allocating. The finite universe of targets consists of the function's roots and bounded paths over its fields, tuple positions, tags and index expressions. Preserve the extent and overlap of every path cut off by a summary. Materialize only reached targets. Intern static storage paths in the move tree. Avoid enumerating the Cartesian product of roots and paths.

A dependency records a component, source and relationship together. Composition collects relationships. Control flow joins possible relationships by union and definite initialization by intersection. Reads must be legal at every alternative. Moving through a delegate requires an initialized handle and a unique move path. A write to several possible resources cannot restore any one of them. A copied or weakly stored exclusive loan retains its exclusion and loses its write authority. Projection and reborrowing cannot reverse this loss. Resolve simultaneous call effects against the same input.

One ownership traversal supplies the storage identities for move analysis, drops, modification checks and prover writes. Keep dynamic regions distinct from exact places. Map a dynamic move relative to its unique handle only when that handle preserves the obligation. Reject a move with no unique identity. Keep the operand and its origin for reporting.

Charge the solver for each newly reachable block and each new bounded relationship. Require linear union in the combined representation size, allocation-free admission and lookup, and projection linear in the affected dependencies and path lengths. A direct read uses a single interval. A delegated read checks the handle and each possible target. A direct replacement consumes its address without allocating a list of destinations. The kernel proves local laws. The correspondence between MIR and the concrete language still requires independent review.

The dependency solver retains a union of targets per binding across definitions. Initialization checks use that union. Authority checks use the flow at the operation. A binding that selects different targets on different paths can force a rejection even when each individual path permits a move. The move analysis and replay still rely on the adapter recording every eligible target. The kernel proves that replacing storage requires a direct address or the sole destination of a delegate. The compiler has no end-to-end proof that every producer of a mutable value supplied a target for every inhabited component.

A contract distinguishes borrowing an abstract element, a possible slice and a whole value. A callee borrowing an abstract element from storage cannot construct a slice of an arbitrary type. An environment can already hold a slice. The transfer applies this restriction separately to each source. An explicit projection of a carried input requires decomposing that input. A shared result without distinct component sources can summarize the common dependencies.

The additional storage is proportional to the recorded binding and target paths. Repeated uses share that storage. A join can retain many targets, and resolving accesses to those targets costs more than following one stable binding. The allocation contract covers lookup. Materializing projections, sets, move intervals and retained dependencies incurs additional work.
