module Hash_map = Map.Make (Int)

type held = { condition : Logic.term; conjunct : Logic.term }

type t = {
  newest_first : Logic.term list;
  count : int;
  held : held list Hash_map.t;
  path_parents : (Logic.term * Logic.term) list Hash_map.t;
}

let empty = { newest_first = []; count = 0; held = Hash_map.empty; path_parents = Hash_map.empty }

let add fact facts =
  let condition, stated =
    match fact with
    | Logic.Operation (Implies, [ condition; stated ]) -> (condition, stated)
    | stated -> (Logic.Boolean true, stated)
  in
  {
    facts with
    newest_first = fact :: facts.newest_first;
    count = facts.count + 1;
    held =
      List.fold_left
        (fun held conjunct ->
          Hash_map.update (Logic.hash_term conjunct)
            (fun alike -> Some ({ condition; conjunct } :: Option.value alike ~default:[]))
            held)
        facts.held (Logic.list_conjuncts stated);
  }

let note_path_parent ~child ~parent facts =
  if parent = Logic.Boolean true || parent = child then facts
  else
    {
      facts with
      path_parents =
        Hash_map.update (Logic.hash_term child)
          (fun alike -> Some ((child, parent) :: Option.value alike ~default:[]))
          facts.path_parents;
    }

let count facts = facts.count
let list_oldest_first facts = List.rev facts.newest_first
let list_newest_since facts ~count = List.take (facts.count - count) facts.newest_first

let find_path_parent facts term =
  match Hash_map.find_opt (Logic.hash_term term) facts.path_parents with
  | Some entries -> List.assoc_opt term entries
  | None -> None

let rec encloses facts condition ~inner =
  condition = Logic.Boolean true || condition == inner || condition = inner
  ||
  match inner with
  | Logic.Operation (And, [ left; right ]) ->
      encloses facts condition ~inner:left || encloses facts condition ~inner:right
  | Logic.Operation (Or, parts) ->
      List.for_all (fun part -> encloses facts condition ~inner:part) parts
  | Logic.Symbol _ -> (
      match find_path_parent facts inner with
      | Some parent -> encloses facts condition ~inner:parent
      | None -> false)
  | _ -> false

let rec list_ancestors facts condition =
  condition
  ::
  (match condition with
  | Logic.Operation (And, [ outer; _ ]) -> list_ancestors facts outer
  | Logic.Symbol _ -> (
      match find_path_parent facts condition with
      | Some parent -> list_ancestors facts parent
      | None -> [])
  | _ -> [])

let find_common_parent facts = function
  | [] -> Logic.Boolean true
  | first :: rest -> (
      match
        List.find_opt
          (fun ancestor -> List.for_all (fun other -> encloses facts ancestor ~inner:other) rest)
          (list_ancestors facts first)
      with
      | Some ancestor -> ancestor
      | None -> Logic.Boolean true)

let is_held facts ~under conjunct =
  encloses facts conjunct ~inner:under
  ||
  match Hash_map.find_opt (Logic.hash_term conjunct) facts.held with
  | Some alike ->
      List.exists
        (fun held -> encloses facts held.condition ~inner:under && held.conjunct = conjunct)
        alike
  | None -> false

let holds facts ~under goal = List.for_all (is_held facts ~under) (Logic.list_conjuncts goal)
