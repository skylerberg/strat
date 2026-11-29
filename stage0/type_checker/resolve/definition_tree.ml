type method_definition = { signature : Syntax.name Syntax.signature; body : Syntax.block option }

type kind =
  | Function of Syntax.function_definition
  | Method of method_definition
  | Method_error of { name : Syntax.name option }
  | Type_definition of Syntax.type_definition
  | Trait of Syntax.trait_header
  | Impl of Syntax.impl_header
  | Capability of Syntax.capability_header
  | Constant of Syntax.constant_definition
  | Test of Syntax.test_definition
  | Theorem of Syntax.theorem_definition
  | Law_proof of Syntax.law_proof_definition
  | Definition_error of {
      intended : Syntax.intended_kind option;
      name : Syntax.definition_name option;
    }

type t = { kind : kind; id : Syntax.id }

let walk_children (visit : Syntax_walk.visit) (definition : t) =
  match definition.kind with
  | Function { signature; body } ->
      Syntax_walk.walk_function_signature visit signature;
      Syntax_walk.walk_block visit body
  | Method { signature; body } ->
      Syntax_walk.walk_method_signature visit signature;
      Option.iter (Syntax_walk.walk_block visit) body
  | Method_error { name } -> Option.iter visit.name name
  | Type_definition type_definition -> Syntax_walk.walk_type_definition visit type_definition
  | Trait header -> Syntax_walk.walk_trait_header visit header
  | Impl header -> Syntax_walk.walk_impl_header visit header
  | Capability { name; _ } -> visit.name name
  | Constant constant -> Syntax_walk.walk_constant_definition visit constant
  | Test test -> Syntax_walk.walk_test_definition visit test
  | Theorem theorem -> Syntax_walk.walk_theorem_definition visit theorem
  | Law_proof proof -> Syntax_walk.walk_law_proof_definition visit proof
  | Definition_error { name; _ } -> Option.iter (Syntax_walk.walk_definition_name visit) name

let walk visit definition = walk_children (Syntax_walk.make_deep_visitor visit) definition

let collect_names spans definition =
  let names = ref [] in
  walk { Syntax_walk.ignore_all with name = (fun name -> names := name :: !names) } definition;
  Syntax_walk.sort_names spans !names
