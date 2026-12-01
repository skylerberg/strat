module Make (Key : sig
  type t
end) =
struct
  type t = Key.t

  let equal (left : t) right = Stdlib.compare left right = 0
  let hash : t -> int = Hashtbl.hash_param 64 256
  let compare : t -> t -> int = Stdlib.compare
end

let memoize (type key value) (compute : key -> value) : key -> value =
  let module Computed = Hashtbl.Make (Make (struct
    type t = key
  end))
  in
  let computed = Computed.create 64 in
  fun key ->
    match Computed.find_opt computed key with
    | Some value -> value
    | None ->
        let value = compute key in
        Computed.replace computed key value;
        value
