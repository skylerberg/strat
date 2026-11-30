module Make (Key : sig
  type t
end) =
struct
  type t = Key.t

  let equal (left : t) right = Stdlib.compare left right = 0
  let hash : t -> int = Hashtbl.hash_param 64 256
  let compare : t -> t -> int = Stdlib.compare
end
