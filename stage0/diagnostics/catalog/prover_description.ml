let make code location message =
  { Description.code = Prover code; severity = Error; location; message; notes = [] }

let say text : _ Description.piece list = [ Text text ]
let quote_in { Prover.key; origin } = Description.Quote (Nodes.In_definition (key, origin))
let tick quoted = [ Description.Text "`"; quote_in quoted; Text "`" ]

let capitalize = function
  | Description.Text text :: rest -> Description.Text (String.capitalize_ascii text) :: rest
  | pieces -> pieces

let show_callee = Build.show_callee

let describe_call { Prover.at; callee } =
  match at with
  | Whole_definition -> [ Description.Text ("a " ^ Build.name_call callee) ]
  | Node origin -> Build.describe_call ?callee origin

let describe_recursive_call call =
  match call.Prover.at with
  | Node (Written _) -> [ Description.Text "This recursive call" ]
  | Node (Desugared _) | Whole_definition -> capitalize (describe_call call)

let join_with_and items =
  let last = List.length items - 1 in
  List.concat
    (List.mapi
       (fun index item ->
         if index = 0 then item
         else
           Description.Text (if index < last then ", " else if last = 1 then " and " else ", and ")
           :: item)
       items)

let join separator items =
  List.concat
    (List.mapi
       (fun index item -> (if index = 0 then [] else [ Description.Text separator ]) @ item)
       items)

let describe_value = function
  | Prover.Named name -> [ Description.Text (Printf.sprintf "`%s`" name) ]
  | Quoted quoted -> tick quoted
  | Temporary -> [ Text "a temporary" ]
  | Self_value -> [ Text "`self`" ]
  | Compiler_local -> [ Text "a local that the compiler introduces" ]

let describe_invariant_moment = function
  | Prover.When_lend_ends -> say "when the lend of this part ends"
  | When_passed call -> Text "when it is passed to " :: describe_call call
  | Lambda_result -> say "for the value this lambda returns"
  | Lambda_mut_parameter -> say "for a `mut` parameter when this lambda ends"
  | Lambda_modified_capture -> say "for a variable that this lambda modifies when it ends"
  | Returned_value -> say "for the value returned here"
  | Mut_parameter_at_return name ->
      say (Printf.sprintf "for `%s` when the function returns here" name)
  | Self_at_return -> say "for `self` when the method returns here"
  | Built_here -> say "for the value built here"
  | At_scope_end value ->
      (Description.Text "for " :: describe_value value) @ [ Text " when its scope ends" ]
  | Element_changed -> say "for the element changed here"
  | Part_lent -> say "for the part lent here"

let show_moment = function
  | Prover.On_entry -> "on entry to the loop"
  | After_iteration -> "after an iteration"
  | Where_left -> "where the loop is left"

let show_requirement = function
  | Prover.Room_written -> "have the room it writes into"
  | Elements_mutated -> "have the elements it mutates"
  | Elements_read -> "have the elements it reads"
  | Ends_with_zero -> "end with a zero, which it reads up to"
  | Element_at_index -> "have an element at its index"

let name_dependency { Prover.kind; path; _ } =
  match kind with Reads -> Path.show path | Calls | Uses -> show_callee path

let show_dependency_verb = function Prover.Reads -> "reads" | Calls -> "calls" | Uses -> "uses"

let describe_dependency ({ Prover.kind; omitted; _ } as dependency) =
  let verb = show_dependency_verb kind and name = name_dependency dependency in
  match omitted with
  | None -> Printf.sprintf "This %s `%s`" verb name
  | Some (Omitted_field field) ->
      Printf.sprintf "This leaves out the field `%s`, whose default %s `%s`" field verb name
  | Some (Omitted_argument parameter) ->
      Printf.sprintf "This leaves out the argument `%s`, whose default %s `%s`" parameter verb name

let describe_constant_cycle ~cyclic ({ Prover.kind; path; omitted } as dependency) =
  let cyclic_name = Path.show cyclic in
  let consequence = Printf.sprintf "so `%s` would be computed from itself." cyclic_name in
  let part = match kind with Reads -> "value" | Calls | Uses -> "code" in
  let described = describe_dependency dependency in
  match (omitted, Path.equal path cyclic) with
  | None, true -> Printf.sprintf "%s in its own value, %s" described consequence
  | None, false ->
      Printf.sprintf "%s, whose %s depends on `%s`, %s" described part cyclic_name consequence
  | Some _, true -> Printf.sprintf "%s, %s" described consequence
  | Some _, false ->
      Printf.sprintf "%s. The %s of `%s` depends on `%s`, %s" described part
        (name_dependency dependency) cyclic_name consequence

let describe_circular_proof = function
  | Prover.Circular_invariant { type_; dependency } ->
      Printf.sprintf
        "%s, whose proof depends on the invariant of `%s`, so the invariant would be proven from \
         itself."
        (describe_dependency dependency) (Types.show type_)
  | Circular_contract { cyclic; dependency } when Path.equal dependency.path cyclic ->
      Printf.sprintf "%s in its own contract, so the contract would be proven from itself."
        (describe_dependency dependency)
  | Circular_contract { cyclic; dependency } ->
      Printf.sprintf
        "%s, whose proof depends on the contract of `%s`, so the contract would be proven from \
         itself."
        (describe_dependency dependency) (show_callee cyclic)
  | Circular_inherited_contract { cyclic; dependency } ->
      Printf.sprintf
        "The contract that this method takes from its trait %s `%s`, whose proof depends on the \
         contract of `%s`, so the contract would be proven from itself."
        (show_dependency_verb dependency.kind)
        (name_dependency dependency) (show_callee cyclic)
  | Circular_instance { type_; dependency; cyclic } when Path.equal dependency cyclic ->
      Printf.sprintf
        "A value of type `%s` is used here, and the invariant of that type or of a part of it \
         depends on `%s`, so the invariant would be proven from itself."
        (Types.show type_) (show_callee dependency)
  | Circular_instance { type_; dependency; cyclic } ->
      Printf.sprintf
        "A value of type `%s` is used here. The invariant of that type or of a part of it depends \
         on `%s`, whose proof depends on `%s`, so the invariant would be proven from itself."
        (Types.show type_) (show_callee dependency) (show_callee cyclic)
  | Circular_laws { trait; type_ } ->
      Printf.sprintf
        "This assumes the laws of `%s` for `%s`, whose proof depends on this one, so a law would \
         be proven from itself."
        (Types.show_trait trait) (Types.show type_)

let find_generated_check_code : Ghost.generated_check -> Diagnostic.Code.prover = function
  | Assertion -> Assertion
  | Constant_charges_fit | All_charges_fit | No_constant_charges | Exact_charges_fit
  | Exact_charges_equal | Loop_clause_holds | Default_loop_clause_holds
  | Default_lambda_clause_holds | Loop_needs_cost_clause | Call_has_no_bound
  | Unknown_function_value | Unbounded_intrinsic | Unknown_block_size | Untracked_call
  | Upper_bound_only | Waits_for_tasks | Callee_cost_undefined | Cycle_of_constants
  | Negative_potential | Published_bound_below_potential | Expected_bound_averages
  | Quantifier_cost_varies ->
      Cost

let describe_generated_check : Ghost.generated_check -> string = function
  | Assertion -> "This generated assertion may not hold."
  | Constant_charges_fit ->
      "The calls that this bound counts in their callees' hidden constants may exceed it."
  | All_charges_fit | Exact_charges_fit -> "The cost may exceed this bound."
  | No_constant_charges ->
      "An exact bound cannot count a cost in a callee's hidden constants, which this function \
       incurs."
  | Exact_charges_equal -> "The cost may differ from this exact bound."
  | Loop_clause_holds -> "The loop's cost may exceed its `cost` clause."
  | Default_loop_clause_holds ->
      "This loop has no `cost` clause, so each iteration may run only a constant number of steps \
       and calls, and it may run more. Give the loop a `cost` clause."
  | Default_lambda_clause_holds ->
      "The function type this lambda is passed as states no cost, so the lambda must cost at most \
       a constant, which it may not. Pass a named function with a `cost` clause."
  | Loop_needs_cost_clause ->
      "Give this loop a `cost` clause: the enclosing bound counts its cost, and only a `for` loop \
       over a range or a collection, or a loop with one integer measure, has one by default."
  | Call_has_no_bound -> "This call states no bound that the enclosing `cost` clause can count."
  | Unknown_function_value ->
      "Nothing states the cost of this function value: it is neither a parameter nor passed \
       directly."
  | Unbounded_intrinsic -> "The cost of this operation is unbounded."
  | Unknown_block_size ->
      "The size of this block is fixed only when the code is generated, so a `<=` or `==` bound on \
       `allocated_bytes` cannot count it. Bound it with `O`."
  | Untracked_call ->
      "This call may reach the counted target in a way that no bound states, such as through a \
       lambda."
  | Upper_bound_only ->
      "Only an upper bound is known for the cost of this call, which may spend less, so no `==` \
       bound can count it. State the cost with `<=`, or give the type of the function called an \
       `==` bound."
  | Waits_for_tasks ->
      "This waits for its tasks, which may take any time, so no `time` bound can count it."
  | Callee_cost_undefined ->
      "The time of this callee has no value: its bound depends on its arguments."
  | Cycle_of_constants ->
      "This charge names constants that would have to be chosen before themselves."
  | Negative_potential -> "A part of this potential may be negative."
  | Published_bound_below_potential ->
      "A part of this published bound may be below the same part of the potential."
  | Expected_bound_averages ->
      "The average over every seed of the plain bound may exceed this expected bound."
  | Quantifier_cost_varies ->
      "The cost of this quantifier's body depends on the element, so it cannot be counted once for \
       each element."

let describe_obligation = function
  | Prover.Assertion_may_fail { clause } -> tick clause @ [ Text " may not hold." ]
  | Bit_vector_assertion_may_fail { clause } ->
      tick clause @ [ Text " may not hold for every value of the variables it names." ]
  | Desugared_assertion_may_fail { call } ->
      capitalize (describe_call call) @ [ Text " may not give `true`." ]
  | Recursion_without_smaller_part { call; passage; is_self_call } -> (
      let without_smaller_part =
        "on some cycle of calls through it, no parameter is passed a part of itself each time \
         around, so the recursion may not end: "
        ^
        if is_self_call then "give the function a `decreases` clause."
        else "give the functions on the cycle `decreases` clauses."
      in
      match passage with
      | Direct_call ->
          describe_recursive_call call @ [ Text (" may not end: " ^ without_smaller_part) ]
      | Dictionary { owner; incomparable } ->
          capitalize (describe_call call)
          @ [
              Text
                (Printf.sprintf
                   " uses `%s` where a bound needs it, and its methods reach back here%s. "
                   (Path.show owner)
                   (match incomparable with
                   | None -> ""
                   | Some (Makes_values { parameter; maker }) ->
                       Printf.sprintf
                         " with values that are not parts of the arguments: `%s` makes new values \
                          of `%s`"
                         (Path.show maker) parameter
                   | Some (Holds_out_of_reach { parameter; type_ }) ->
                       Printf.sprintf
                         " with values that may not be parts of the arguments: `%s` holds `%s` \
                          outside its value"
                         (Types.show type_) parameter
                   | Some (Assumed_by_impl impl) ->
                       Printf.sprintf
                         " through `%s`, whose methods may pass values that are not parts of their \
                          arguments"
                         (Path.show impl)));
              Text (String.capitalize_ascii without_smaller_part);
            ]
      | Function_value path ->
          say
            (Printf.sprintf "Naming `%s` as a value reaches back here, and %s" (Path.show path)
               without_smaller_part))
  | Recursion_may_not_end { call; is_self_call = true } ->
      describe_recursive_call call
      @ [
          Text
            " may not end: give the function a `decreases` clause for the prover to show that the \
             recursion ends.";
        ]
  | Recursion_may_not_end { call; is_self_call = false } ->
      capitalize (describe_call call)
      @ [
          Text
            " may not end: it calls back here, and both need a `decreases` clause for the prover \
             to show that the recursion ends.";
        ]
  | Uncompared_recursion { call } ->
      capitalize (describe_call call)
      @ [
          Text
            " may not end: it calls back here, and the prover reads the call without the callee's \
             `decreases` clause.";
        ]
  | Measure_may_not_decrease { call; measures } ->
      capitalize (describe_call call)
      @ Description.Text " may not decrease `"
        :: join ", " (List.map (fun measure -> [ quote_in measure ]) measures)
      @ [ Text "`." ]
  | Recursion_through_impl { call; impl = Inherits } ->
      capitalize (describe_call call)
      @ [
          Text
            " reaches back here through code that its `impl` inherits from its trait. No measure \
             can be stated for that code, so the recursion cannot be shown to end.";
        ]
  | Recursion_through_argument (Function_value path) ->
      say
        (Printf.sprintf
           "Naming `%s` as a value reaches back here, and no `decreases` clause is compared \
            through a function value, so the recursion cannot be shown to end: write it as a \
            direct call, or leave out the `decreases` clauses for the prover to compare parts."
           (Path.show path))
  | Recursion_through_argument (Dictionary_through_call { call; owner }) ->
      capitalize (describe_call call)
      @ [
          Text
            (Printf.sprintf
               " uses `%s` where a bound needs it, and its methods reach back here. No `decreases` \
                clause is compared through such a use, so the recursion cannot be shown to end: \
                write it as a direct call, or leave out the `decreases` clauses for the prover to \
                compare parts."
               (Path.show owner));
        ]
  | Recursion_through_argument (Dictionary_through_name { path; owner }) ->
      say
        (Printf.sprintf
           "Naming `%s` as a value uses `%s` where a bound needs it, and its methods reach back \
            here. No `decreases` clause is compared through such a use, so the recursion cannot be \
            shown to end."
           (Path.show path) (Path.show owner))
  | Recursion_through_argument (Handler owner) ->
      say
        (Printf.sprintf
           "This `provide` gives `%s`, whose methods call back here, so the prover cannot show \
            that the recursion ends."
           (Path.show owner))
  | Constant_cycle { cyclic; dependency } -> say (describe_constant_cycle ~cyclic dependency)
  | Circular_proof circular -> say (describe_circular_proof circular)
  | Precondition_may_fail { clause; call } ->
      tick clause @ (Description.Text " may not hold for " :: describe_call call) @ [ Text "." ]
  | Precondition_may_use { capability; clause; call } ->
      tick clause
      @ (Description.Text " may not hold for " :: describe_call call)
      @ [ Text (Printf.sprintf ", so the call may use `%s`." (Types.show_capability capability)) ]
  | Unmeasured_loop_where_ruled_out { condition } ->
      Description.Text "This loop has no measure, so it may run forever where `"
      :: join " && " (List.map (fun part -> [ quote_in part ]) condition)
      @ [ Text "` holds, which the function's `uses RunForever unless` rules out." ]
  | Uses_where_ruled_out { capability; call; condition } ->
      let shown = Types.show_capability capability in
      capitalize (describe_call call)
      @ Description.Text (Printf.sprintf " may use `%s` where `" shown)
        :: join " && " (List.map (fun part -> [ quote_in part ]) condition)
      @ [ Text (Printf.sprintf "` holds, which the function's `uses %s unless` rules out." shown) ]
  | Out_of_bounds { at } -> tick at @ [ Text " may not be within the collection." ]
  | Intrinsic_requirement { at; requirement } ->
      tick at @ [ Text (Printf.sprintf " may not %s." (show_requirement requirement)) ]
  | Invariant_may_fail { type_; moment } ->
      Description.Text (Printf.sprintf "The invariant of `%s` may not hold " (Types.show type_))
      :: describe_invariant_moment moment
      @ [ Text "." ]
  | Preserved_invariant { type_; value } ->
      Description.Text (Printf.sprintf "The invariant of `%s` may not hold for " (Types.show type_))
      :: describe_value value
      @ [ Text " after an iteration." ]
  | Loop_invariant { clause; moment } ->
      [
        Text "The loop invariant `";
        quote_in clause;
        Text (Printf.sprintf "` may not hold %s." (show_moment moment));
      ]
  | Lambda_promise { promise } ->
      tick promise
      @ [
          Text
            " may not hold of a result of this lambda, and the type of the parameter it is passed \
             for promises it.";
        ]
  | Callback_precondition { clause; call; name } ->
      tick clause
      @ (Description.Text " may not hold for " :: describe_call call)
      @ [ Text (Printf.sprintf " through `%s`." name) ]
  | Visited_out_of_order ->
      say
        "This loop names `visited`, and the `next` of its cursor may not give the values of the \
         cursor's `model()` in order."
  | Loop_measure_may_not_decrease -> say "This loop's measure may not decrease."
  | Element_count_changes ->
      say
        "An iteration of this loop may change how many elements the collection has. The \
         collection's `element_mut` must leave its `count` as it was."
  | Out_of_range { at; type_ } ->
      tick at @ [ Text (Printf.sprintf " may not fit in `%s`." (Types.show type_)) ]
  | Divisor_may_be_zero { at } -> [ Text "The divisor in `"; quote_in at; Text "` may be zero." ]
  | Division_overflow { at; type_ } ->
      tick at
      @ [ Text (Printf.sprintf " may overflow `%s`: the least value over -1." (Types.show type_)) ]
  | Overflow { at; type_ } ->
      tick at @ [ Text (Printf.sprintf " may overflow `%s`." (Types.show type_)) ]
  | Shift_amount { amount; is_operand; bits } ->
      [
        Text (if is_operand then "The shift amount `" else "The shift amount in `");
        quote_in amount;
        Text (Printf.sprintf "` may not be less than %d." bits);
      ]
  | Float_conversion { at; target } ->
      tick at
      @ [
          Text
            (Printf.sprintf
               " may not fit `%s`: it must be a number that, cut toward zero, is in its range."
               (Types.show target));
        ]
  | Not_a_scalar_value { at } ->
      tick at @ [ Text " may not be a Unicode scalar value, which a `Character` must be." ]
  | Unreachable_reached -> say "This `unreachable` may be reached."
  | May_not_return_under_no_allocation returning ->
      say
        ((match returning with
           | Named_function function_ -> Printf.sprintf "`%s`" (Build.show_callee function_)
           | This_method -> "This method"
           | This_lambda -> "This lambda")
        ^ " may not return: its code, or a function it calls, may run out of memory. `cost \
           allocations == 0` is stated for it, and a call through a bound, or of a function value, \
           takes that clause to mean that the function returns.")
  | Impl_precondition { clause } ->
      tick clause
      @ [
          Text
            " may not follow from the trait's precondition, which callers through the trait show, \
             and an `impl`'s precondition must.";
        ]
  | Trait_precondition { clause } ->
      [
        Description.Text "The trait's precondition `";
        quote_in clause;
        Text
          "` may not follow from the method's own. An `impl` restates its trait's precondition in \
           its own terms and does not widen it.";
      ]
  | Impl_callback_requires { parameter; clause } ->
      tick clause
      @ [
          Text
            (Printf.sprintf
               " for `%s` may not follow from the trait's callback precondition. An `impl` \
                restates its trait's callback contract as an equivalent one."
               parameter);
        ]
  | Trait_callback_requires { parameter; clause } ->
      [
        Description.Text "The trait's callback precondition `";
        quote_in clause;
        Text
          (Printf.sprintf
             "` for `%s` may not follow from the method's own. A caller through the trait passes a \
              callback that assumes it, so this `impl` could call `%s` on an input that violates \
              its precondition."
             parameter parameter);
      ]
  | Impl_callback_ensures { parameter; clause } ->
      tick clause
      @ [
          Text
            (Printf.sprintf
               " for `%s` may not follow from the trait's callback postcondition. A caller through \
                the trait proves only the trait's postcondition, so this `impl` cannot assume a \
                stronger one."
               parameter);
        ]
  | Trait_callback_ensures { parameter; clause } ->
      [
        Description.Text "The trait's callback postcondition `";
        quote_in clause;
        Text
          (Printf.sprintf
             "` for `%s` may not follow from the method's own. An `impl` restates its trait's \
              callback contract as an equivalent one."
             parameter);
      ]
  | Impl_capability_condition { capability; clause } ->
      let shown = Types.show_capability capability in
      tick clause
      @ [
          Text
            (Printf.sprintf
               " may not follow from the trait's condition after `%s unless`. A caller without \
                `%s` proves only the trait's condition, so this `impl` could use `%s` in code that \
                has no `%s`."
               shown shown shown shown);
        ]
  | Postcondition { clause; promiser; moment } -> (
      let failure =
        match (moment, promiser) with
        | Where_lent, _ -> " may not hold for the part lent here."
        | At_lend_end, _ -> " may not hold when the method ends here."
        | At_return, None -> " may not hold when the function returns here."
        | At_return, Some _ -> " may not hold when the method returns here."
      in
      match promiser with
      | None -> tick clause @ [ Text failure ]
      | Some promiser ->
          [
            Text (Printf.sprintf "`%s`'s `" (Path.show_name promiser));
            quote_in clause;
            Text ("`" ^ failure);
          ])
  | Law_may_fail { trait; law; for_type; case } ->
      say
        (Printf.sprintf "The law `%s.%s` may not hold for `%s`%s." (Types.show_trait trait) law
           (Types.show for_type)
           (match case with
           | Some { value; variant } -> Printf.sprintf " where `%s` is `%s`" value variant
           | None -> ""))
  | May_alias { first; second } ->
      [
        Text "`";
        quote_in first;
        Text "` and `";
        quote_in second;
        Text "` may reach the same elements, which are used together.";
      ]
  | Function_requirement { function_; use; clause } ->
      [
        Text
          (Printf.sprintf "`%s` is %s, so its `"
             (match function_ with
             | Named_function path -> Path.show path
             | Callback_parameter name -> name)
             (match use with
             | Used_as_value type_ ->
                 Printf.sprintf "used as a value of `%s`, a type that states no `requires`"
                   (Types.show type_)
             | Passed_for_parameter ->
                 "passed for a parameter whose type may not imply its `requires`"));
        quote_in clause;
        Text "` may not hold.";
      ]
  | Callback_promise { promise; unpromised } ->
      [
        Text "This argument's parameter promises `";
        quote_in promise;
        Text
          ("` of each result of the function passed for it, "
          ^
          match unpromised with
          | Nothing_promises -> "and nothing promises it of the function passed here."
          | Type_may_not_promise name ->
              Printf.sprintf "and the type of `%s` may not promise it." name
          | Ensures_may_not_promise path ->
              Printf.sprintf "and the `ensures` of `%s` may not promise it." (Path.show path));
      ]
  | Duplicate_key { key } ->
      [
        Text "The key `";
        (match key with Some key -> quote_in key | None -> Text "this key");
        Text "` may equal an earlier key of this map.";
      ]
  | Generated_check_may_fail { check; moment } -> (
      say (describe_generated_check check)
      @
      match moment with
      | Some moment ->
          say (Printf.sprintf " It is a loop invariant, which must hold %s." (show_moment moment))
      | None -> [])

let find_code : Prover.obligation -> Diagnostic.Code.prover = function
  | Assertion_may_fail _ | Bit_vector_assertion_may_fail _ | Desugared_assertion_may_fail _ ->
      Assertion
  | Recursion_without_smaller_part _ | Recursion_may_not_end _ | Uncompared_recursion _
  | Measure_may_not_decrease _ | Recursion_through_impl _ | Recursion_through_argument _
  | Loop_measure_may_not_decrease | Unmeasured_loop_where_ruled_out _ ->
      Termination
  | Constant_cycle _ -> Constant_cycle
  | Circular_proof _ -> Circular_proof
  | Precondition_may_fail _ | Intrinsic_requirement _ | Callback_precondition _ | Float_conversion _
  | Not_a_scalar_value _ | Impl_precondition _ | Trait_precondition _ | Impl_callback_requires _
  | Trait_callback_requires _ | Impl_capability_condition _ | Function_requirement _ ->
      Requires
  | Precondition_may_use _ | Uses_where_ruled_out _ -> Capability_condition
  | May_not_return_under_no_allocation _ -> Cost
  | Out_of_bounds _ -> Out_of_bounds
  | Invariant_may_fail _ | Preserved_invariant _ | Loop_invariant _ | Visited_out_of_order
  | Element_count_changes ->
      Invariant
  | Lambda_promise _ | Postcondition _ | Callback_promise _ | Impl_callback_ensures _
  | Trait_callback_ensures _ ->
      Ensures
  | Out_of_range _ -> Out_of_range
  | Divisor_may_be_zero _ -> Division
  | Division_overflow _ | Overflow _ -> Overflow
  | Shift_amount _ -> Shift
  | Unreachable_reached -> Unreachable
  | Law_may_fail _ -> Law
  | May_alias _ | Duplicate_key _ -> Disjoint
  | Generated_check_may_fail { check; _ } -> find_generated_check_code check

let locate : Prover.location -> _ = function
  | Node origin -> Build.at origin
  | Whole_definition -> At Definition

let describe_stop = Codegen_description.describe_stop ~show_file:Path.show_file

let describe_stop_sentence stop =
  let sentence =
    String.concat " "
      (List.map String.trim (String.split_on_char '\n' (String.trim (describe_stop stop))))
  in
  if String.ends_with ~suffix:"." sentence then sentence else sentence ^ "."

let describe_failed_runs failed_runs =
  List.map
    (function
      | Prover.Constant_run { path; stop } ->
          Description.Text
            (Printf.sprintf " The evaluation of `%s` stopped, so its value is not known: %s"
               (Path.show path) (describe_stop_sentence stop))
      | Assertion_run stop ->
          Text
            (Printf.sprintf " Its evaluation stopped, so its result is not known: %s"
               (describe_stop_sentence stop)))
    failed_runs

let describe_failure (code : Diagnostic.Code.prover) = function
  | Prover.Refuted -> say " This fails every time the code reaches it."
  | Falsifiable { failed_runs } -> describe_failed_runs failed_runs
  | Undecided { unknown; has_untriggered_fact; failed_runs } ->
      Text
        ((match unknown with
           | Out_of_steps ->
               " The solver reached its step limit before it decided whether this holds."
           | Incomplete reason ->
               Printf.sprintf
                 " The solver's decision procedures are incomplete for this query, so it stopped \
                  without deciding whether this holds. Z3 gives the reason `%s`."
                 reason)
        ^ (match code with
          | Cost ->
              " A bound that is too small ends this way too, since only a large input exceeds it \
               and the solver does not search for one. If the bound is right, a `proof` block or a \
               theorem can lead the solver to the proof."
          | _ ->
              " If the code is correct, a `proof` block or a theorem can lead the solver to the \
               proof.")
        ^
        if has_untriggered_fact then
          " A quantified fact in the query has no trigger, so an `assert` of that fact at the term \
           the proof needs may be enough."
        else "")
      :: describe_failed_runs failed_runs

let describe_withheld = function
  | [] -> []
  | callees ->
      Description.Text " A specification learns nothing here from the contract of "
      :: join_with_and
           (List.map
              (fun callee -> [ Description.Text ("`" ^ Build.show_callee callee ^ "`") ])
              callees)
      @ say
          ", since the call may not return: the function may run out of memory, or it calls a \
           method of a bound or a function value that does not state `cost allocations == 0`."

let advise_other_ways : Diagnostic.Code.prover -> _ = function
  | Overflow | Division | Shift ->
      say " It can also be checked first with an `if`, or done with the checked operation."
  | Out_of_bounds ->
      say " It can also be checked first with an `if`, or, for one element, read with `get`."
  | _ -> []

let show_construct = function
  | Prover.Unsolved_size -> "an unsolved size"
  | Elements_of type_ -> Printf.sprintf "the elements of `%s`" (Types.show type_)
  | Sequence_elements -> "the elements of a sequence"
  | Intrinsic_at_parameter { operation; parameter } ->
      Printf.sprintf "`intrinsic.%s` at the type parameter `%s`"
        (Intrinsic.show_operation operation)
        (Types.show parameter)
  | Negation_of type_ -> Printf.sprintf "negating a value of `%s`" (Types.show type_)
  | Shift_of type_ -> Printf.sprintf "a shift of `%s`" (Types.show type_)
  | Range_of type_ -> Printf.sprintf "a range of `%s`" (Types.show type_)
  | Field field -> Printf.sprintf "the field `%s`" field
  | Alternatives_binding_mut -> "a name that the alternatives of a pattern bind `mut`, here"
  | Hidden_field_of type_ ->
      Printf.sprintf "a field of `%s`, whose fields the prover does not see" (Types.show type_)
  | Fields_of type_ -> Printf.sprintf "the fields of `%s`" (Types.show type_)
  | Constant_assignment -> "assigning to a constant"
  | Float_literal_without_type -> "a float literal without a float type"
  | Lent_part_outside_lending_method -> "a lent part outside a lending method's body"
  | Hidden_variant_of type_ ->
      Printf.sprintf "a variant of `%s`, which the prover does not see" (Types.show type_)
  | Nonreturning_specification_call -> "a call in a specification that never returns"
  | Literal_of type_ -> Printf.sprintf "a literal of `%s`" (Types.show type_)
  | Unreadable_function_value -> "a function the prover cannot read, used as a value"
  | String_pattern_on type_ -> Printf.sprintf "a string pattern on `%s`" (Types.show type_)
  | Specification_function -> "this specification function"
  | Ghost_function_definition ->
      "a ghost function whose definition makes a value that its parameters do not determine"

let describe_instance ({ builtins; condition } : Prover.instance) =
  match
    List.map
      (fun (parameter, builtin) ->
        Printf.sprintf "`%s` is `%s`" parameter (Language.Builtin_type.show builtin))
      builtins
    @ if condition = [] then [] else [ Printf.sprintf "`%s`" (Types.show_condition condition) ]
  with
  | [] -> []
  | facts -> [ Description.Text ("Where " ^ String.concat " and " facts ^ ": ") ]

let describe : Prover.t -> Nodes.description = function
  | Proves { location; instance; obligation } ->
      make (find_code obligation) (locate location)
        (describe_instance instance @ describe_obligation obligation)
  | Unproven { location; instance; obligation; failure; withheld; cited = _ } ->
      let code = find_code obligation in
      make code (locate location)
        (describe_instance instance @ describe_obligation obligation @ describe_failure code failure
       @ describe_withheld withheld @ advise_other_ways code)
  | Unreadable { location; construct; foreign } ->
      make Unsupported (locate location)
        (say
           (Printf.sprintf "The prover cannot read %s yet, so nothing in this definition is proven."
              (match foreign with
              | Some definition ->
                  Printf.sprintf "%s, in `%s`" (show_construct construct) (Path.show definition)
              | None -> show_construct construct)))
  | Unevaluated { path; stop } ->
      make Evaluation (At Nodes.Definition)
        (say
           (Printf.sprintf "The value of `%s` cannot be computed: %s" (Path.show path)
              (describe_stop stop)))

let find_cited : Prover.t -> Prover.quoted option = function
  | Unproven { cited; _ } -> cited
  | Proves _ | Unreadable _ | Unevaluated _ -> None

let describe_cited diagnostic (citation : Prover.citation) =
  let (description : Nodes.description) = describe diagnostic in
  match (find_cited diagnostic, citation) with
  | Some { key; origin }, Cited_here ->
      {
        description with
        notes =
          description.notes
          @ [
              ( Description.At (Nodes.In_definition (key, origin)),
                say "This is the clause that must hold." );
            ];
      }
  | Some _, Cited_at { path; line } ->
      {
        description with
        message =
          description.message
          @ say (Printf.sprintf " The clause that must hold is at `%s:%d`." path line);
      }
  | None, _ -> description
