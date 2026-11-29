type stage =
  | Parse
  | Declare
  | Synthesize
  | Resolve
  | Resolve_grant
  | Check_imports
  | Evaluate_constant
  | Elaborate_header
  | Elaborate
  | Compute_type_facts
  | Check_signature
  | Check_contract
  | Check_body
  | List_calls
  | Group_recursion
  | Find_aborts
  | Check_ownership
  | Check_impl
  | Check_type
  | Check_instantiation
  | Check_test
  | Check_unexported
  | Prove
  | Lower
  | Key_tests
  | Evaluate
  | Run_test
  | Render of Profile.t
  | Decide

val stages : stage list
val rank_stage : stage -> int

module Checker : sig
  type t =
    | Parse
    | Resolve
    | Derive
    | Interface
    | Infer
    | Usage
    | Ownership
    | Package_checks
    | Unexported
end

val find_checker : stage -> Checker.t option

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
  | Body_mir
  | Contract_mir
  | Callees
  | Size_changes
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
  | Members
  | Traits_declaring
  | Impls_of_type
  | Impls_of_trait
  | Law_proofs
  | Tests

type entity = Definition | Import | Package | Item
type selection = Unresolved | Import_references
type target = Fact of fact | Lookup of lookup | Entity of entity | Selection of selection

val rank_target : target -> int
val find_target : int -> target option
val show_stage : stage -> string
val show_fact : fact -> string
val show_lookup : lookup -> string
val is_signature : fact -> bool
val list_read_targets : fact -> fact list
val lookups_of_definition : lookup list
val facts_of_definition : fact list

type marker = Reads | References | Calls | Assumes | Instantiates | Grows | Roots

val encode_markers : marker list -> int
val has_marker : int -> marker -> bool
