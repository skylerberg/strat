let attempt source ~recovery =
  let diagnostics = Dynarray.create () in
  let scanner = Scanner.create source diagnostics in
  let tokens, open_at_end =
    Layout.lex_file ~source ~diagnostics ~recovery (fun () -> Scanner.lex_next scanner)
  in
  ( tokens,
    List.stable_sort
      (fun (left : Syntax_catalog.Lexing.t) (right : Syntax_catalog.Lexing.t) ->
        compare left.at.start right.at.start)
      (Dynarray.to_list diagnostics),
    open_at_end )

let scan source =
  match attempt source ~recovery:false with
  | tokens, diagnostics, false -> (tokens, diagnostics)
  | _, _, true ->
      let tokens, diagnostics, _ = attempt source ~recovery:true in
      (tokens, diagnostics)

let rec mark_inserted_closers (tokens : Token.t array) =
  Array.map
    (fun (token : Token.t) ->
      match token.kind with
      | Punctuation (Close _) when token.span.start = token.span.stop ->
          { token with is_inserted_closer = true }
      | String literal ->
          {
            token with
            kind =
              String
                {
                  literal with
                  rest =
                    Array.map
                      (fun ((interpolation : Token.interpolation), text) ->
                        ( { interpolation with tokens = mark_inserted_closers interpolation.tokens },
                          text ))
                      literal.rest;
                };
          }
      | _ -> token)
    tokens

let lex source =
  let tokens, diagnostics = scan source in
  (mark_inserted_closers tokens, diagnostics)
