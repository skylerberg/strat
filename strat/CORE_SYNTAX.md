# Core syntax

The [joint checkpoint](https://github.com/skylerberg/strat/blob/a70cbb90ce4bbcd43e982f92579bae19aafae890/strat/CORE_SYNTAX.md)
records Skyler and Codex's decisions with placeholders for the open parts.
Codex completed this proposal after that checkpoint. The [design notes](CORE.md)
give the rationale. The [completion notes](CORE_DECISIONS.md) explain the
additional choices, their consequences for consumers and how to test them.

This is the abstract syntax of successful, typed Core. A vertical bar
separates variants. Brackets denote type application. `T*` is an ordered
list, `T+` a nonempty list and `T?` an optional value. `X.Y` restricts a sum
to one variant. Indices are zero based. The notation leaves boxing,
concrete collection types and binary layout to the implementation.

Reuse the [language](support/language.strat) vocabulary for primitive
types, invocation mode, visibility, literals, bounds, metrics, comparisons, connectives
and quantifiers. Keep the existing [stable keys](core/identity.strat),
paths, files, syntax node IDs, field and variant indices, mathematical
integers, [type facts and reflection shapes](core/types.strat), and
[default providers](standard_library/well_known.strat). The concrete
intrinsic catalog and mathematical collections have separate migrations.

## Definitions

```text
DefinitionId = K(StableKey) for each variant K of Definition
Program = one Map[DefinitionId.K, Definition.K] for each K
Definition =
  | Type(Header, Generics, Shape, TypeFacts, TypeClauses)
  | Constant(Header, owner: DefinitionId.Type?, phase: Phase, type: Type,
             value: Expression, integer: ConstantOutcome)
  | Function(Header, FunctionKind, Generics, Parameter*, result: Type,
             Effects, Contract, FunctionBody)
  | Theorem(Header, Generics, Parameter*, Contract, Block)
  | Test(Header, TestMembership, capabilities: CapabilitySet, Block)
  | TestGroup(Header, capabilities: CapabilitySet, Block)
  | Capability(Header, CapabilityBody)
  | CapabilitySet(Header, kind: CapabilitySetKind, members: DefinitionId.Capability+)

Header(id: DefinitionId, path: ItemPath, module: ModulePath, file: FileId,
       origin: Origin, visibility: Visibility, testOnly: Bool)
FunctionKind = Free | Static(DefinitionId.Type) | Method(DefinitionId.Type, Receiver)
             | CapabilityMethod(owner: DefinitionId.Type, Receiver,
                                implemented: DefinitionId.Capability)
             | Foreign(ForeignBinding)
CapabilityBody = Marker
               | Callable(Generics, Parameter*, result: Type, Effects, Contract,
                          phase: Phase, DefaultProvider)
               | Sink(Generics, Parameter*, preconditions: Expression*, DefaultSinkProvider)
CapabilitySetKind = Explicit | Sink
DefaultSinkProvider = Discard | Builtin(method: DefinitionId.Function)
DefaultProvider = ExplicitOnly | Stateless(method: DefinitionId.Function)
                | Constructed(method: DefinitionId.Function,
                              constructor: DefinitionId.Function)
TestMembership = Standalone | Grouped(DefinitionId.TestGroup)
Receiver(Binding, mode: Mode, type: Type)
ReceiverAccess = Shared | Mutable(Modified*)
Phase = Runtime | Proof
Intrinsic = Buffer | Model | RuntimeService | IntegerProperty
FunctionBody = Written(phase: Phase, Block) | TransparentProof(Block)
             | Intrinsic(Intrinsic)
ConstantOutcome = Known(BigInteger) | InvalidCount(CountError) | Unevaluated

Shape = Record(fields: Field*) | Sum(Variant+)
      | Refinement(base: Type)
Field(name: String, origin: Origin, type: Type, isProof: Bool)
Variant(name: String, origin: Origin, fields: Field*, indirect: Bool)
TypeClauses = Empty | Potential(self: Binding, value: Expression)
            | Checked(self: Binding, invariants: Invariants, potential: Expression?)
Invariants = Specification(Expression+) | Runtime(Expression+, capabilities: CapabilitySet)
```

Every header has the ID variant of its definition. The owning map key
equals that ID. Membership is a precondition for each lookup a pass makes.
A method binds only its own parameters and refers to the owner's binders.
A capability is atomic. It is a marker without an operation or a callable
with one signature and contract. A capability method implements exactly one
capability and reads or mutates its receiver. A sink is a callable that
returns `Unit`, has no effects and takes no `mut` parameter, so its body
stores only its generics, parameters and preconditions. A set of kind `Sink`
lists only sinks, and a set of kind `Explicit` lists none. A capability set lists the
atomic capabilities that it expands to. It occurs only as a declaration.
No other part of Core refers to a set.

The header path supplies the declared name, including a test's name.
For an associated constant or function, the owner identifies the type
parameters in scope. Only the two method cases bind a receiver. Reject two
methods of one type that implement the same capability. Reject multiple
bindings of the same capability in a single provider scope.

The intrinsic cases carry the corresponding implementation from the
[intrinsic catalog](standard_library/intrinsic.strat). Keep the existing
intrinsic representation until the separate migration described in
[Intrinsics](CORE.md#intrinsics). A test group owns the block that runs its
member tests. A member test names its group and captures no local of it.

Keep an absent variant payload distinct from a present empty payload.
Use `Empty` exactly when both invariants and potential are absent. The
type declaration owns the only invariant expressions. A runtime check
borrows the candidate and returns a Boolean. Its declaration supplies
the type arguments, receiver and effects. A transparent proof's checked
block also supplies its defining equation.

## Types and bindings

```text
Type =
  | Primitive(PrimitiveKind) | Integer | Never | Parameter(TypeVariable)
  | Named(AppliedType) | Variants(AppliedType, indices: VariantIndex+)
  | Array(element: Type, length: UInt64) | Storage(Type) | Shared(Type)
  | Vector(form: Vector128 | Mask128, lane: Type)
  | Tuple(Type*) | View(Type) | Mut(Type) | Function(FunctionType)
AppliedType(definition: DefinitionId.Type, arguments: Type*)
FunctionType(invocation: Mode, isStorable: Bool, parameters: ParameterType*, result: Type, effects: Effects, costs: CostSummary*)
ParameterType(mode: Mode, type: Type, isProof: Bool)
Mode = Read | Own | Mut
Parameter(binding: Binding, type: ParameterType, callback: CallbackContract?)
LambdaParameter(pattern: Pattern, type: ParameterType)
GenericParameter = TypeSlot(DefinitionId, index: UInt64)
                 | CapabilitySlot(DefinitionId, index: UInt64)
                 | ReflectionSlot(DefinitionId, index: UInt64)
TypeVariable = GenericParameter.TypeSlot | GenericParameter.ReflectionSlot
Generics(parameters: GenericBinder*, bounds: Constraint*)
GenericBinder(id: GenericParameter.TypeSlot | GenericParameter.CapabilitySlot,
              name: String, origin: Origin)
Constraint(parameter: TypeVariable, bound: Bound)
Substitution = Argument*
Argument = Type(parameter: TypeVariable, value: Type)
         | Capabilities(parameter: GenericParameter.CapabilitySlot, value: CapabilitySet)

Origin = Written(NodeId) | Desugared(construct: NodeId, reason: Desugaring)
Desugaring = Rewrite | MutableIndex | ForLoop | Quantifier | Try | DefaultMeasure
LocalId(index: UInt64)
Binding(id: LocalId, name: String?, origin: Origin)
Capture(local: LocalId, type: Type, access: CaptureAccess, isProof: Bool)
CaptureAccess = Read | Modifies | Forward | Written | Owned
MemberId = Field(index: UInt64) | Variant(index: UInt64)
MemberBinding[K](id: K, origin: Origin)
Node(index: UInt64)
```

Invocation mode determines the access to an indirect callee. Read
borrows the callable, Mut requires a writable place represented by
`BorrowMut`, and Own consumes the owner. Mut permits private writes
and excludes `modifiesCaptures`. The callee is separate from the
explicit argument list.

A storable function owns every runtime capture. Each captured type
satisfies `Storable`. The function cannot have `modifiesCaptures`.
Preserve `isStorable` on each derived `Carrier.Function` so aggregate
storage and invocation analysis can distinguish loans from calls.
An ordinary function type makes no storage guarantee. A borrowed
`ToOnce` conversion cannot supply the guarantee.

A function type can list `Callable` once in its explicit result sources.
It permits shared loans of persistent storage and carried loans.
Only Mut invocation may delegate exclusive access to private storage.
The function must be repeatable and cannot declare `modifiesCaptures`.
Omission permits carried loans and excludes private storage. Only
`InputPath` names an argument. A method receiver still becomes argument
zero when the method is used as a function value.

Sort variant restrictions by declaration index and remove duplicates.
An explicit full set remains a restriction. A substitution binds each
required parameter once in binder order, outermost owner first. Bounds
on a method may constrain an owner's parameter. Preserve aliases for
source diagnostics during resolution.

Require the number and kinds of arguments to match their binders.
Only a type slot can occur as an ordinary type parameter. A reflection
slot is in scope inside its arm or field iteration. Validate variant
indices against the instantiated sum before narrowing. An unsolved
inference variable has no encoding in this grammar.

Keep local IDs unique within the definition. A captured binding retains its
ID. Keep bindings at declarations. Give receivers ordinary IDs and generated
bindings no name. Preserve the generic body's capture decisions. A node
identifies a program point in one body. Origins can repeat.

## Contracts and effects

```text
Capability = Builtin(BuiltinCapability) | Named(DefinitionId.Capability)
           | Parameter(GenericParameter.CapabilitySlot)
CapabilitySet(members: Requirement*)
Requirement(capability: Capability, condition: Always | UnlessValues)
Effects(capabilities: CapabilitySet, modifies: Modified*, views: Viewed*?,
        modifiesCaptures: Bool)
Input = Receiver | Parameter(position: UInt64)
Modified(input: Input, path: FieldIndex*, elements: Bool)
Viewed = InputPath(input: Input, path: FieldIndex*, carriedOnly: Bool) | Callable
Contract(conditions: Condition*, requires: Expression*, ensures: Expression*,
         decreases: Expression*, costs: Cost*, returned_callback: CallbackContract?, narrowings: Narrowing*)
Narrowing(input: Input, matched: VariantIndex*, excluded: VariantIndex*)
Condition(capability: Capability, unless: Expression)
CallbackContract(parameters: Binding*, conditions: Condition*, requires: Expression*,
                 ensures: Expression*, costs: Cost*)
Cost(origin: Origin, amortized: Bool, expected: Bool, resource: Resource, bound: CostBound)
Resource = Metric(Metric) | Calls(CallsTarget) | LocalTime(delegates: LocalId*)
CallsTarget = Parameter(LocalId, weight: Expression?) | Capability(DefinitionId.Capability)
CostBound = OrderOf(Expression) | AtMost(Expression) | Exactly(Expression)
CostSummary(resource: Metric | DefinitionId.Capability,
            bound: OrderOf | AtMost(BigInteger) | Exactly(BigInteger), amortized: Bool)
```

Parameter positions exclude the receiver in declarations. Translate the
receiver to input zero and shift the remaining positions when producing
an unbound method value. A function type uses positional inputs only.
A modified or viewed path starts at a declared input. Check every field
against the previous type and restrict the final projection to the
declared kind of access. Use canonical paths for effects. Absent views and explicit empty views
differ. A callback contract binds one local per input, including anonymous
inputs. It requires a callable parameter. Summaries are the projection of
costs visible in a function type. Derive them from the full clauses when
forming a value. A declaration stores the clauses only.

A set of requirements orders its members strictly by capability. A callback
weight belongs to its calls target. Local time names the delegated inputs.

A conditional requirement on a declaration identifies its condition by
capability. A direct call applies its substitution and binds the actual
arguments. The prover discharges the condition. Inferred aliases preserve
conditions as described in [Functions](CORE.md#functions).

## Expressions and places

```text
Expression(node: Node, origin: Origin, type: Type, kind: ExpressionKind)
ExpressionKind =
  | Integer(BigInteger) | Float(Float64) | Boolean(Bool) | Literal(Literal)
  | Read(Place) | Move(Place) | BorrowMut(Place) | Copy(Expression)
  | Convert(Conversion, Expression)
  | FunctionValue(DefinitionId.Function, Substitution)
  | Call(Call) | Lambda(LambdaParameter*, Capture*, Block)
  | Construct(variant: VariantIndex?, fields: FieldValue*)
  | CheckedConstruct(target: Type, initializer: Initializer)
  | Tuple(Expression*) | SequenceLiteral(elements: Expression*)
  | RecordUpdate(base: Expression, updates: FieldUpdate+)
  | Scalar(ScalarExpression[Expression, Type])
  | Compare(operator: Comparison, subject: Type, left: Expression, right: Expression)
  | ThreeWayCompare(subject: Type, left: Expression, right: Expression)
  | Hash(subject: Type, value: Expression, hasher: Expression)
  | Encode(subject: Type, value: Expression)
  | Not(Expression) | Connective(Connective, left: Expression, right: Expression)
  | Matches(value: Expression, Pattern)
  | If(condition: Expression, then: Block, otherwise: Block?)
  | Match(scrutinees: Expression+, arms: Arm*) | Block(Block)
  | Provide(Provider+, body: Block)
  | Return(Expression?) | Break | Continue | Unreachable | Todo
  | Reflect(subject: Type, ReflectionArm*) | TypeName(Type)
  | MemberCount(Type) | Member(MemberId, property: Name | Index)
  | FieldCount(MemberId.Variant) | VariantMatches(MemberId.Variant, Expression)
  | Specification(Term)

Conversion = ToOnce | Widen | Refine | ToView | ToOwned | RequireCopy
CallableId = DefinitionId.Function | DefinitionId.Theorem
Call(callee: Callee, arguments: Expression*, capabilities: CapabilitySet,
     proofArguments: Set[UInt64])
Callee = Direct(target: CallableId, Substitution)
       | Capability(DefinitionId.Capability, Substitution)
       | Indirect(Expression)
SelectedMethod(target: DefinitionId.Function, Substitution, capabilities: CapabilitySet)
Provider(origin: Origin, mode: Mode, value: Expression, receiver: ReceiverAccess, provides: CapabilityBinding+)
CapabilityBinding(method: DefinitionId.Function, Substitution)

Place(root: Root, projections: Projection*)
Root = Local(LocalId, Type, Origin) | Static(StaticValue, Type, Origin)
     | Temporary(Expression)
StaticValue = Constant(DefinitionId.Constant) | Literal(Literal)
Projection(origin: Origin, result: Type, kind: ProjectionKind)
ProjectionKind =
  | Field(variant: VariantIndex?, index: FieldIndex)
  | Index(node: Node, index: Expression, access: IndexAccess)
  | Range(node: Node, start: Expression, stop: Expression?)
  | Reflected(MemberId.Field) | ArrayElements | Deref
IndexAccess = Builtin | Read(SelectedMethod) | Mut(SelectedMethod)
            | Update(read: SelectedMethod, write: SelectedMethod)
Initializer = Fields(variant: VariantIndex?, fields: FieldValue*)
            | ForFields(FieldIteration, value: Expression) | Base(Expression)
FieldValue(index: FieldIndex, value: Expression, isProof: Bool)
FieldUpdate(path: Selector+, value: Expression, isProof: Bool)
Selector(origin: Origin, variant: VariantIndex?, field: FieldIndex)
```

Use the arity-specific [scalar forms](standard_library/intrinsic.strat)
for built-in scalar operations. A comparison written in the program uses
`Compare`. Each conversion takes its source type from its child and its
destination from the enclosing expression.

Store the solved substitution once. Evaluate an indirect callee before its
arguments. A receiver occupies the first argument when present. Proof
positions equal the erased parameter positions of the instantiated target.
Dispatch determines whether the target is a function, a capability or a
value. A provider supplies one evaluated value for its selected methods.
Derive the capability from each method's kind. Compute result sources in MIR.

Keep a provider's passing mode for the lifetime of an owned temporary.

The field or variant index is relative to the applied type. Evaluate
fields and updates in written order. A checked construction returns
`Option[target]`. The elements of a tuple or an array are its fields, numbered
by position, in both `Fields` and `ForFields`. Specialization expands field
initializers and derives the runtime check from the target declaration. It
initializes a long array in a loop, as the `Base` of the construction. A field initializer cannot
supply a proof field at runtime. Index access `Update` contains both
selected methods. Ordinary reads and mutable accesses select just the
method they use. `IndexAssign` identifies the setter separately.

## Blocks, patterns and iteration

```text
Block(statements: Statement*, value: Expression?)
Statement(node: Node, origin: Origin, kind: StatementKind)
StatementKind =
  | Let(pattern: Pattern, value: Expression, otherwise: Block?, isProof: Bool)
  | Evaluate(Expression)
  | Assign(target: Target, value: Expression)
  | CompoundAssign(target: Target, operator: ScalarOperator, value: Expression)
  | IndexAssign(receiver: Expression, index: Expression, value: Expression,
                setter: SelectedMethod, targetOrigin: Origin)
  | While(condition: Expression, clauses: LoopClause*, body: Block)
  | For(pattern: Pattern, iteration: Iteration, clauses: LoopClause*, body: Block,
        mode: Sequential | Concurrent)
  | ForVariants(subject: Type, binding: MemberBinding[MemberId.Variant],
                clauses: LoopClause*, body: Block)
  | ForFields(subject: Type, iteration: FieldIteration, body: Block)
  | Concurrent(branches: Statement*) | Proof(Block)
  | Choose(Binder, condition: Expression) | Assert(Assertion)
  | RunTest(DefinitionId.Test)
Target(place: Place, origin: Origin)
Assertion = Compiled(Expression, bitVector: Bool, message: String)
          | Proof(Expression, bitVector: Bool) | Evaluated(Expression)
Iteration =
  | Range(start: Expression, stop: Expression, inclusive: Bool)
  | Elements(collection: Place, mode: Read | Mut, count: Expression,
             position: Binding, enumerated: Bool, element: Place)
  | Cursor(next: Expression)
LoopClause = Invariant(Expression) | Decreases(Origin, Expression+) | Cost(Cost)
FieldIteration(variant: MemberId.Variant?, binding: MemberBinding[MemberId.Field],
               parameter: GenericParameter.ReflectionSlot, clauses: LoopClause*)
ReflectionArm(origin: Origin, shape: ReflectionShape?,
              parameters: GenericParameter.ReflectionSlot*, body: Block)
Arm(origin: Origin, patterns: Pattern+, guard: Expression?, body: Block)

Pattern(origin: Origin, type: Type, annotation: TypeAnnotation, kind: PatternKind)
TypeAnnotation = Inferred | Explicit(Origin) | Adjusted(Origin, declared: Type)
PatternKind =
  | Wildcard | Bind(Binding, mode: Mode, mutable: Bool, isProof: Bool)
  | Variant(index: VariantIndex, fields: FieldPattern*, selection: ByType | ByPattern)
  | VariantBinding(index: VariantIndex, Binding, type: Type, mode: Mode, isProof: Bool)
  | Record(FieldPattern*) | Tuple(Pattern*) | Alternatives(Pattern+)
  | Literal(PatternConstant) | EqualTo(PatternConstant)
  | Range(start: Endpoint, stop: Endpoint, inclusive: Bool)
FieldPattern(field: FieldIndex, Pattern, isProof: Bool)
PatternConstant = Boolean(Bool) | Integer(BigInteger) | String(String)
                | Named(DefinitionId.Constant)
Endpoint = Integer(BigInteger) | Named(DefinitionId.Constant)
```

`ScalarOperator` is the subset of binary scalar operations permitted
in compound assignment.
An indexed target retains the selected access for every projection. A
cursor advance is a typed call expression. The invariant on `Iteration`
requires a direct method call with exactly one `BorrowMut` receiver.
Keeping the enclosing expression preserves its node, origin and result type.
Evaluate an iterable and its count once. Bind a fresh `UInt64` position
for each element. A field iteration takes its subject from the enclosing
loop or checked construction. Only the loop executes a block. A loop does not
visit the elements of an array.

A match arm binds one pattern per scrutinee. Alternatives agree on the
bindings visible to the guard and body. A variant selected by type can
expose its payload without a dynamic tag test. A pattern selection uses
the successful test. Retain the binding type after narrowing. A read of a
narrowed place has the narrowed variants as the type of the place.

`Refine` checks the invariants of a named refinement. No conversion restricts
the variants of a sum.

## Specifications

```text
Term =
  | Result | Old(Expression) | Final(Expression) | Visited
  | Identical(left: Expression, right: Expression)
  | Quantified(Quantifier, Binder, body: Expression)
  | FiniteMapLiteral(Entry*) | IntegerConvert(ToInteger | FromInteger, Expression)
  | Apply(SpecificationFunction, arguments: Expression*)
  | BoundCost(metric: Metric, operation: Copy | StructuralOperation, subject: Type)
Entry(key: Expression, value: Expression)
Binder = OverType(Binding, Type)
       | OverSubterms(Binding, Type, container: Expression)
       | OverRange(Pattern, Iteration.Range) | OverElements(Pattern, Iteration.Elements)
SpecificationFunction = Log | Power | CallbackCost(Metric) | CallbackEnsures
                      | Calls | Potential
```

Use the same binder for a quantifier and a choice. Its domain is checked
outside the binding's scope. Its predicate is checked inside. Restrict
collection domains to ranges and elements. `Result` refers to the nearest
applicable contract. `Old`, `Final` and `Visited` retain their lexical
meaning through nesting. Costs, measures, proof blocks and proof arguments
remain visible to verification and dependency traversal.
