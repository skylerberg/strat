val check_constant : Env.t -> Env.source -> Path.t -> Mir.t -> Check.t list
val check_function : Env.t -> Env.source -> Path.t -> Check.t list
val check_type : Env.t -> Env.source -> Path.t -> Types.ty -> Check.t list
val check_impl : Env.t -> Env.source -> Path.t -> Check.t list
