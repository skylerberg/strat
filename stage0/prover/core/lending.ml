let holds_where_lent (clause : Mir.formula) =
  Contracts.mentions_result clause && not (Contracts.mentions_final_result clause)

let lend_part (state : State.symbolic_state) origin (mode : Language.Mode.t) ~handed ~lends_places
    ~write_back =
  let location = Facts.locate state origin in
  match state.lent_part_type with
  | None -> Facts.raise_unsupported location Lent_part_outside_lending_method
  | Some part_type ->
      let lent = State.with_result state (Some handed) in
      Validity.check_valid lent location part_type handed ~deep:true ~moment:Part_lent;
      ( { State.lent_state = lent; lent_origin = origin },
        if mode = Language.Mode.Mut && lends_places then begin
          let final = Encoding.arrive lent "lent" part_type in
          Validity.assume_valid lent part_type final;
          let written : State.symbolic_state = write_back lent final in
          State.with_final_result written final
        end
        else State.with_final_result lent handed )

let read_final_result (state : State.symbolic_state) =
  match state.final_result with
  | Some final -> final
  | None ->
      Facts.raise_bug "`%s` reads `final(result)` where no lend has ended"
        (Names.show_key state.source.key)
