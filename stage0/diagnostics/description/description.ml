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

let raise_bug format = Compiler_bug.raise_bug ~stage:"Renderer" format

type quoted = { source_text : string; start : int; stop : int }

type ('node, 'span) source = {
  text : string Lazy.t;
  locate : 'node -> int * int;
  read_quoted : 'node -> quoted;
  make_span : int -> int -> 'span;
}

let locate_range source ({ covering } : _ range) =
  match List.map source.locate covering with
  | [] -> raise_bug "a range covers no node"
  | (start, stop) :: others ->
      ( List.fold_left (fun start (other, _) -> min start other) start others,
        List.fold_left (fun stop (_, other) -> max stop other) stop others )

let locate_location source : _ location -> int * int = function
  | At node -> source.locate node
  | Over range -> locate_range source range
  | Before node ->
      let start, _ = source.locate node in
      (start, start)
  | After node ->
      let _, stop = source.locate node in
      (stop, stop)

let render_pieces source pieces =
  String.concat ""
    (List.map
       (function
         | Text text -> text
         | Quote node ->
             let { source_text; start; stop } = source.read_quoted node in
             if start = stop then raise_bug "a quote of an empty span at %d" start;
             String.sub source_text start (stop - start)
         | Quote_over range ->
             let start, stop = locate_range source range in
             String.sub (Lazy.force source.text) start (stop - start))
       pieces)

let render_with source (description : _ t) =
  let start, stop = locate_location source description.location in
  Diagnostic.For_rendering.make ~severity:description.severity
    ~notes:
      (List.map
         (fun (location, note) ->
           let start, stop = locate_location source location in
           (source.make_span start stop, render_pieces source note))
         description.notes)
    ~code:description.code (source.make_span start stop)
    (render_pieces source description.message)

let render_file ~text (description : Source.span t) =
  let locate (span : Source.span) = (span.start, span.stop) in
  render_with
    {
      text = Lazy.from_val text;
      locate;
      read_quoted =
        (fun span ->
          let start, stop = locate span in
          { source_text = text; start; stop });
      make_span = Source.make_span;
    }
    description

let shown_limit = 200

let describe_hidden ~count ~severity position : Source.span t =
  {
    code = Too_many_diagnostics;
    severity;
    location = At (Source.make_zero_width position);
    message = [ Text (Printf.sprintf "%d more diagnostics are not shown." count) ];
    notes = [];
  }

let render_spans (description : Source.span t) =
  render_with
    {
      text = lazy (raise_bug "a description over spans reads source text");
      locate = (fun (span : Source.span) -> (span.start, span.stop));
      read_quoted = (fun _ -> raise_bug "a description over spans quotes source text");
      make_span = Source.make_span;
    }
    description

let select_shown diagnostics =
  let rec take count last = function
    | [] -> []
    | rest when count = shown_limit ->
        [
          render_spans
            (describe_hidden ~count:(List.length rest)
               ~severity:(if List.exists Diagnostic.is_error rest then Error else Warning)
               last);
        ]
    | (first : Diagnostic.t) :: rest -> first :: take (count + 1) first.span.stop rest
  in
  take 0 0 diagnostics

module For_testing = struct
  let limit = shown_limit
end
