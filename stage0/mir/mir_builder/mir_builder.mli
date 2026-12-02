val make_body_part : ?interface:Interface.Environment.interface -> Core.t -> Mir.body_part

val make_contract_part :
  ?type_interface:Types.type_interface -> Path.t -> Core.t -> Mir.contract_part

module For_testing : sig
  val make_code : Mir.t -> Mir.code
end
