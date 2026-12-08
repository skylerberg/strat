type stage =
  | Parse
  | Declare
  | Synthesize
  | Resolve
  | Resolve_grant
  | Evaluate_constant
  | Elaborate_header
  | Elaborate
  | Compute_type_facts
  | Check_signature
  | Check_contract
  | Check_body
  | Check_imports
  | List_calls
  | Group_recursion
  | Find_aborts
  | Check_ownership
  | Check_impl
  | Check_type
  | Check_instantiation
  | Check_test
  | Check_parameters
  | Check_package_usage
  | Prove
  | Lower
  | Key_tests
  | Evaluate
  | Run_test
  | Render of Profile.t

let stages =
  [
    Parse;
    Declare;
    Synthesize;
    Resolve;
    Resolve_grant;
    Evaluate_constant;
    Elaborate_header;
    Elaborate;
    Compute_type_facts;
    Check_signature;
    Check_contract;
    Check_body;
    Check_imports;
    List_calls;
    Group_recursion;
    Find_aborts;
    Check_ownership;
    Check_impl;
    Check_type;
    Check_instantiation;
    Check_test;
    Check_parameters;
    Check_package_usage;
    Prove;
    Lower;
    Key_tests;
    Evaluate;
    Run_test;
    Render Development;
    Render Release;
  ]

let may_report = function
  | Parse | Declare | Resolve | Check_imports | Elaborate_header | Elaborate | Check_signature
  | Check_contract | Check_body | Check_ownership | Check_impl | Check_type | Check_instantiation
  | Check_test | Check_parameters | Check_package_usage ->
      true
  | Synthesize | Resolve_grant | Evaluate_constant | Compute_type_facts | List_calls
  | Group_recursion | Find_aborts | Prove | Lower | Key_tests | Evaluate | Run_test | Render _ ->
      false

let make_ranker values =
  let ranks = Hashtbl.create 64 in
  List.iteri (fun rank value -> Hashtbl.replace ranks value rank) values;
  fun value ->
    match Hashtbl.find_opt ranks value with
    | Some rank -> rank
    | None ->
        Compiler_bug.raise_bug ~stage:"Database" "a kind is missing from the list of its kinds"

let rank_stage = make_ranker stages

type fact =
  | Resolved of Resolve.section
  | Grant
  | Trait_header
  | Constant_value
  | Header
  | Interface
  | Elaboration
  | Type_facts
  | Signature_check
  | Checked_interface
  | Contract
  | Body_form
  | Ownership_modes
  | Body_graph
  | Body_tree
  | Default_graphs
  | Contract_mir
  | Callees
  | Needs_termination_verdict
  | Recursion_group
  | Proof_group
  | Termination
  | Aborts_outside_group
  | May_abort
  | Ownership
  | Proof
  | Lowered
  | Test_key
  | Evaluation
  | Test_run
  | Unit of Profile.t

let facts =
  [
    Resolved Interface;
    Resolved Contract;
    Resolved Body;
    Grant;
    Trait_header;
    Constant_value;
    Header;
    Interface;
    Elaboration;
    Type_facts;
    Signature_check;
    Checked_interface;
    Contract;
    Body_form;
    Ownership_modes;
    Body_graph;
    Body_tree;
    Default_graphs;
    Contract_mir;
    Callees;
    Needs_termination_verdict;
    Recursion_group;
    Proof_group;
    Termination;
    Aborts_outside_group;
    May_abort;
    Ownership;
    Proof;
    Lowered;
    Test_key;
    Evaluation;
    Test_run;
    Unit Development;
    Unit Release;
  ]

type lookup =
  | Source
  | Packages
  | Files
  | Dependencies
  | Module
  | Entry
  | Imports
  | Declaration
  | Tree
  | Text
  | Place
  | Container
  | Contained
  | Module_declarations
  | File_declarations
  | Module_traits
  | Impls_of_type
  | Impls_of_trait
  | Impls_of_trait_for_type
  | Tests

let lookups =
  [
    Source;
    Packages;
    Files;
    Dependencies;
    Module;
    Entry;
    Imports;
    Declaration;
    Tree;
    Text;
    Place;
    Container;
    Contained;
    Module_declarations;
    File_declarations;
    Module_traits;
    Impls_of_type;
    Impls_of_trait;
    Impls_of_trait_for_type;
    Tests;
  ]

type entity = Definition | Import | Package | Item
type selection = Unresolved | Import_references | Function_values

let entities = [ Definition; Import; Package; Item ]
let selections = [ Unresolved; Import_references; Function_values ]

type target = Fact of fact | Lookup of lookup | Entity of entity | Selection of selection

let rank_fact = make_ranker facts
let rank_lookup = make_ranker lookups
let rank_entity = make_ranker entities
let rank_selection = make_ranker selections

let rank_target = function
  | Fact fact -> 100 + rank_fact fact
  | Lookup lookup -> 1000 + rank_lookup lookup
  | Entity entity -> 2000 + rank_entity entity
  | Selection selection -> 3000 + rank_selection selection

let find_target rank =
  let find_in values first make =
    if rank >= first && rank < first + List.length values then
      Some (make (List.nth values (rank - first)))
    else None
  in
  List.find_map Fun.id
    [
      find_in facts 100 (fun fact -> Fact fact);
      find_in lookups 1000 (fun lookup -> Lookup lookup);
      find_in entities 2000 (fun entity -> Entity entity);
      find_in selections 3000 (fun selection -> Selection selection);
    ]

let show_stage = function
  | Parse -> "parsed file"
  | Declare -> "declarations"
  | Synthesize -> "synthesized methods"
  | Resolve -> "resolved names"
  | Resolve_grant -> "grant"
  | Check_imports -> "import check"
  | Evaluate_constant -> "value"
  | Elaborate_header -> "header"
  | Elaborate -> "interface"
  | Compute_type_facts -> "type facts"
  | Check_signature -> "signature check"
  | Check_contract -> "contract"
  | Check_body -> "checked body"
  | List_calls -> "call and proof graphs"
  | Group_recursion -> "recursion group and termination"
  | Find_aborts -> "abort sites"
  | Check_ownership -> "ownership check"
  | Check_impl -> "impl check"
  | Check_type -> "type recursion check"
  | Check_instantiation -> "instantiation cycle check"
  | Check_test -> "test name check"
  | Check_parameters -> "unused parameter check"
  | Check_package_usage -> "unused definition check"
  | Prove -> "proof"
  | Lower -> "lowered code"
  | Key_tests -> "test key"
  | Evaluate -> "evaluation"
  | Run_test -> "test run"
  | Render Development -> "development unit"
  | Render Release -> "release unit"

let show_activity = function
  | Parse -> "parsing"
  | Declare -> "declaring"
  | Synthesize -> "synthesizing methods"
  | Resolve -> "resolving names"
  | Resolve_grant -> "resolving grants"
  | Check_imports -> "checking imports"
  | Evaluate_constant -> "evaluating constants"
  | Elaborate_header -> "elaborating headers"
  | Elaborate -> "elaborating interfaces"
  | Compute_type_facts -> "computing type facts"
  | Check_signature -> "checking signatures"
  | Check_contract -> "checking contracts and building their MIR"
  | Check_body -> "checking bodies and building their MIR"
  | List_calls -> "building call and proof graphs"
  | Group_recursion -> "grouping recursion and deciding termination"
  | Find_aborts -> "finding functions that may abort"
  | Check_ownership -> "checking ownership"
  | Check_impl -> "checking impls"
  | Check_type -> "checking types for recursion"
  | Check_instantiation -> "checking instantiation cycles"
  | Check_test -> "checking test names"
  | Check_parameters -> "finding unused parameters"
  | Check_package_usage -> "finding unused definitions"
  | Prove -> "generating and solving proof obligations"
  | Lower -> "lowering"
  | Key_tests -> "hashing lowered code"
  | Evaluate -> "running evaluations"
  | Run_test -> "running tests"
  | Render _ -> "rendering C"

let show_fact = function
  | Resolved Interface -> "resolved names of the interface"
  | Resolved Contract -> "resolved names of the contract"
  | Resolved Body -> "resolved names of the body"
  | Grant -> "grant"
  | Trait_header -> "trait header"
  | Constant_value -> "value"
  | Header -> "header"
  | Interface | Elaboration | Checked_interface -> "interface"
  | Type_facts -> "type facts"
  | Signature_check -> "signature check"
  | Contract -> "contract"
  | Body_form | Ownership_modes -> "checked body"
  | Body_graph -> "MIR graph of the body"
  | Body_tree -> "prover tree of the body"
  | Default_graphs -> "MIR graphs of the defaults"
  | Contract_mir -> "prover tree of the contract"
  | Callees -> "call edges"
  | Needs_termination_verdict -> "need for a termination verdict"
  | Recursion_group -> "recursion group"
  | Proof_group -> "proof group"
  | Termination -> "termination of the recursion group"
  | Aborts_outside_group | May_abort -> "abort sites"
  | Ownership -> "ownership check"
  | Proof -> "proof"
  | Lowered -> "lowered code"
  | Test_key -> "test key"
  | Evaluation -> "evaluation"
  | Test_run -> "test run"
  | Unit Development -> "development unit"
  | Unit Release -> "release unit"

let show_lookup = function
  | Source -> "source"
  | Packages -> "packages"
  | Files -> "files"
  | Dependencies -> "dependencies"
  | Module -> "module"
  | Entry -> "namespace entry"
  | Imports -> "imports"
  | Declaration -> "declaration"
  | Tree -> "source tree"
  | Text -> "text"
  | Place -> "place"
  | Container -> "container"
  | Contained -> "members"
  | Module_declarations -> "declarations of a module"
  | File_declarations -> "declarations of a file"
  | Module_traits -> "traits of a module"
  | Impls_of_type | Impls_of_trait | Impls_of_trait_for_type -> "impls"
  | Tests -> "tests of a name"

let is_signature = function
  | Header | Trait_header | Constant_value | Interface | Elaboration | Type_facts | Signature_check
  | Checked_interface | Contract | Default_graphs | Contract_mir ->
      true
  | Resolved _ | Grant | Body_form | Ownership_modes | Body_graph | Body_tree | Callees
  | Needs_termination_verdict | Recursion_group | Proof_group | Termination | Aborts_outside_group
  | May_abort | Ownership | Proof | Lowered | Test_key | Evaluation | Test_run | Unit _ ->
      false

let list_read_targets = function
  | Interface -> [ Interface; Checked_interface ]
  | Signature_check -> [ Checked_interface ]
  | ( Resolved _ | Grant | Trait_header | Constant_value | Header | Elaboration | Type_facts
    | Checked_interface | Contract | Body_form | Ownership_modes | Body_graph | Body_tree
    | Default_graphs | Contract_mir | Callees | Needs_termination_verdict | Recursion_group
    | Proof_group | Termination | Aborts_outside_group | May_abort | Ownership | Proof | Lowered
    | Test_key | Evaluation | Test_run | Unit _ ) as fact ->
      [ fact ]

let lookups_of_definition = [ Imports; Declaration; Tree; Text; Place; Container; Contained ]
let facts_of_definition = facts

type marker =
  | Reads
  | References
  | Calls
  | Assumes
  | Instantiates
  | Grows
  | Roots
  | Asserts
  | Names_as_value

let rank_marker = function
  | Reads -> 1
  | References -> 2
  | Calls -> 4
  | Instantiates -> 8
  | Grows -> 16
  | Roots -> 32
  | Assumes -> 64
  | Asserts -> 128
  | Names_as_value -> 256

let encode_markers markers =
  List.fold_left (fun encoded marker -> encoded lor rank_marker marker) 0 markers

let has_marker encoded marker = encoded land rank_marker marker <> 0
