type 'node range = { covering : 'node list }
type 'node location = At of 'node | Over of 'node range | Before of 'node | After of 'node
type 'node piece = Text of string | Quote of 'node | Quote_over of 'node range

type 'node t = {
  code : Diagnostic.Code.t;
  severity : Diagnostic.severity;
  location : 'node location;
  message : 'node piece list;
  notes : ('node location * 'node piece list) list;
}

type quoted = { source_text : string; start : int; stop : int }

type ('node, 'span) source = {
  text : string Lazy.t;
  locate : 'node -> int * int;
  read_quoted : 'node -> quoted;
  make_span : int -> int -> 'span;
}

val render_with : ('node, 'span) source -> 'node t -> 'span Diagnostic.diagnostic
val render_file : text:string -> Source.span t -> Diagnostic.t
val select_shown : Diagnostic.t list -> Diagnostic.t list

module For_testing : sig
  val limit : int
end
