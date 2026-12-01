type input =
  | Next of {
      kind : Token.kind;
      span : Source.span;
      first_line_break : Source.span option;
      blank_line : bool;
    }
  | End of {
      position : int;
      first_line_break : Source.span option;
      blank_line : bool;
      ends_unterminated : bool;
    }

val lex_file :
  source:Source.t ->
  diagnostics:Syntax_catalog.Lexing.t Dynarray.t ->
  recovery:bool ->
  (unit -> input) ->
  Token.t array * bool

val lex_interpolation :
  source:Source.t ->
  diagnostics:Syntax_catalog.Lexing.t Dynarray.t ->
  (has_open_curly:bool -> input) ->
  Token.t array

val starts_definition : Source.t -> int -> bool
