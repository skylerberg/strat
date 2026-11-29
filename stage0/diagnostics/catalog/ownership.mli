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

type copy = { moved : Source.origin; own_keyword : (Source.origin * Source.origin) option }
type view_declaration = { type_node : Source.origin; view_type : Types.ty }
type dangling_act = Is | Returns | Stores_in of root | Lends
type dangling_view = Captured_variables | Temporary_view | View_of of root
type scrutinee = { scrutinee : root; written : Source.origin; is_part : bool }

type t =
  | Conflicting_loan of loan
  | Mutated_while_lent of loan
  | Mutated_while_viewed of { at : Source.origin; place : place; verb : verb; holder : root }
  | Moved_out_of_lent of { at : Source.origin; copy : copy option }
  | Arguments_overlap of {
      at : Source.origin Description.range;
      exclusive : place;
      also : place;
      call : Source.origin;
      is_yielded : bool;
    }
  | View_argument_overlap of {
      at : Source.origin Description.range;
      passed : place;
      call : Source.origin;
    }
  | Temporary_dropped_while_viewed of { at : Source.origin; holder : string option }
  | Dropped_while_viewed of { at : Source.origin; owner : root; holder : string option }
  | Lent_part_bound of { at : Source.origin; copy : copy option }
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
      declaration : view_declaration option;
    }
  | Lent_owned_part of { at : Source.origin; part : root }
  | Lent_other_parameter of { at : Source.origin; root : root }
  | Branch_data_race of { at : Source.origin; schedule : Language.Loop_mode.t; place : place }
  | Iteration_data_race of { at : Source.origin; schedule : Language.Loop_mode.t }
  | Lent_element_race of {
      at : Source.origin;
      schedule : Language.Loop_mode.t;
      collection : Types.ty option;
    }
  | Pulled_view of { at : Source.origin; element : Types.ty }
  | Lent_mut_in_variant of { at : Source.origin Description.range; variant : string }
  | Needs_lent_mut of { at : Source.origin; place : place; copy : copy option }
  | Returned_view_of_scrutinee of {
      at : Source.origin;
      place : place;
      scrutinee : scrutinee;
      copy : copy option;
    }
  | Returned_unowned of {
      at : Source.origin;
      place : place;
      views_literal : bool;
      copy : copy option;
    }
  | Moved_element of { at : Source.origin; place : place; copy : copy option }
  | Moved_range of { at : Source.origin; place : place; copy : copy option; view_type : Types.ty }
  | Moved_constant of { at : Source.origin; place : place; copy : copy option }
  | Moved_literal_view of { at : Source.origin; place : place; copy : copy option }
  | Moved_view_of_scrutinee of {
      at : Source.origin;
      place : place;
      scrutinee : scrutinee;
      copy : copy option;
    }
  | Moved_view of { at : Source.origin; place : place; copy : copy option }
  | Needs_own_keyword of { at : Source.origin; place : place; copy : copy option }
  | Use_after_move of {
      at : Source.origin;
      place : place;
      moved : Source.origin;
      copy : copy option;
    }
  | Not_reinitialized_at_return of { at : Source.origin; moved : Source.origin; place : place }
  | Not_reinitialized_at_scope_end of { moved : Source.origin; place : place }
  | Not_reinitialized_in_branch of { moved : Source.origin; place : place }
  | Resized_range of { at : Source.origin; call : Source.origin }
  | Undeclared_change of {
      at : Source.origin;
      function_ : Path.t option;
      parameter : string;
      part : Types.modified;
      last_entry : Source.origin option;
      replaced_entry : Source.origin option;
      removed_entries : (Source.origin * Source.origin Description.siblings) list;
    }
