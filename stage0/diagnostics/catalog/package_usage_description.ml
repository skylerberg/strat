let describe : Package_usage.t -> Nodes.description = function
  | Unused_definition { name; definition; kind; is_used_by_unused } ->
      let code, noun =
        match kind with
        | Constant -> (Diagnostic.Code.Unused_constant, "constant")
        | Function -> (Unused_function, "function")
      in
      {
        code = Usage code;
        severity = Warning;
        location = Build.at name;
        message =
          [
            Text
              (if is_used_by_unused then
                 Printf.sprintf "Only unused definitions use the %s `%s`. Delete it with them." noun
                   (Path.show definition)
               else
                 Printf.sprintf "Nothing in `%s` uses the %s `%s`. Delete it."
                   (Path.show_package (Path.locate_package definition))
                   noun (Path.show definition));
          ];
        notes = [];
      }
  | Unused_parameter { parameter; name; definition } ->
      {
        code = Usage Unused_parameter;
        severity = Warning;
        location = Build.at parameter;
        message =
          [
            Text
              (Printf.sprintf
                 "Nothing in `%s` uses the parameter `%s`. Remove it from the signature and from \
                  every call."
                 (Path.show definition) name);
          ];
        notes = [];
      }
