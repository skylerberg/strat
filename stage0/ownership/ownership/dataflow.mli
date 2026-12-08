type held_views = (Place.root * Actions.view list) list
type held_mut_borrows = (Place.root * Actions.mut_borrow list) list

type state = {
  views : held_views;
  mut_borrows : held_mut_borrows;
  loans : (int * Actions.loan list) list;
}

val resolve :
  Context.context -> held_views -> held_mut_borrows -> Actions.view list -> Actions.view list

val resolve_mut_borrows : held_mut_borrows -> Actions.mut_source list -> Actions.mut_borrow list
val list_ultimate_mut_roots : held_mut_borrows -> Actions.mut_source list -> Place.root list
val list_aliased_places : Context.context -> held_views -> Place.t -> Place.t list
val forward : Context.context -> Actions.t -> state array array option array
