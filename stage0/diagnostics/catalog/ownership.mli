type root =
  | Self
  | Named of string
  | Unnamed of Source.origin
  | Temporary
  | Constant of Path.t
  | Environment

type step = Field of string | Indexed
type place = { root : root; steps : step list }
type verb = Be_used | Be_passed_mut | Be_assigned | Be_moved
type lender = Loop | Provide_block | Rest_of_statement | Earlier_operand | Alias of root

type loan = {
  at : Source.origin;
  place : place;
  is_mut : bool;
  lender : lender;
  through : place option;
  verb : verb;
}

type dangling_act = Is | Returns | Stores_in of root | Lends
type dangling_view = Captured_variables | Temporary_view | View_of of root
type scrutinee = { scrutinee : root; is_part : bool }
type argument_access = Passed of Language.Mode.t | Listed_by_lambda | Modifying_function

type t =
  | Conflicting_loan of loan
  | Mutated_while_lent of loan
  | Mutated_while_viewed of { at : Source.origin; place : place; verb : verb; holder : root }
  | Moved_out_of_lent of { at : Source.origin }
  | Arguments_overlap of {
      at : Source.origin Description.range;
      exclusive : place;
      access : argument_access;
      also : place;
      call : Source.origin;
      is_yielded : bool;
    }
  | View_argument_overlap of {
      at : Source.origin Description.range;
      passed : place;
      access : argument_access;
      call : Source.origin;
    }
  | Temporary_dropped_while_viewed of { at : Source.origin; holder : string option }
  | Dropped_while_viewed of { at : Source.origin; owner : root; holder : string option }
  | Captured_view_out_of_scope of { at : Source.origin; variable : root; holder : string option }
  | Lent_part_bound of { at : Source.origin }
  | Capturing_lambda_stored of { at : Source.origin }
  | Unowned_function_stored of { at : Source.origin; viewed : place }
  | Dangling_view of {
      at : Source.origin;
      act : dangling_act;
      viewed : dangling_view;
      is_constant : bool;
    }
  | Returned_view_of_implementation of { at : Source.origin }
  | Stored_view_in_implementation of { at : Source.origin; viewed : root }
  | Self_referential_store of { at : Source.origin; root : root }
  | Stored_view_of_borrowed of {
      at : Source.origin;
      parameter : root;
      holder : root;
      view_type : Types.ty option;
    }
  | Lent_owned_part of { at : Source.origin; part : root }
  | Lent_other_parameter of { at : Source.origin; root : root }
  | Branch_data_race of { at : Source.origin; schedule : Language.Loop_mode.t; place : place }
  | Branch_call_race of { at : Source.origin; schedule : Language.Loop_mode.t; function_ : place }
  | Concurrent_modifying_calls of {
      at : Source.origin;
      schedule : Language.Loop_mode.t;
      function_ : place;
      other : place;
    }
  | Iteration_data_race of { at : Source.origin; schedule : Language.Loop_mode.t }
  | Iteration_call_race of {
      at : Source.origin;
      schedule : Language.Loop_mode.t;
      function_ : place;
    }
  | Lent_element_race of {
      at : Source.origin;
      schedule : Language.Loop_mode.t;
      collection : Types.ty option;
    }
  | Pulled_view of { at : Source.origin; element : Types.ty }
  | Lent_mut_in_variant of { at : Source.origin Description.range; variant : string }
  | Needs_lent_mut of { at : Source.origin; place : place }
  | Returned_view_of_scrutinee of { at : Source.origin; place : place; scrutinee : scrutinee }
  | Returned_unowned of { at : Source.origin; place : place; views_literal : bool }
  | Moved_element of { at : Source.origin; place : place }
  | Moved_range of { at : Source.origin; place : place; view_type : Types.ty }
  | Moved_constant of { at : Source.origin; place : place }
  | Moved_literal_view of { at : Source.origin; place : place }
  | Moved_view_of_scrutinee of { at : Source.origin; place : place; scrutinee : scrutinee }
  | Moved_view of { at : Source.origin; place : place }
  | Needs_own_keyword of { at : Source.origin; place : place }
  | Use_after_move of { at : Source.origin; place : place; moved : Source.origin }
  | Not_reinitialized_at_return of { at : Source.origin; moved : Source.origin; place : place }
  | Not_reinitialized_at_scope_end of { moved : Source.origin; place : place }
  | Not_reinitialized_in_branch of { moved : Source.origin; place : place }
  | Resized_range of { at : Source.origin; call : Source.origin }
  | Undeclared_change of {
      at : Source.origin;
      function_ : Path.t option;
      parameter : string;
      part : Types.modified;
    }
  | Unmodified_part of {
      entry : Source.origin;
      function_ : Path.t;
      parameter : string;
      part : Types.modified;
      is_parameter_changed : bool;
    }
  | Interface of Interface.t
