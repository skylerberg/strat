type key = Source of Tree.source_local | Numbered of Tree.local

module Keys = Set.Make (struct
  type t = key

  let compare = compare
end)

type state = Unreached | Reached of Keys.t
type t = { locals : Tree.local_info array; state : state }

let key_of (locals : Tree.local_info array) local =
  match locals.(local).kind with
  | Source { local = source; _ } -> Source source
  | Temporary | Lent _ -> Numbered local

let join left right =
  match (left, right) with
  | Unreached, other | other, Unreached -> other
  | Reached left, Reached right -> Reached (Keys.union left right)

let restrict state ~to_ =
  match (state, to_) with
  | Unreached, _ | _, Unreached -> state
  | Reached keys, Reached kept -> Reached (Keys.inter keys kept)

let holds state key = match state with Unreached -> true | Reached keys -> Keys.mem key keys

let rec list_returned_locals (statements : Tree.statement list) =
  List.concat_map
    (fun (statement : Tree.statement) ->
      (match statement.kind with
        | Resume { exits; _ } ->
            List.filter_map (fun (exit_ : Tree.early_exit) -> exit_.returned) exits
        | _ -> [])
      @ List.concat_map
          (fun (nested : Tree.block) -> list_returned_locals nested.statements)
          (Walk.list_nested_blocks statement))
    statements

let reached_with locals bound = Reached (Keys.of_list (List.map (key_of locals) bound))

let at_entry (body : Tree.body) =
  {
    locals = body.locals;
    state =
      reached_with body.locals
        (body.parameters @ body.captures @ list_returned_locals body.statements);
  }

let rec list_place_reads (place : Tree.place) =
  (match place.root with Local local -> [ local ] | Constant _ | Literal _ -> [])
  @ List.concat_map
      (fun (projection : Tree.projection) ->
        match projection with
        | Element { index; _ } -> list_operand_reads index
        | Range { start; stop; _ } ->
            list_operand_reads start @ Option.fold ~none:[] ~some:list_operand_reads stop
        | Field _ | Variant_field _ -> [])
      place.projections

and list_operand_reads : Tree.operand -> Tree.local list = function
  | Use { place; _ } | Borrow { place; _ } | Take { place; _ } -> list_place_reads place
  | Immediate _ -> []

let list_target_reads : Tree.operand Tree.target -> Tree.local list = function
  | Indirect function_value -> list_operand_reads function_value
  | Function _ | Trait_method _ | Capability_method _ | Intrinsic _ -> []

let list_call_reads (call : Tree.call) =
  list_target_reads call.callee.target
  @ List.concat_map
      (fun (argument : Tree.argument) -> list_operand_reads argument.value)
      call.arguments

let list_specification_reads : Tree.specification -> Tree.local list = function
  | Result | Entry _ | Visited | Final_result | Ghost _ | Quantified _ -> []
  | Identical (left, right) -> list_operand_reads left @ list_operand_reads right
  | Applied { arguments; _ } | Ghost_call { arguments; _ } ->
      List.concat_map list_operand_reads arguments
  | Callee_cost { callee; _ } -> list_target_reads callee
  | Map entries ->
      List.concat_map
        (fun (key, value) -> list_operand_reads key @ list_operand_reads value)
        entries
  | Ghost_sum { elements; _ } -> list_operand_reads elements
  | Seed_total value -> list_operand_reads value

let list_rvalue_reads : Tree.rvalue -> Tree.local list = function
  | Operand value | Not value | Convert { value; _ } | Copy value -> list_operand_reads value
  | Operation { operands; _ } | Array operands -> List.concat_map list_operand_reads operands
  | Compare { left; right; _ } -> list_operand_reads left @ list_operand_reads right
  | Construct { fields; _ } -> List.concat_map (fun (_, field) -> list_operand_reads field) fields
  | Is_variant { place; _ } -> list_place_reads place
  | Function_value _ | Value_parameter _ -> []
  | Lambda { captures; _ } ->
      List.concat_map (fun (capture : Tree.capture) -> list_place_reads capture.place) captures
  | Specification specification -> list_specification_reads specification

type walk = {
  locals : Tree.local_info array;
  read : state -> Source.origin -> Tree.local_info array -> Tree.local -> unit;
  enter_nested : state -> Tree.nested_tree -> unit;
  breaks : state list ref option;
}

let keep_sources = function
  | Unreached -> Unreached
  | Reached keys -> Reached (Keys.filter (function Source _ -> true | Numbered _ -> false) keys)

let read (walk : walk) state origin locals = List.iter (walk.read state origin walk.locals) locals

let bind (walk : walk) state local =
  match state with
  | Unreached -> Unreached
  | Reached keys -> Reached (Keys.add (key_of walk.locals local) keys)

let unbind (walk : walk) state ended =
  match state with
  | Unreached -> Unreached
  | Reached keys ->
      Reached
        (List.fold_left (fun keys local -> Keys.remove (key_of walk.locals local) keys) keys ended)

let read_parameters walk state origin (locals : Tree.local_info array) parameters =
  List.iter
    (fun parameter ->
      match locals.(parameter).kind with
      | Source _ -> walk.read state origin locals parameter
      | Temporary | Lent _ -> walk.read (Reached Keys.empty) origin locals parameter)
    parameters

let read_formula walk state origin (formula : Tree.formula) ~arguments =
  match arguments with
  | [] -> read_parameters walk state origin formula.locals formula.parameters
  | _ -> read walk state origin (List.concat_map list_operand_reads arguments)

let read_loop_clauses walk state origin (loop : Tree.loop) =
  List.iter
    (fun (clause : Tree.loop_clause) ->
      match clause with
      | Invariant { clause; arguments; _ } -> read_formula walk state origin clause ~arguments
      | Decreases measures ->
          List.iter (fun measure -> read_formula walk state origin measure ~arguments:[]) measures
      | Cost { bound = Order_of amount | At_most amount | Exactly amount; _ } ->
          read_formula walk state origin amount ~arguments:[])
    loop.clauses

let write walk state origin (target : Tree.place) =
  match target with
  | { root = Local local; projections = [] } -> bind walk state local
  | _ ->
      read walk state origin (list_place_reads target);
      state

let rec through_statements walk state statements =
  List.fold_left (through_statement walk) state statements

and through_block walk state origin (block : Tree.block) =
  let state = through_statements walk state block.statements in
  read walk state origin (Option.fold ~none:[] ~some:list_operand_reads block.value);
  state

and through_statement walk state (statement : Tree.statement) =
  match state with
  | Unreached -> Unreached
  | Reached _ -> (
      let origin = statement.origin in
      match statement.kind with
      | Basic basic -> through_basic walk state origin basic
      | Choose { target; choice } ->
          write walk (through_choice walk state origin choice) origin target
      | Assert_by_bit_vector { condition; names; code } ->
          let state = through_block walk state origin code in
          read walk state origin (list_operand_reads condition @ names);
          state
      | While { loop; condition; body; failed; compared } ->
          read_loop_clauses walk state origin loop;
          Option.iter
            (fun (compared : Tree.compared) ->
              let tested = through_statements walk state compared.statements in
              read walk tested origin
                (list_operand_reads compared.left @ list_operand_reads compared.right))
            compared;
          let tested = through_block walk state origin condition in
          let breaks = ref [] in
          ignore (through_block { walk with breaks = Some breaks } tested origin body);
          List.fold_left join (through_statements walk tested failed) !breaks
      | For { loop; iteration; part; elements; bindings; body } ->
          let outer =
            match elements with
            | Some elements ->
                let counted = through_block walk state origin elements.count in
                read walk counted origin (list_place_reads elements.collection);
                counted
            | None -> state
          in
          read walk outer origin
            (match iteration with
            | Range { start; stop; _ } -> list_operand_reads start @ list_operand_reads stop
            | Pull { cursor; next; _ } -> list_place_reads cursor @ list_target_reads next.target);
          let inside = bind walk outer part in
          let breaks = ref [] in
          let iterating = { walk with breaks = Some breaks } in
          let bound_element = through_block iterating inside origin bindings in
          (match elements with
          | Some { element = Sequence_element { place; _ }; _ } ->
              read walk bound_element origin (list_place_reads place)
          | Some { element = From_call _; _ } | None -> ());
          read_loop_clauses walk bound_element origin loop;
          ignore (through_block iterating bound_element origin body);
          restrict (List.fold_left join outer !breaks) ~to_:outer
      | Fork { branches; _ } ->
          List.fold_left
            (fun joined branch -> join joined (through_block walk state origin branch))
            Unreached branches
      | Provide { target; provided; body; _ } ->
          read walk state origin
            (List.concat_map
               (fun (provided : Tree.provided) -> list_operand_reads provided.value)
               provided);
          write walk (through_block walk state origin body) origin target
      | Resume { winner; exits } ->
          read walk state origin [ winner ];
          List.fold_left
            (fun joined (exit_ : Tree.early_exit) ->
              join joined (through_block walk state origin exit_.resumed))
            state exits
      | Yield value ->
          read walk state origin (list_operand_reads value);
          state
      | Jump jump ->
          (match jump with
          | Return returned ->
              read walk state origin (Option.fold ~none:[] ~some:list_operand_reads returned)
          | Break -> Option.iter (fun breaks -> breaks := state :: !breaks) walk.breaks
          | Cancel { returned; _ } ->
              read walk state origin
                (Option.fold ~none:[] ~some:(fun (value, _) -> list_operand_reads value) returned)
          | Continue | Unreachable | Written_unreachable | Todo -> ());
          Unreached)

and through_basic walk state origin (basic : Tree.basic) =
  match basic with
  | Assign { target; value = Specification (Quantified { range; parameter; matches; body; _ }) } ->
      (match range with
      | Over_range { start; stop; _ } ->
          read walk state origin (list_operand_reads start @ list_operand_reads stop)
      | Over_type _ -> ());
      let inside = bind walk state parameter in
      ignore (through_block walk (through_block walk inside origin matches) origin body);
      write walk state origin target
  | Assign { target; value } ->
      read walk state origin (list_rvalue_reads value);
      write walk state origin target
  | Call { destination; call } ->
      read walk state origin (list_call_reads call);
      Option.fold ~none:state ~some:(write walk state origin) destination
  | Lend { part; call } ->
      read walk state origin (list_call_reads call);
      bind walk state part
  | Live _ | Loan_end _ -> state
  | Dead ended -> unbind walk state ended
  | Assert value | Echo value ->
      read walk state origin (list_operand_reads value);
      state
  | Loan_start { borrowed; _ } ->
      read walk state origin (list_operand_reads borrowed);
      state
  | Ghost_assert { condition; arguments; _ } ->
      read_formula walk state origin condition ~arguments;
      state
  | Ghost_assign { value; arguments; _ } ->
      read_formula walk state origin value ~arguments;
      state
  | Ghost_choose { condition; witness; arguments; _ } ->
      read_formula walk state origin condition ~arguments;
      read_formula walk state origin witness ~arguments;
      state
  | Proof nested | Evaluated_assert nested ->
      read_parameters walk state origin nested.body.locals nested.body.parameters;
      walk.enter_nested state nested;
      state

and through_choice walk state origin : Tree.choice -> state = function
  | Conditional { condition; then_; else_ } ->
      let tested = through_block walk state origin condition in
      join (through_block walk tested origin then_) (through_block walk tested origin else_)
  | Cases cases ->
      let _, joined =
        List.fold_left
          (fun (current, joined) (case : Tree.case) ->
            let tested = through_block walk current origin case.tests in
            let guarded =
              Option.fold ~none:tested ~some:(through_block walk tested origin) case.guard
            in
            (join tested guarded, join joined (through_block walk guarded origin case.value)))
          (state, Unreached) cases
      in
      joined
  | Connective { left; right; _ } ->
      let evaluated = through_block walk state origin left in
      join evaluated (through_block walk evaluated origin right)

let ignoring (bound : t) =
  {
    locals = bound.locals;
    read = (fun _ _ _ _ -> ());
    enter_nested = (fun _ _ -> ());
    breaks = None;
  }

let is_bound (bound : t) local = holds bound.state (key_of bound.locals local)

let after (bound : t) statement =
  { bound with state = through_statement (ignoring bound) bound.state statement }

let after_statements (bound : t) statements =
  { bound with state = through_statements (ignoring bound) bound.state statements }

let at_for_body (bound : t) ~part ~(bindings : Tree.block) =
  after_statements { bound with state = bind (ignoring bound) bound.state part } bindings.statements

let describe (locals : Tree.local_info array) local =
  match locals.(local).kind with
  | Source { local = source; _ } -> (
      match source with
      | Declared { name; _ } | Trait_parameter { name; _ } -> Printf.sprintf "`%s`" name
      | Self -> "`self`"
      | Synthetic _ -> Printf.sprintf "local _%d" local)
  | Temporary -> Printf.sprintf "temporary _%d" local
  | Lent _ -> Printf.sprintf "lent local _%d" local

let rec make_checking_walk ~after_stage ~definition ~where locals =
  {
    locals;
    read =
      (fun state origin (read_locals : Tree.local_info array) local ->
        if not (holds state (key_of read_locals local)) then
          Compiler_bug.raise_bug ~stage:"MIR"
            "after %s, %s of `%s` reads %s at node %d, where it is not bound" after_stage where
            definition (describe read_locals local) (Source.locate_origin origin));
    enter_nested =
      (fun state (nested : Tree.nested_tree) ->
        check_body ~after_stage ~definition ~where:"a nested body"
          ~entry:(join (keep_sources state) (at_entry nested.body).state)
          nested.body;
        Array.iter
          (fun lambda ->
            check_body ~after_stage ~definition ~where:"a nested lambda"
              ~entry:(at_entry lambda).state lambda)
          nested.lambdas);
    breaks = None;
  }

and check_formula ~after_stage ~definition (formula : Tree.formula) =
  let walk = make_checking_walk ~after_stage ~definition ~where:"a formula" formula.locals in
  ignore
    (through_block walk
       (reached_with formula.locals formula.parameters)
       formula.origin formula.value);
  Array.iter
    (fun lambda ->
      check_body ~after_stage ~definition ~where:"a formula's lambda" ~entry:(at_entry lambda).state
        lambda)
    formula.lambdas

and check_loop_formulas ~after_stage ~definition (loop : Tree.loop) =
  List.iter
    (fun (clause : Tree.loop_clause) ->
      match clause with
      | Invariant { clause; _ } -> check_formula ~after_stage ~definition clause
      | Decreases measures -> List.iter (check_formula ~after_stage ~definition) measures
      | Cost { bound = Order_of amount | At_most amount | Exactly amount; _ } ->
          check_formula ~after_stage ~definition amount)
    loop.clauses

and check_body ~after_stage ~definition ~where ~entry (body : Tree.body) =
  let walk = make_checking_walk ~after_stage ~definition ~where body.locals in
  ignore (through_statements walk entry body.statements);
  Walk.iter_run_statements
    (fun (statement : Tree.statement) ->
      match statement.kind with
      | Basic (Ghost_assert { condition = formula; _ } | Ghost_assign { value = formula; _ }) ->
          check_formula ~after_stage ~definition formula
      | Basic (Ghost_choose { condition; witness; _ }) ->
          check_formula ~after_stage ~definition condition;
          check_formula ~after_stage ~definition witness
      | While { loop; _ } | For { loop; _ } -> check_loop_formulas ~after_stage ~definition loop
      | _ -> ())
    body.statements

let check ~after_stage ~definition (code : Tree.t) =
  check_body ~after_stage ~definition ~where:"the body" ~entry:(at_entry code.body).state code.body;
  Array.iteri
    (fun index lambda ->
      check_body ~after_stage ~definition
        ~where:(Printf.sprintf "lambda %d" index)
        ~entry:(at_entry lambda).state lambda)
    code.lambdas;
  Array.iter
    (fun (declaration : Tree.ghost_declaration) ->
      Option.iter (check_formula ~after_stage ~definition) declaration.initial)
    code.ghosts;
  Array.iter
    (fun (ghost_function : Tree.ghost_function) ->
      match ghost_function.definition with
      | Defined formula -> check_formula ~after_stage ~definition formula
      | Abstract { ensures; witness; _ } ->
          List.iter (check_formula ~after_stage ~definition) ensures;
          check_formula ~after_stage ~definition witness)
    code.ghost_functions
