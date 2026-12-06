type held_views = (Place.root * Actions.view list) list
type state = { views : held_views; loans : (int * Actions.loan list) list }

val resolve : Context.context -> held_views -> Actions.view list -> Actions.view list
val list_aliased_places : Context.context -> held_views -> Place.t -> Place.t list
val forward : Context.context -> Actions.t -> state array array option array
