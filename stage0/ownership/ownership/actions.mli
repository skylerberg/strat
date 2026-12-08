type view = Borrow_of of Place.t | Copy_of_view_in of Place.t | Capture_of of Mir.source_local

val extract_viewed_place : view -> Place.t

type mut_borrow = { borrowed : Place.t; is_exact : bool }
type mut_source = Reborrow of mut_borrow | Inherit_of of Place.root
type loan = { borrowed : Place.t; mode : Language.Mode.t; duration : Mir.loan_duration }

type borrowed_argument = {
  place : Place.t;
  modified : Place.t list;
  access : Catalog.Ownership.argument_access;
  origin : Source.origin;
  position : int;
}

val modifies_through_captures : borrowed_argument -> bool

type view_argument = { position : int; views : view list; origin : Source.origin }
type scope_end = { root : Place.root; origin : Source.origin }

type action =
  | Read of Place.t
  | Move of {
      place : Place.t;
      type_ : Types.ty;
      is_returned : bool;
      is_captured : bool;
      is_inside_view : bool;
    }
  | Move_out_of_borrow
  | Mutate of { place : Place.t; modified : Place.t list }
  | Call_modifying_function of Place.t
  | Assign of Place.t
  | Bind of Mir.source_local list
  | Bind_views of { locals : Mir.source_local list; views : view list }
  | Bind_mut_borrows of { holder : Place.root; sources : mut_source list }
  | Store of { place : Place.t; views : view list; replaces_root : bool }
  | Return_view of view list
  | Return_mut_borrow of mut_source list
  | End_scopes of scope_end list
  | Pass_owned_function of view list
  | Start_loan of { loan : int; loans : loan list }
  | End_loans of int list
  | Mut_operands of (mut_source list * Source.origin) list
  | Arguments of {
      borrowed_arguments : borrowed_argument list;
      view_arguments : view_argument list;
    }

type position = { block : Mir.Graph.block; index : int }
type step = { action : action; origin : Source.origin }
type fork_join_block = { branches : position list list }

type fork_join_loop = {
  body : position list;
  pattern_locals : Mir.source_local list;
  temporaries : Mir.local list;
}

type t = {
  body : Mir.Graph.body;
  steps : step list array array;
  fork_join_blocks : fork_join_block list;
  fork_join_loops : fork_join_loop list;
}

val of_body :
  Context.context ->
  Moves.t ->
  Mir.Graph.body ->
  returns_to_caller:bool ->
  has_views_clause:bool ->
  t
