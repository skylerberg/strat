# Core syntax

This checkpoint records the design Skyler and Codex developed together.
The [design notes](CORE.md) explain the decisions. A question mark names
a part left open at this checkpoint. The notation describes typed data
and its invariants. It does not prescribe a serialization or memory layout.

A vertical bar separates variants. Brackets denote type application.
`T*` is an ordered list, `T+` a nonempty list and `T?` an optional value.
`X.Y` restricts a sum to one variant. Names in lower case denote fields.
Indices are zero based. Source names, origins, ordered children and
distinct binders matter even when examples omit them.

## Definitions

```text
DefinitionId = K(StableKey) for each variant K of Definition
Program = one Map[DefinitionId.K, Definition.K] for each K
Definition =
  | Type(Header, Generics, Shape, TypeFacts, TypeClauses)
  | Constant(Header, ?constant)
  | Function(Header, FunctionKind, Generics, Parameter*, result: Type,
             Effects, Contract, FunctionBody)
  | Theorem(Header, Generics, Parameter*, Contract, Block)
  | Test(Header, ?test)
  | TestProvider(Header, provided: DefinitionId.Capability+, runner: Parameter,
                 uses: CapabilitySet, body: Block)
  | Capability(Header, systemProvider: SystemProvider?)
  | Operation(Header, owner: DefinitionId.Capability, ?operation)
  | Implementation(Header, capability: DefinitionId.Capability, forType: Type,
                   Generics, ?implementation)
  | ImplementationMethod(Header, owner: DefinitionId.Implementation,
                         operation: DefinitionId.Operation, Substitution, ?method)
  | Helper(Header, owner: DefinitionId.Implementation, ?helper)

Header(id: DefinitionId, origin: Origin, ?metadata)
FunctionKind = Free | Static(DefinitionId.Type) | Method(DefinitionId.Type, Receiver)
Receiver(Binding, mode: Mode, type: Type)
FunctionBody = Written(Block) | Intrinsic(Intrinsic)
Generics = ?bindersAndBounds
Shape = Record(?record) | Sum(?variants) | Refinement(base: Type)
TypeClauses = ?invariantsAndPotential
```

Every header has the ID variant of its definition. The owning map key
equals that ID. Membership is a precondition for each lookup a pass makes.
A method binds only its own parameters and refers to the owner's binders.
An implementation method targets an operation of its implemented capability.

## Types and bindings

```text
Type =
  | Primitive(PrimitiveKind) | Integer | Never | Parameter(GenericParameter)
  | Named(AppliedType) | Variants(AppliedType, indices: VariantIndex+)
  | Array(element: Type, length: UInt64) | Storage(Type) | Shared(Type)
  | Tuple(Type*) | View(Type) | Mut(Type) | Function(FunctionType)
AppliedType(definition: DefinitionId.Type, arguments: Type*)
FunctionType(parameters: ParameterType*, result: Type, effects: Effects)
ParameterType(mode: Mode, type: Type, isProof: Bool)
Mode = Read | Own | Mut
Parameter(binding: Binding, type: ParameterType, callback: CallbackContract?)
LambdaParameter(pattern: Pattern, type: ParameterType)
GenericParameter(owner: DefinitionId, slot: TypeSlot | CapabilitySlot | ReflectionSlot)
Substitution = ?typedArguments
Effects = ?effectClauses
Contract = ?contractClauses
CallbackContract = ?callbackClauses

Origin = Written(NodeId) | Desugared(construct: NodeId, reason: Desugaring)
LocalId(index: UInt64)
Binding(id: LocalId, name: String?, origin: Origin)
Capture(local: LocalId, type: Type, access: CaptureAccess, isProof: Bool)
CaptureAccess = Read | Modifies | Forward | Written
MemberId = Field(index: UInt64) | Variant(index: UInt64)
```

Keep local IDs unique within the definition. A captured binding retains its
ID. Keep bindings at declarations. Give receivers ordinary IDs and generated
bindings no name. Preserve the generic body's capture decisions. Keep a
written variant restriction even when it covers the whole sum.

## Expressions and places

```text
Expression(origin: Origin, type: Type, kind: ExpressionKind, ?identity)
ExpressionKind =
  | Read(Place) | Move(Place) | BorrowMut(Place) | Copy(Expression)
  | Call(Call) | Lambda(LambdaParameter*, Capture*, Block)
  | CheckedConstruct(target: Type, initializer: Initializer)
  | SequenceLiteral(elements: Expression*)
  | Compare(operator: Comparison, subject: Type, left: Expression, right: Expression)
  | ThreeWayCompare(subject: Type, left: Expression, right: Expression)
  | Hash(subject: Type, value: Expression, hasher: Expression)
  | Encode(subject: Type, value: Expression)
  | Todo
  | ?valuesAndConversions | ?operators | ?controlFlow | ?reflection | ?specifications

Call(callee: Callee, arguments: Expression*, uses: CapabilitySet)
Callee = Direct(target: CallableId, Substitution)
       | Capability(operation: DefinitionId.Operation, Substitution)
       | Indirect(Expression)
CallableId = ?callableDefinitions
Place(root: Root, projections: Projection*)
Root = Local(LocalId, Type) | Static(?constantOrLiteral, Type) | Temporary(Expression)
Projection(origin: Origin, result: Type, kind: ProjectionKind)
ProjectionKind =
  | Field(variant: VariantIndex?, index: FieldIndex)
  | Index(index: Expression, access: IndexAccess)
  | Reflected(MemberId.Field) | Deref | ?slice
IndexAccess = Builtin | ?selectedMethods
Initializer = Fields(variant: VariantIndex?, fields: FieldValue*)
            | ForFields(FieldIteration, value: Expression) | Base(Expression)
FieldValue(index: FieldIndex, value: Expression, isProof: Bool)
```

Store the solved substitution once. Preserve argument and field evaluation
order. Compute result sources in MIR. A checked construction returns
`Option[target]`. Specialization expands field initializers and derives
the runtime check from the target declaration.

## Blocks and iteration

```text
Block(statements: Statement*, value: Expression?)
Statement(origin: Origin, kind: StatementKind, ?identity)
StatementKind =
  | Assign(target: Target, value: Expression)
  | CompoundAssign(target: Target, operator: ScalarOperator, value: Expression)
  | IndexAssign(receiver: Expression, index: Expression, value: Expression,
                setter: SelectedMethod, targetOrigin: Origin)
  | While(condition: Expression, clauses: LoopClause*, body: Block)
  | For(pattern: Pattern, iteration: Iteration, clauses: LoopClause*, body: Block,
        mode: Sequential | Concurrent)
  | ForVariants(subject: Type, binding: MemberId.Variant, clauses: LoopClause*, body: Block)
  | ForFields(subject: Type, iteration: FieldIteration, body: Block)
  | ?bindingsAndStatements
Target(place: Place, origin: Origin)
SelectedMethod = ?resolvedMethod
Iteration =
  | Range(start: Expression, stop: Expression, inclusive: Bool)
  | Elements(collection: Place, mode: Read | Mut, count: Expression,
             position: Binding, element: Place)
  | Cursor(next: Call)
LoopClause = Invariant(Expression) | Decreases(Origin, Expression+) | Cost(Cost)
FieldIteration(variant: MemberId.Variant?, binding: MemberId.Field,
               parameter: GenericParameter, clauses: LoopClause*)
Pattern(origin: Origin, type: Type, annotation: TypeAnnotation, kind: PatternKind)
TypeAnnotation = Inferred | Explicit(Origin) | Adjusted(Origin, declared: Type)
PatternKind = ?patterns
Cost = ?costClauses
```

A cursor advance is direct with one `BorrowMut` receiver. Evaluate an
iterable and its count once. Preserve the distinction between written
and default measures through clause origins. The prover decides when
termination is required. A field iteration takes its subject from the
enclosing loop or checked construction. Only the loop executes a block.
