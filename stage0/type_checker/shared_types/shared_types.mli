type id = int

type local =
  | Declared of { origin : Source.node_id; name : string }
  | Trait_parameter of { index : int; name : string }
  | Self
  | Synthetic of int

type 'indirect target =
  | Function of { path : Path.t; instantiation : Types.instantiation }
  | Trait_method of {
      trait : Types.trait_reference;
      name : string;
      self_type : Types.ty;
      instantiation : Types.instantiation;
      evidence : Types.evidence;
    }
  | Capability_method of { capability : Path.t; name : string }
  | Intrinsic of { operation : Intrinsic.operation; type_arguments : Types.argument list }
  | Indirect of 'indirect

type specification_function =
  | Log
  | Power
  | Callback_cost of Language.Metric.t
  | Callback_ensures
  | Calls

type conversion = Widen | To_integer | From_integer | To_view
type provided = { capability : Path.t; impl : Path.t; arguments : Types.substitution }

type calls_target =
  | Function_parameter of local
  | Capability of Path.t
  | Capability_method of Path.t * string

type resource = Metric of Language.Metric.t | Calls of calls_target
