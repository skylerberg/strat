module Symbol_table = Hashtbl.Make (struct
  type t = Logic.symbol

  let equal = ( = )
  let hash = Hashtbl.hash
end)

module Term_table = Hashtbl.Make (struct
  type t = Logic.term

  let equal = ( = )
  let hash = Logic.hash_term
end)

type difference_edge = { left : Logic.term; right : Logic.term; bound : Z.t }

type bounds_context = {
  aliases : Logic.symbol Symbol_table.t;
  constants : Z.t Symbol_table.t;
  definitions : Logic.term Symbol_table.t;
  lower : Z.t Term_table.t;
  upper : Z.t Term_table.t;
  mutable edges : difference_edge list;
}

let empty_bounds () =
  {
    aliases = Symbol_table.create 16;
    constants = Symbol_table.create 16;
    definitions = Symbol_table.create 16;
    lower = Term_table.create 16;
    upper = Term_table.create 16;
    edges = [];
  }

let resolve_alias aliases symbol =
  let rec walk current steps =
    if steps >= 16 then current
    else
      match Symbol_table.find_opt aliases current with
      | Some next when next <> current -> walk next (steps + 1)
      | Some _ | None -> current
  in
  walk symbol 0

let is_linear_definition_rhs term =
  not
    (Logic.exists_subterm
       (function
         | Logic.Symbol _ | Logic.Integer _ -> false
         | Logic.Operation ((Add | Subtract | Negate), _) -> false
         | Logic.Operation (Multiply, [ Logic.Integer _; _ ])
         | Logic.Operation (Multiply, [ _; Logic.Integer _ ]) ->
             false
         | _ -> true)
       term)

let tighten_lower lower term candidate =
  match Term_table.find_opt lower term with
  | Some existing ->
      if Z.gt candidate existing then begin
        Term_table.replace lower term candidate;
        true
      end
      else false
  | None ->
      Term_table.replace lower term candidate;
      true

let tighten_upper upper term candidate =
  match Term_table.find_opt upper term with
  | Some existing ->
      if Z.lt candidate existing then begin
        Term_table.replace upper term candidate;
        true
      end
      else false
  | None ->
      Term_table.replace upper term candidate;
      true

let collect_aliases_from_fact fact aliases constants definitions =
  List.iter
    (function
      | Logic.Operation (Equal, [ Logic.Symbol left_symbol; Logic.Symbol right_symbol ]) ->
          let left_root = resolve_alias aliases left_symbol in
          let right_root = resolve_alias aliases right_symbol in
          if left_root <> right_root then Symbol_table.replace aliases left_root right_root
      | Logic.Operation (Equal, [ Logic.Symbol left_symbol; Logic.Integer value ])
      | Logic.Operation (Equal, [ Logic.Integer value; Logic.Symbol left_symbol ]) ->
          let root = resolve_alias aliases left_symbol in
          Symbol_table.replace constants root value
      | Logic.Operation (Equal, [ Logic.Symbol left_symbol; rhs ]) ->
          let root = resolve_alias aliases left_symbol in
          if
            (not (Symbol_table.mem definitions root))
            && is_linear_definition_rhs rhs
            && not (Logic.mentions [ root ] rhs)
          then Symbol_table.replace definitions root rhs
      | Logic.Operation (Equal, [ lhs; Logic.Symbol right_symbol ]) ->
          let root = resolve_alias aliases right_symbol in
          if
            (not (Symbol_table.mem definitions root))
            && is_linear_definition_rhs lhs
            && not (Logic.mentions [ root ] lhs)
          then Symbol_table.replace definitions root lhs
      | _ -> ())
    (Logic.list_conjuncts fact)

let substitute_aliases_and_constants term aliases constants =
  if Symbol_table.length aliases = 0 && Symbol_table.length constants = 0 then term
  else
    Logic.map_bottom_up
      (function
        | Logic.Symbol symbol -> (
            let root = resolve_alias aliases symbol in
            match Symbol_table.find_opt constants root with
            | Some value -> Logic.Integer value
            | None -> Logic.Symbol root)
        | node -> node)
      term

let expand_definitions term definitions =
  if Symbol_table.length definitions = 0 then term
  else
    let rec expand current depth =
      if depth >= 4 then current
      else
        let next =
          Logic.map_bottom_up
            (function
              | Logic.Symbol symbol as node ->
                  Option.value ~default:node (Symbol_table.find_opt definitions symbol)
              | node -> node)
            current
        in
        if next = current then next else expand next (depth + 1)
    in
    expand term 0

let record_linear_less_equal left right offset context =
  if List.length context.edges >= 128 then ()
  else begin
    let offset_big = Z.of_int offset in
    context.edges <- { left; right; bound = Z.neg offset_big } :: context.edges;
    let terms, constant = Logic.linearize (Logic.subtract left right) in
    let total_constant = Z.add constant offset_big in
    match terms with
    | [ (atom, coefficient) ] ->
        if Z.equal coefficient Z.one then
          ignore (tighten_upper context.upper atom (Z.neg total_constant))
        else if Z.equal coefficient Z.minus_one then
          ignore (tighten_lower context.lower atom total_constant)
    | [ (first_atom, first_coeff); (second_atom, second_coeff) ] ->
        if Z.equal first_coeff Z.one && Z.equal second_coeff Z.minus_one then
          context.edges <-
            { left = first_atom; right = second_atom; bound = Z.neg total_constant }
            :: context.edges
        else if Z.equal first_coeff Z.minus_one && Z.equal second_coeff Z.one then
          context.edges <-
            { left = second_atom; right = first_atom; bound = Z.neg total_constant }
            :: context.edges
    | _ -> ()
  end

let record_fact_bounds fact context =
  List.iter
    (function
      | Logic.Operation (Less_equal, [ left; right ]) ->
          record_linear_less_equal left right 0 context
      | Logic.Operation (Less, [ left; right ]) -> record_linear_less_equal left right 1 context
      | Logic.Operation (Greater_equal, [ left; right ]) ->
          record_linear_less_equal right left 0 context
      | Logic.Operation (Greater, [ left; right ]) -> record_linear_less_equal right left 1 context
      | Logic.Operation (Equal, [ left; right ]) ->
          record_linear_less_equal left right 0 context;
          record_linear_less_equal right left 0 context
      | _ -> ())
    (Logic.list_conjuncts fact)

let relax_bounds context =
  Symbol_table.iter
    (fun symbol value ->
      let term = Logic.Symbol symbol in
      ignore (tighten_lower context.lower term value);
      ignore (tighten_upper context.upper term value))
    context.constants;
  let rec relax pass =
    if pass < 8 then (
      let changed = ref false in
      List.iter
        (fun edge ->
          Option.iter
            (fun right_upper ->
              if tighten_upper context.upper edge.left (Z.add right_upper edge.bound) then
                changed := true)
            (Term_table.find_opt context.upper edge.right);
          Option.iter
            (fun left_lower ->
              if tighten_lower context.lower edge.right (Z.sub left_lower edge.bound) then
                changed := true)
            (Term_table.find_opt context.lower edge.left))
        context.edges;
      if !changed then relax (pass + 1))
  in
  relax 0

let build_bounds facts =
  let context = empty_bounds () in
  List.iter
    (fun fact ->
      if not (Logic.has_quantifier fact) then
        collect_aliases_from_fact fact context.aliases context.constants context.definitions)
    facts;
  let normalized = Symbol_table.create (Symbol_table.length context.definitions) in
  Symbol_table.iter
    (fun symbol body ->
      let rewritten = substitute_aliases_and_constants body context.aliases context.constants in
      if not (Logic.mentions [ symbol ] rewritten) then
        Symbol_table.replace normalized symbol rewritten)
    context.definitions;
  Symbol_table.clear context.definitions;
  Symbol_table.iter (Symbol_table.replace context.definitions) normalized;
  List.iter
    (fun fact ->
      if not (Logic.has_quantifier fact) then
        let rewritten = substitute_aliases_and_constants fact context.aliases context.constants in
        record_fact_bounds rewritten context)
    facts;
  relax_bounds context;
  context

let term_lower_bound term context =
  match Term_table.find_opt context.lower term with
  | Some direct -> Some direct
  | None ->
      let terms, constant = Logic.linearize term in
      let rec sum total = function
        | [] -> Some total
        | (atom, coefficient) :: rest ->
            if Z.gt coefficient Z.zero then
              match Term_table.find_opt context.lower atom with
              | Some bound -> sum (Z.add total (Z.mul coefficient bound)) rest
              | None -> None
            else if Z.lt coefficient Z.zero then
              match Term_table.find_opt context.upper atom with
              | Some bound -> sum (Z.add total (Z.mul coefficient bound)) rest
              | None -> None
            else sum total rest
      in
      sum constant terms

let term_upper_bound term context =
  match Term_table.find_opt context.upper term with
  | Some direct -> Some direct
  | None ->
      let terms, constant = Logic.linearize term in
      let rec sum total = function
        | [] -> Some total
        | (atom, coefficient) :: rest ->
            if Z.gt coefficient Z.zero then
              match Term_table.find_opt context.upper atom with
              | Some bound -> sum (Z.add total (Z.mul coefficient bound)) rest
              | None -> None
            else if Z.lt coefficient Z.zero then
              match Term_table.find_opt context.lower atom with
              | Some bound -> sum (Z.add total (Z.mul coefficient bound)) rest
              | None -> None
            else sum total rest
      in
      sum constant terms

let difference_bound source target context =
  if source = target then Some Z.zero
  else
    let distances = Term_table.create 16 in
    Term_table.replace distances source Z.zero;
    let rec relax pass =
      if pass < 8 then (
        let changed = ref false in
        List.iter
          (fun edge ->
            Option.iter
              (fun current ->
                let candidate = Z.add current edge.bound in
                match Term_table.find_opt distances edge.right with
                | Some existing ->
                    if Z.lt candidate existing then begin
                      Term_table.replace distances edge.right candidate;
                      changed := true
                    end
                | None ->
                    Term_table.replace distances edge.right candidate;
                    changed := true)
              (Term_table.find_opt distances edge.left))
          context.edges;
        if !changed then relax (pass + 1))
    in
    relax 0;
    Term_table.find_opt distances target

let rewrite_bitvec_roundtrips term context =
  Logic.map_bottom_up
    (function
      | Logic.Operation (Bv2nat, [ Logic.Operation (Int2bv { width }, [ inner ]) ]) as node
        when width <= 64 -> (
          let limit = Z.shift_left Z.one width in
          match (term_lower_bound inner context, term_upper_bound inner context) with
          | Some lower, Some upper when Z.geq lower Z.zero && Z.lt upper limit -> inner
          | _ -> node)
      | node -> node)
    term

let linear_upper_bound_with_edges terms constant offset context =
  let entries = Array.of_list terms in
  let count = Array.length entries in
  if count > 8 || List.length context.edges > 64 then None
  else begin
    let used = Array.make count false in
    let total = ref (Z.add constant offset) in
    for first_index = 0 to count - 1 do
      let first_atom, first_coeff = entries.(first_index) in
      if (not used.(first_index)) && Z.equal first_coeff Z.one then
        let second_index = ref 0 in
        while !second_index < count && not used.(first_index) do
          let second_atom, second_coeff = entries.(!second_index) in
          if (not used.(!second_index)) && Z.equal second_coeff Z.minus_one then
            Option.iter
              (fun bound ->
                total := Z.add !total bound;
                used.(first_index) <- true;
                used.(!second_index) <- true)
              (difference_bound first_atom second_atom context);
          incr second_index
        done
    done;
    let rec sum index acc =
      if index >= count then Some acc
      else if used.(index) then sum (index + 1) acc
      else
        let atom, coefficient = entries.(index) in
        if Z.gt coefficient Z.zero then
          match Term_table.find_opt context.upper atom with
          | Some bound -> sum (index + 1) (Z.add acc (Z.mul coefficient bound))
          | None -> None
        else if Z.lt coefficient Z.zero then
          match Term_table.find_opt context.lower atom with
          | Some bound -> sum (index + 1) (Z.add acc (Z.mul coefficient bound))
          | None -> None
        else sum (index + 1) acc
    in
    sum 0 !total
  end

let is_less_equal_discharged left right offset context =
  let offset_big = Z.of_int offset in
  let by_difference =
    match difference_bound left right context with
    | Some bound -> Z.leq (Z.add bound offset_big) Z.zero
    | None -> false
  in
  if by_difference then true
  else
    let by_endpoints =
      match (term_upper_bound left context, term_lower_bound right context) with
      | Some left_upper, Some right_lower ->
          Z.leq (Z.add (Z.sub left_upper right_lower) offset_big) Z.zero
      | _ -> false
    in
    if by_endpoints then true
    else
      let terms, constant = Logic.linearize (Logic.subtract left right) in
      match terms with
      | [] -> Z.leq (Z.add constant offset_big) Z.zero
      | _ -> (
          match linear_upper_bound_with_edges terms constant offset_big context with
          | Some upper -> Z.leq upper Z.zero
          | None -> false)

let rec is_goal_discharged goal context =
  match goal with
  | Logic.Boolean value -> value
  | Logic.Operation (And, [ left; right ]) ->
      is_goal_discharged left context && is_goal_discharged right context
  | Logic.Operation (Less_equal, [ left; right ]) -> is_less_equal_discharged left right 0 context
  | Logic.Operation (Less, [ left; right ]) -> is_less_equal_discharged left right 1 context
  | Logic.Operation (Greater_equal, [ left; right ]) ->
      is_less_equal_discharged right left 0 context
  | Logic.Operation (Greater, [ left; right ]) -> is_less_equal_discharged right left 1 context
  | Logic.Operation (Equal, [ left; right ]) ->
      left = right
      || is_less_equal_discharged left right 0 context
         && is_less_equal_discharged right left 0 context
  | _ -> false

let split_implication_premises goal =
  let rec split acc = function
    | Logic.Operation (Implies, [ premise; conclusion ]) -> split (premise :: acc) conclusion
    | conclusion -> (List.rev acc, conclusion)
  in
  split [] goal

let rebuild_implication premises conclusion =
  List.fold_right (fun premise acc -> Logic.( ==> ) premise acc) premises conclusion

let rec is_dischargeable_shape = function
  | Logic.Boolean _ -> true
  | Logic.Operation (And, [ left; right ]) ->
      is_dischargeable_shape left && is_dischargeable_shape right
  | Logic.Operation ((Less | Less_equal | Greater | Greater_equal | Equal), _) -> true
  | _ -> false

let has_bitvec_roundtrip term =
  Logic.exists_subterm
    (function Logic.Operation (Bv2nat, [ Logic.Operation (Int2bv _, _) ]) -> true | _ -> false)
    term

type simplified = Discharged | Remaining of Logic.query

let simplify_for_proof (query : Logic.query) =
  let premises, conclusion = split_implication_premises query.goal in
  if query.facts = [] && premises = [] then Remaining query
  else if (not (is_dischargeable_shape conclusion)) && not (has_bitvec_roundtrip conclusion) then
    Remaining query
  else
    let context = build_bounds (query.facts @ premises) in
    let aliased_conclusion =
      substitute_aliases_and_constants conclusion context.aliases context.constants
    in
    let rewritten_conclusion = rewrite_bitvec_roundtrips aliased_conclusion context in
    if is_goal_discharged rewritten_conclusion context then Discharged
    else
      let expanded_conclusion = expand_definitions rewritten_conclusion context.definitions in
      if
        expanded_conclusion <> rewritten_conclusion
        && is_goal_discharged expanded_conclusion context
      then Discharged
      else
        let rewritten_goal = rebuild_implication premises rewritten_conclusion in
        if rewritten_goal = query.goal then Remaining query
        else Remaining { query with goal = rewritten_goal }
