let render_c_file env program =
  Emit_c.render_file env Development
    ~resolve_position:(fun _ -> failwith "a development unit resolves no site")
    (List.map (fun (program_fragment, linkage) -> (program_fragment env, linkage)) program)

let () =
  Codegen_support.test "a function that returns a constant runs and exits with it" (fun () ->
      Codegen_support.expect_status 7
        [
          Codegen_support.entry []
            [ Codegen_support.block [] (Return (Some (Codegen_support.constant_int32 7))) ];
        ]);
  Codegen_support.test "a counted loop over blocks sums its range" (fun () ->
      Codegen_support.expect_status 55
        [
          Codegen_support.entry
            [
              Codegen_support.local ~name:"total" (Codegen_support.value Codegen_support.int32);
              Codegen_support.local ~name:"i" (Codegen_support.value Codegen_support.int32);
            ]
            [
              Codegen_support.block
                [
                  Assign (Codegen_support.at 0, Use (Codegen_support.constant_int32 0));
                  Assign (Codegen_support.at 1, Use (Codegen_support.constant_int32 1));
                ]
                (Goto 1);
              Codegen_support.block []
                (Branch
                   {
                     test = (Less_equal, Codegen_support.copy 1, Codegen_support.constant_int32 10);
                     yes = 2;
                     no = 3;
                   });
              Codegen_support.block
                [
                  Assign
                    ( Codegen_support.at 0,
                      Binary (Add, Codegen_support.copy 0, Codegen_support.copy 1) );
                  Assign
                    ( Codegen_support.at 1,
                      Binary (Add, Codegen_support.copy 1, Codegen_support.constant_int32 1) );
                ]
                (Goto 1);
              Codegen_support.block [] (Return (Some (Codegen_support.copy 0)));
            ];
        ]);
  let point = Codegen_support.named "Point" in
  let point_shape =
    ( "Point",
      Memory_layout.Record
        [
          Codegen_support.field "x" Codegen_support.int32;
          Codegen_support.field "y" Codegen_support.int32;
        ] )
  in
  Codegen_support.test "a record is built and its fields read" (fun () ->
      Codegen_support.expect_status ~extra:[ point_shape ] 5
        [
          Codegen_support.entry
            [
              Codegen_support.local (Codegen_support.value point);
              Codegen_support.local (Codegen_support.value Codegen_support.int32);
            ]
            [
              Codegen_support.block
                [
                  Assign
                    ( Codegen_support.at 0,
                      Build
                        {
                          ty = point;
                          variant = None;
                          fields =
                            [
                              ("x", Codegen_support.constant_int32 2);
                              ("y", Codegen_support.constant_int32 3);
                            ];
                        } );
                  Assign
                    ( Codegen_support.at 1,
                      Binary
                        ( Add,
                          Codegen_support.copy ~projections:[ Field "x" ] 0,
                          Codegen_support.copy ~projections:[ Field "y" ] 0 ) );
                ]
                (Return (Some (Codegen_support.copy 1)));
            ];
        ]);
  let shape = Codegen_support.named "Shape" in
  let shape_shape =
    ( "Shape",
      Memory_layout.Sum
        [
          Codegen_support.variant "Circle" [ Codegen_support.field "radius" Codegen_support.int32 ];
          Codegen_support.variant "Square"
            [
              Codegen_support.field "side" Codegen_support.int32;
              Codegen_support.field "corner" Codegen_support.int32;
            ];
          Codegen_support.variant "Empty" [];
        ] )
  in
  Codegen_support.test "a tagged sum is built and switched on, and its variant's fields read"
    (fun () ->
      Codegen_support.expect_status ~extra:[ shape_shape ] 9
        [
          Codegen_support.entry
            [ Codegen_support.local (Codegen_support.value shape) ]
            [
              Codegen_support.block
                [
                  Assign
                    ( Codegen_support.at 0,
                      Build
                        {
                          ty = shape;
                          variant = Some "Square";
                          fields =
                            [
                              ("side", Codegen_support.constant_int32 9);
                              ("corner", Codegen_support.constant_int32 1);
                            ];
                        } );
                ]
                (Switch_variant
                   {
                     place = Codegen_support.at 0;
                     cases = [ ("Circle", 1); ("Square", 2) ];
                     default = Some 3;
                   });
              Codegen_support.block [] (Return (Some (Codegen_support.constant_int32 1)));
              Codegen_support.block []
                (Return
                   (Some
                      (Codegen_support.copy
                         ~projections:[ Variant_field { variant = "Square"; field = "side" } ]
                         0)));
              Codegen_support.block [] (Return (Some (Codegen_support.constant_int32 3)));
            ];
        ]);
  let return_bool locals statements =
    Codegen_support.entry
      (locals @ [ Codegen_support.local (Codegen_support.value Codegen_support.int32) ])
      [
        Codegen_support.block
          (statements
          @ [
              Lowered.Assign
                ( Codegen_support.at (List.length locals),
                  Convert (Codegen_support.copy (List.length locals - 1), Integer Int32) );
            ])
          (Return (Some (Codegen_support.copy (List.length locals))));
      ]
  in
  Codegen_support.test "a niche-encoded None is told apart from Some" (fun () ->
      let maybe = Codegen_support.option Codegen_support.bool in
      Codegen_support.expect_status 1
        [
          return_bool
            [
              Codegen_support.local (Codegen_support.value maybe); Codegen_support.local (Raw Bool);
            ]
            [
              Assign (Codegen_support.at 0, Build { ty = maybe; variant = Some "None"; fields = [] });
              Assign (Codegen_support.at 1, Is_variant (Codegen_support.at 0, "None"));
            ];
        ]);
  Codegen_support.test "a niche-encoded Some is not None" (fun () ->
      let maybe = Codegen_support.option Codegen_support.bool in
      Codegen_support.expect_status 0
        [
          return_bool
            [
              Codegen_support.local (Codegen_support.value maybe); Codegen_support.local (Raw Bool);
            ]
            [
              Assign
                ( Codegen_support.at 0,
                  Build
                    {
                      ty = maybe;
                      variant = Some "Some";
                      fields = [ ("value", Constant (Bool false)) ];
                    } );
              Assign (Codegen_support.at 1, Is_variant (Codegen_support.at 0, "None"));
            ];
        ]);
  let tree = Codegen_support.named "Tree" in
  let tree_shape =
    ( "Tree",
      Memory_layout.Sum
        [
          Codegen_support.variant "Leaf" [];
          Codegen_support.variant ~indirect:true "Node"
            [
              Codegen_support.field "left" tree;
              Codegen_support.field "value" Codegen_support.int32;
              Codegen_support.field "right" tree;
            ];
        ] )
  in
  Codegen_support.test "an indirect variant is built in its block and read through it" (fun () ->
      let leaf = Lowered.Build { ty = tree; variant = Some "Leaf"; fields = [] } in
      Codegen_support.expect_status ~extra:[ tree_shape ] 42
        [
          Codegen_support.entry
            [
              Codegen_support.local (Codegen_support.value tree);
              Codegen_support.local (Codegen_support.value tree);
              Codegen_support.local (Codegen_support.value tree);
            ]
            [
              Codegen_support.block
                [
                  Assign (Codegen_support.at 0, leaf);
                  Assign (Codegen_support.at 1, leaf);
                  Assign
                    ( Codegen_support.at 2,
                      Build
                        {
                          ty = tree;
                          variant = Some "Node";
                          fields =
                            [
                              ("left", Move (Codegen_support.at 0));
                              ("value", Codegen_support.constant_int32 42);
                              ("right", Move (Codegen_support.at 1));
                            ];
                        } );
                ]
                (Switch_variant
                   { place = Codegen_support.at 2; cases = [ ("Node", 1) ]; default = Some 2 });
              Codegen_support.block []
                (Return
                   (Some
                      (Codegen_support.copy
                         ~projections:[ Variant_field { variant = "Node"; field = "value" } ]
                         2)));
              Codegen_support.block [] (Return (Some (Codegen_support.constant_int32 0)));
            ];
        ]);
  let bump =
    Codegen_support.define_function "bump"
      (Codegen_support.function_ ~parameters:[ 0 ]
         [
           Codegen_support.local ~name:"count"
             (Pointer { target = Codegen_support.value Codegen_support.int32; writable = true });
         ]
         [
           Codegen_support.block
             [
               Assign
                 ( Codegen_support.at ~projections:[ Deref ] 0,
                   Binary
                     ( Add,
                       Codegen_support.copy ~projections:[ Deref ] 0,
                       Codegen_support.constant_int32 1 ) );
             ]
             (Return None);
         ])
  in
  let bump_signature =
    [ Lowered.Pointer { target = Codegen_support.value Codegen_support.int32; writable = true } ]
  in
  Codegen_support.test "a mut parameter is a pointer the callee writes through" (fun () ->
      Codegen_support.expect_status 4
        [
          bump;
          Codegen_support.entry
            [ Codegen_support.local (Codegen_support.value Codegen_support.int32) ]
            [
              Codegen_support.block
                [
                  Assign (Codegen_support.at 0, Use (Codegen_support.constant_int32 3));
                  Codegen_support.call "bump" ~result:None ~parameters:bump_signature
                    [ Address { place = Codegen_support.at 0; writable = true } ]
                    None;
                ]
                (Return (Some (Codegen_support.copy 0)));
            ];
        ]);
  Codegen_support.test "a mut parameter is a restrict pointer in C" (fun () ->
      let c_file = render_c_file (Codegen_support.make_shape_env ()) [ (bump, External) ] in
      let expected = "void truss_test__bump(int32_t *restrict l0_count)" in
      if not (String.includes ~affix:expected c_file) then
        Codegen_support.fail "no %S in:\n%s" expected c_file);
  let callback =
    ({
       parameters = [ (Read, Codegen_support.int32) ];
       return_type = Codegen_support.int32;
       uses = [];
     }
      : Ground.function_type)
  in
  Codegen_support.test "a lambda reads a local of its caller through its environment" (fun () ->
      let environment =
        [
          ( "offset",
            Lowered.Pointer
              { target = Codegen_support.value Codegen_support.int32; writable = false } );
        ]
      in
      let lambda =
        Codegen_support.function_ ~parameters:[ 0; 1; 4 ]
          ~result:(Codegen_support.value Codegen_support.int32)
          ~environment
          [
            Codegen_support.local ~name:"environment" (Raw (Nullable_pointer Opaque));
            Codegen_support.local ~name:"argument" (Codegen_support.value Codegen_support.int32);
            Codegen_support.local (Pointer { target = Environment 0; writable = false });
            Codegen_support.local (Codegen_support.value Codegen_support.int32);
            Codegen_support.local ~name:"capabilities" Convention.capabilities;
          ]
          [
            Codegen_support.block
              [
                Assign (Codegen_support.at 2, Use (Codegen_support.copy 0));
                Assign
                  ( Codegen_support.at 3,
                    Binary
                      ( Add,
                        Codegen_support.copy 1,
                        Copy (Codegen_support.at ~projections:[ Deref; Field "offset"; Deref ] 2) )
                  );
              ]
              (Return (Some (Codegen_support.copy 3)));
          ]
      in
      let signature =
        Convention.make_function_value_signature (Codegen_support.make_shape_env ()) callback
      in
      Codegen_support.expect_status 6
        [
          Codegen_support.entry ~nested:[ lambda ]
            [
              Codegen_support.local ~name:"offset" (Codegen_support.value Codegen_support.int32);
              Codegen_support.local (Environment 0);
              Codegen_support.local (Codegen_support.value (Function callback));
              Codegen_support.local (Codegen_support.value Codegen_support.int32);
            ]
            [
              Codegen_support.block
                [
                  Assign (Codegen_support.at 0, Use (Codegen_support.constant_int32 5));
                  Assign
                    ( Codegen_support.at ~projections:[ Field "offset" ] 1,
                      Use (Address { place = Codegen_support.at 0; writable = false }) );
                  Assign
                    ( Codegen_support.at 2,
                      Function_value
                        {
                          code = Nested 0;
                          environment =
                            Some (Address { place = Codegen_support.at 1; writable = false });
                        } );
                  Call
                    {
                      target =
                        Indirect
                          {
                            code =
                              Copy
                                (Builtin_records.Function_value.project_code (Codegen_support.at 2));
                            environment =
                              Copy
                                (Builtin_records.Function_value.project_environment
                                   (Codegen_support.at 2));
                            signature;
                          };
                      arguments = [ Codegen_support.constant_int32 1; Constant Null ];
                      result = Returned (Codegen_support.at 3);
                    };
                ]
                (Return (Some (Codegen_support.copy 3)));
            ];
        ]);
  Codegen_support.test "an overflowing add reports the overflow" (fun () ->
      Codegen_support.expect_status 1
        [
          return_bool
            [
              Codegen_support.local (Codegen_support.value Codegen_support.int32);
              Codegen_support.local (Raw Bool);
            ]
            [
              Call
                {
                  target = Intrinsic Add_overflow;
                  arguments =
                    [
                      Lowered.Constant (Integer (Int32, Z.of_string "2147483647"));
                      Codegen_support.constant_int32 1;
                      Address { place = Codegen_support.at 0; writable = true };
                    ];
                  result = Returned (Codegen_support.at 1);
                };
            ];
        ]);
  Codegen_support.test "a panic writes its message and position and exits with 101" (fun () ->
      let status, _, errors =
        Codegen_support.run_program
          [
            Codegen_support.entry []
              [
                Codegen_support.block []
                  (Fail
                     {
                       failure = Panic;
                       message = Constant (Bytes "boom");
                       length = Constant (Integer (UInt64, Z.of_int 4));
                       site = { definition = Codegen_support.definition "entry"; offset = 4 };
                       reported = None;
                       trace = None;
                     });
              ];
          ]
      in
      Codegen_support.expect_int ~expected:101 status;
      Codegen_support.expect_string ~expected:"panic: boom\n  at test.truss:1:5\n" errors);
  Codegen_support.test
    "a failing obligation check stops a development program and does nothing in a release program"
    (fun () ->
      let message = "index out of bounds" in
      let run profile =
        Codegen_support.run_program ~profile
          [
            Codegen_support.entry
              [ Codegen_support.local (Codegen_support.value Codegen_support.int32) ]
              [
                Codegen_support.block
                  [
                    Assign (Codegen_support.at 0, Use (Codegen_support.constant_int32 3));
                    Check_obligation
                      {
                        violation = (Equal, Codegen_support.copy 0, Codegen_support.constant_int32 3);
                        message;
                        site = { definition = Codegen_support.definition "entry"; offset = 4 };
                        reported = None;
                        trace = None;
                      };
                  ]
                  (Return (Some (Codegen_support.constant_int32 7)));
              ];
          ]
      in
      let status, _, errors = run Development in
      Codegen_support.expect_int ~expected:101 status;
      Codegen_support.expect_string ~expected:"panic: index out of bounds\n  at test.truss:1:5\n"
        errors;
      let status, _, errors = run Release in
      Codegen_support.expect_int ~expected:7 status;
      Codegen_support.expect_string ~expected:"" errors);
  Codegen_support.test "a copy of a callee is a static inline function, declared before its caller"
    (fun () ->
      let callee =
        Codegen_support.define_function "callee"
          (Codegen_support.function_ ~parameters:[ 0 ]
             ~result:(Codegen_support.value Codegen_support.int32)
             [ Codegen_support.local (Codegen_support.value Codegen_support.int32) ]
             [ Codegen_support.block [] (Return (Some (Codegen_support.copy 0))) ])
      in
      let caller =
        Codegen_support.entry
          [ Codegen_support.local (Codegen_support.value Codegen_support.int32) ]
          [
            Codegen_support.block
              [
                Codegen_support.call "callee"
                  ~parameters:[ Codegen_support.value Codegen_support.int32 ]
                  [ Codegen_support.constant_int32 7 ]
                  (Some (Codegen_support.at 0));
              ]
              (Return (Some (Codegen_support.copy 0)));
          ]
      in
      let c_file =
        render_c_file (Codegen_support.make_shape_env ()) [ (caller, External); (callee, Internal) ]
      in
      let copy = "static inline int32_t truss_test__callee(int32_t l0) {" in
      if not (String.includes ~affix:copy c_file) then
        Codegen_support.fail "no %S in:\n%s" copy c_file;
      if String.includes ~affix:"\nint32_t truss_test__callee(int32_t);" c_file then
        Codegen_support.fail "the callee is also declared as another file's:\n%s" c_file);
  Codegen_support.test "the C checks each type's size and alignment against its layout" (fun () ->
      let pair_shape =
        ( "Pair",
          Memory_layout.Record
            [
              Codegen_support.field "first" Codegen_support.int32;
              Codegen_support.field "second" Codegen_support.int64;
            ] )
      in
      let holder =
        Codegen_support.define_function "holder"
          (Codegen_support.function_
             [ Codegen_support.local (Codegen_support.value Codegen_support.pair) ]
             [
               Codegen_support.block
                 [
                   Assign
                     ( Codegen_support.at 0,
                       Build
                         {
                           ty = Codegen_support.pair;
                           variant = None;
                           fields =
                             [
                               ("first", Codegen_support.constant_int32 1);
                               ("second", Constant (Integer (Int64, Z.of_int 2)));
                             ];
                         } );
                 ]
                 (Return None);
             ])
      in
      let c_file =
        render_c_file
          (Codegen_support.make_shape_env ~extra:[ pair_shape ] ())
          [ (holder, External) ]
      in
      let pair_name =
        Emit_c.For_testing.render_name
          ~item:(Codegen_support.code_item "holder")
          (Type_name (Type Codegen_support.pair))
      in
      let expected =
        Printf.sprintf "_Static_assert(sizeof(%s) == 16 && _Alignof(%s) == 8, \"layout\");"
          pair_name pair_name
      in
      if (not (String.starts_with ~prefix:"truss__T_" pair_name)) || String.length pair_name <> 29
      then Codegen_support.fail "expected short hashed type name, got %S" pair_name;
      if not (String.includes ~affix:expected c_file) then
        Codegen_support.fail "no %S in:\n%s" expected c_file;
      let env = Codegen_support.make_shape_env ~extra:[ pair_shape ] () in
      let fragment = holder env in
      let header = Emit_c.render_types_header env Development [ fragment ] in
      let shared_unit =
        Emit_c.render_file ~shared_types:true env Development
          ~resolve_position:(fun _ -> failwith "a development unit resolves no site")
          [ (fragment, External) ]
      in
      let pair_struct = Printf.sprintf "struct %s {" pair_name in
      if not (String.includes ~affix:pair_struct header) then
        Codegen_support.fail "shared header lacks Pair struct:\n%s" header;
      if String.includes ~affix:pair_struct shared_unit then
        Codegen_support.fail "batch unit repeated Pair struct:\n%s" shared_unit;
      if String.includes ~affix:"truss_runtime_panic" shared_unit then
        Codegen_support.fail "batch unit repeated runtime declarations:\n%s" shared_unit);
  Codegen_support.test "byte constants emit inline C string literals with no static array"
    (fun () ->
      let printer =
        Codegen_support.define_function "printer"
          (Codegen_support.function_ []
             [
               Codegen_support.block
                 [
                   Echo
                     {
                       text = Constant (Bytes "index out of bounds");
                       length = Lowered.make_uint64_constant 19;
                       site = { definition = Codegen_support.definition "printer"; offset = 0 };
                     };
                 ]
                 (Return None);
             ])
      in
      let c_file = render_c_file (Codegen_support.make_shape_env ()) [ (printer, External) ] in
      if not (String.includes ~affix:"((void *)\"index out of bounds\")" c_file) then
        Codegen_support.fail "expected inline string literal in:\n%s" c_file;
      if String.includes ~affix:"static const uint8_t" c_file then
        Codegen_support.fail "unexpected static byte array in:\n%s" c_file);
  Codegen_support.test "emitting the same program twice gives the same C" (fun () ->
      let program = [ (bump, Emit_c.External) ] in
      Codegen_support.expect_string
        ~expected:(render_c_file (Codegen_support.make_shape_env ()) program)
        (render_c_file (Codegen_support.make_shape_env ()) program));
  Codegen_support.test "the C has the blocks the entry reaches and the locals their code names"
    (fun () ->
      let entry =
        Codegen_support.define_function "entry"
          (Codegen_support.function_
             ~result:(Codegen_support.value Codegen_support.int32)
             [
               Codegen_support.local ~name:"unused" (Codegen_support.value Codegen_support.int32);
               Codegen_support.local ~name:"late" (Codegen_support.value Codegen_support.int32);
               Codegen_support.local ~name:"early" (Codegen_support.value Codegen_support.int32);
               Codegen_support.local ~name:"dead" (Codegen_support.value Codegen_support.int32);
             ]
             [
               Codegen_support.block
                 [ Assign (Codegen_support.at 2, Use (Codegen_support.constant_int32 1)) ]
                 (Goto 2);
               Codegen_support.block [] (Return (Some (Codegen_support.copy 1)));
               Codegen_support.block
                 [ Assign (Codegen_support.at 1, Use (Codegen_support.copy 2)) ]
                 (Goto 1);
               Codegen_support.block
                 [ Assign (Codegen_support.at 3, Use (Codegen_support.copy 2)) ]
                 (Goto 1);
             ])
      in
      let c_file = render_c_file (Codegen_support.make_shape_env ()) [ (entry, External) ] in
      List.iter
        (fun name ->
          if not (String.includes ~affix:name c_file) then
            Codegen_support.fail "no %s in:\n%s" name c_file)
        [ "l1_late"; "l2_early" ];
      List.iter
        (fun name ->
          if String.includes ~affix:name c_file then Codegen_support.fail "%s in:\n%s" name c_file)
        [ "l0_unused"; "l3_dead"; "b3:" ]);
  ()

let () =
  Codegen_support.test "a symbol names the path and the type arguments" (fun () ->
      let item =
        Lowered.Item.Code
          {
            path = Method { owner = Well_known.make_path List; name = "each" };
            instantiation =
              { Ground.no_instantiation with type_arguments = [ Type Codegen_support.int64 ] };
            assumed = [];
          }
      in
      Codegen_support.expect_string
        ~expected:"truss_standard__list__List_Method_each_Of_standard__intrinsic__Int64_End_"
        (Emit_c.make_symbol item));
  let render_function_symbol ?(name = "length") package modules =
    Emit_c.make_symbol
      (Lowered.Item.Code
         {
           path = Top { module_ = Path.make_module ~package modules; name };
           instantiation = Ground.no_instantiation;
           assumed = [];
         })
  in
  let expect_distinct ~reason left right =
    if left = right then Codegen_support.fail "%s give one symbol, %s" reason left
  in
  Codegen_support.test "a symbol marks the parts of a package's name apart from its modules"
    (fun () ->
      Codegen_support.expect_string ~expected:"truss_acme_Dot_graphics_Dot_geometry__vector__length"
        (render_function_symbol [ "acme"; "graphics"; "geometry" ] [ "vector" ]);
      expect_distinct ~reason:"a package of two parts and a package of one with a module"
        (render_function_symbol [ "acme"; "geometry" ] [ "vector" ])
        (render_function_symbol [ "acme" ] [ "geometry"; "vector" ]));
  let example_package : Path.package = [ "example" ] in
  Codegen_support.test "a symbol escapes a module name that is not a C identifier" (fun () ->
      let symbol = render_function_symbol ~name:"twice" example_package [ "my-dir" ] in
      Codegen_support.expect_string ~expected:"truss_example__my_X2ddir__twice" symbol;
      if
        not
          (String.for_all
             (function 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_' -> true | _ -> false)
             symbol)
      then Codegen_support.fail "%s is not a C identifier" symbol);
  Codegen_support.test "a module named with two underscores is apart from two modules" (fun () ->
      expect_distinct ~reason:"the modules `a.b` and `a__b`"
        (render_function_symbol ~name:"value" example_package [ "a"; "b" ])
        (render_function_symbol ~name:"value" example_package [ "a__b" ]));
  Codegen_support.test "the parts of an item are apart from every function's symbol" (fun () ->
      let greet = Codegen_support.code_item "greet" in
      List.iter
        (fun (part, function_name) ->
          expect_distinct
            ~reason:(Printf.sprintf "a part of `greet` and the function `%s`" function_name)
            (Emit_c.For_testing.render_name ~item:greet part)
            (Emit_c.make_symbol (Codegen_support.code_item function_name)))
        [
          (Static 0, "greet_static_0");
          (Nested_function 0, "greet_Nested_0");
          (Nested_body 0, "greet_Nested_0_body");
          (Type_name (Environment (greet, 0)), "greet_Environment_0");
        ]);
  Codegen_support.test "a type's name is apart from the symbol of a function of its path" (fun () ->
      expect_distinct ~reason:"the type `greet` and the function `greet`"
        (Emit_c.For_testing.render_name
           ~item:(Codegen_support.code_item "entry")
           (Type_name (Type (Codegen_support.named "greet"))))
        (Emit_c.make_symbol (Codegen_support.code_item "greet")));
  Codegen_support.test "a nested list of type arguments closes before the next argument" (fun () ->
      let render_type ty =
        Emit_c.For_testing.render_name
          ~item:(Codegen_support.code_item "entry")
          (Type_name (Type ty))
      in
      let first = Ground.Type Codegen_support.int32
      and second = Ground.Type Codegen_support.int64 in
      expect_distinct ~reason:"`List[Pair[Int32], Int64]` and `List[Pair[Int32, Int64]]`"
        (render_type
           (Codegen_support.named "List"
              ~arguments:[ Type (Codegen_support.named "Pair" ~arguments:[ first ]); second ]))
        (render_type
           (Codegen_support.named "List"
              ~arguments:[ Type (Codegen_support.named "Pair" ~arguments:[ first; second ]) ])));
  Codegen_support.test "an associated type's name is apart from its argument" (fun () ->
      let render_impl (name, package) =
        let argument : Path.argument =
          Named
            {
              path = Top { module_ = Path.make_root_module package; name = "c" };
              arguments = [];
              associated = [];
            }
        in
        Emit_c.make_symbol
          (Lowered.Item.make_code
             (Impl
                {
                  module_ = Codegen_support.example;
                  trait =
                    {
                      path = Codegen_support.definition "Shown";
                      arguments = [];
                      associated = [ (name, argument) ];
                    };
                  for_type = Codegen_support.definition "Box";
                })
             Ground.no_instantiation)
      in
      expect_distinct ~reason:"`a = b.c` and `ab = c` of an impl's trait"
        (render_impl ("a", [ "b" ]))
        (render_impl ("ab", [ "" ])));
  Codegen_support.test "a long symbol keeps its start and ends with a hash" (fun () ->
      let make_long_symbol name =
        Emit_c.make_symbol (Codegen_support.code_item (String.make 300 name))
      in
      let left = make_long_symbol 'a' and right = make_long_symbol 'b' in
      Codegen_support.expect_int ~expected:(180 + 6 + 32) (String.length left);
      if left = right then Codegen_support.fail "two long names give one symbol")

let intrinsic_types : Lowering.For_testing.Intrinsics.types =
  { uint64 = Codegen_support.uint64; string = Codegen_support.named "String" }

let build_entry build_body : Codegen_support.program_fragment =
 fun env ->
  let builder = Emit_c.Ir_builder.create env ~item:(Codegen_support.code_item "entry") in
  Emit_c.Ir_builder.start builder (Emit_c.Ir_builder.allocate_block builder);
  let result = build_body builder in
  Emit_c.Ir_builder.finish builder (Return (Some (Copy (Lowered.make_local_place result))));
  Emit_c.Ir_builder.build builder
    { parameters = []; result = Some (Codegen_support.value Codegen_support.int32); returns = true }

let operate builder ?destination ?(type_arguments = [ Codegen_support.int32 ]) ?value_arguments
    operation arguments =
  Lowering.For_testing.Intrinsics.lower ?value_arguments
    (Codegen_support.make_shape_env ())
    builder intrinsic_types operation ~type_arguments arguments ~destination
    ~site:{ definition = Codegen_support.definition "entry"; offset = 0 }
    ~trace:None

let () =
  Codegen_support.test
    "storage with room is pushed onto, and inserts, removes, swaps, and pops in place" (fun () ->
      let storage_ty = Storage.make_storage_type Codegen_support.int32 in
      Codegen_support.expect_status 171
        [
          build_entry (fun builder ->
              let storage =
                Emit_c.Ir_builder.allocate_local builder ~name:"storage"
                  (Codegen_support.value storage_ty)
              in
              let popped =
                Emit_c.Ir_builder.allocate_local builder
                  (Codegen_support.value Codegen_support.int32)
              in
              let sum =
                Emit_c.Ir_builder.allocate_local builder
                  (Codegen_support.value Codegen_support.int32)
              in
              ignore
                (operate builder
                   ~destination:(Lowered.make_local_place storage)
                   (Buffer Storage_empty) []);
              ignore
                (operate builder (Buffer Storage_set_capacity)
                   [
                     Place (Lowered.make_local_place storage);
                     Value (Lowered.make_uint64_constant 2);
                   ]);
              ignore
                (operate builder (Buffer Storage_set_capacity)
                   [
                     Place (Lowered.make_local_place storage);
                     Value (Lowered.make_uint64_constant 8);
                   ]);
              List.iter
                (fun count ->
                  ignore
                    (operate builder (Buffer Storage_push)
                       [
                         Place (Lowered.make_local_place storage);
                         Value (Codegen_support.constant_int32 count);
                       ]))
                [ 1; 2; 3; 4; 5 ];
              ignore
                (operate builder (Buffer Storage_insert)
                   [
                     Place (Lowered.make_local_place storage);
                     Value (Lowered.make_uint64_constant 0);
                     Value (Codegen_support.constant_int32 0);
                   ]);
              ignore
                (operate builder ~destination:(Lowered.make_local_place popped)
                   (Buffer Storage_remove)
                   [
                     Place (Lowered.make_local_place storage);
                     Value (Lowered.make_uint64_constant 2);
                   ]);
              ignore
                (operate builder (Buffer Storage_swap)
                   [
                     Place (Lowered.make_local_place storage);
                     Value (Lowered.make_uint64_constant 0);
                     Value (Lowered.make_uint64_constant 4);
                   ]);
              ignore
                (operate builder ~destination:(Lowered.make_local_place popped) (Buffer Storage_pop)
                   [ Place (Lowered.make_local_place storage) ]);
              let make_element index weight =
                let element =
                  Lowered.make_local_place
                    (Emit_c.Ir_builder.allocate_local builder
                       (Codegen_support.value Codegen_support.int32))
                in
                operate builder ~destination:element (Buffer Storage_at)
                  [
                    Place (Lowered.make_local_place storage);
                    Value (Lowered.make_uint64_constant index);
                  ];
                Lowered.Binary (Multiply, Copy element, Codegen_support.constant_int32 weight)
              in
              Emit_c.Ir_builder.emit builder
                (Assign (Lowered.make_local_place sum, Use (Codegen_support.constant_int32 0)));
              List.iter
                (fun (index, weight) ->
                  let term =
                    Emit_c.Ir_builder.allocate_local builder
                      (Codegen_support.value Codegen_support.int32)
                  in
                  Emit_c.Ir_builder.emit builder
                    (Assign (Lowered.make_local_place term, make_element index weight));
                  Emit_c.Ir_builder.emit builder
                    (Assign
                       ( Lowered.make_local_place sum,
                         Binary
                           ( Add,
                             Copy (Lowered.make_local_place sum),
                             Copy (Lowered.make_local_place term) ) )))
                [ (0, 1); (1, 3); (2, 5); (3, 7) ];
              let length =
                Emit_c.Ir_builder.allocate_local builder
                  (Codegen_support.value Codegen_support.uint64)
              in
              ignore
                (operate builder ~destination:(Lowered.make_local_place length)
                   (Buffer Storage_length)
                   [ Place (Lowered.make_local_place storage) ]);
              let length32 =
                Emit_c.Ir_builder.allocate_local builder
                  (Codegen_support.value Codegen_support.int32)
              in
              Emit_c.Ir_builder.emit builder
                (Assign
                   ( Lowered.make_local_place length32,
                     Convert (Copy (Lowered.make_local_place length), Integer Int32) ));
              Emit_c.Ir_builder.emit builder
                (Assign
                   ( Lowered.make_local_place length32,
                     Binary
                       ( Multiply,
                         Copy (Lowered.make_local_place length32),
                         Codegen_support.constant_int32 30 ) ));
              Emit_c.Ir_builder.emit builder
                (Assign
                   ( Lowered.make_local_place sum,
                     Binary
                       ( Add,
                         Copy (Lowered.make_local_place sum),
                         Copy (Lowered.make_local_place length32) ) ));
              Emit_c.Ir_builder.emit builder
                (Assign
                   ( Lowered.make_local_place sum,
                     Binary
                       ( Add,
                         Copy (Lowered.make_local_place sum),
                         Copy (Lowered.make_local_place popped) ) ));
              sum);
        ]);
  Codegen_support.test "an array's elements are moved into new storage, in order" (fun () ->
      let storage_ty = Storage.make_storage_type Codegen_support.int32 in
      let array_ty =
        Ground.make_builtin Array ~arguments:[ Type Codegen_support.int32; Value (Z.of_int 3) ]
      in
      Codegen_support.expect_status 165
        [
          build_entry (fun builder ->
              let array =
                Emit_c.Ir_builder.allocate_local builder ~name:"array"
                  (Codegen_support.value array_ty)
              in
              List.iteri
                (fun index count ->
                  Emit_c.Ir_builder.emit builder
                    (Assign
                       ( Lowered.project (Lowered.make_local_place array)
                           (Index (Lowered.make_uint64_constant index)),
                         Use (Codegen_support.constant_int32 count) )))
                [ 4; 5; 6 ];
              let storage =
                Emit_c.Ir_builder.allocate_local builder ~name:"storage"
                  (Codegen_support.value storage_ty)
              in
              ignore
                (operate builder
                   ~destination:(Lowered.make_local_place storage)
                   ~value_arguments:[ Z.of_int 3 ]
                   (Buffer Storage_from_array)
                   [ Value (Copy (Lowered.make_local_place array)) ]);
              let last =
                Emit_c.Ir_builder.allocate_local builder
                  (Codegen_support.value Codegen_support.int32)
              and middle =
                Emit_c.Ir_builder.allocate_local builder
                  (Codegen_support.value Codegen_support.int32)
              in
              ignore
                (operate builder ~destination:(Lowered.make_local_place last) (Buffer Storage_pop)
                   [ Place (Lowered.make_local_place storage) ]);
              ignore
                (operate builder ~destination:(Lowered.make_local_place middle) (Buffer Storage_pop)
                   [ Place (Lowered.make_local_place storage) ]);
              let length =
                Emit_c.Ir_builder.allocate_local builder
                  (Codegen_support.value Codegen_support.uint64)
              in
              ignore
                (operate builder ~destination:(Lowered.make_local_place length)
                   (Buffer Storage_length)
                   [ Place (Lowered.make_local_place storage) ]);
              let status =
                Emit_c.Ir_builder.allocate_local builder
                  (Codegen_support.value Codegen_support.int32)
              in
              Emit_c.Ir_builder.emit builder
                (Assign
                   ( Lowered.make_local_place status,
                     Convert (Copy (Lowered.make_local_place length), Integer Int32) ));
              Emit_c.Ir_builder.emit builder
                (Assign
                   ( Lowered.make_local_place status,
                     Binary
                       ( Multiply,
                         Copy (Lowered.make_local_place status),
                         Codegen_support.constant_int32 100 ) ));
              Emit_c.Ir_builder.emit builder
                (Assign
                   ( Lowered.make_local_place last,
                     Binary
                       ( Multiply,
                         Copy (Lowered.make_local_place last),
                         Codegen_support.constant_int32 10 ) ));
              Emit_c.Ir_builder.emit builder
                (Assign
                   ( Lowered.make_local_place status,
                     Binary
                       ( Add,
                         Copy (Lowered.make_local_place status),
                         Copy (Lowered.make_local_place last) ) ));
              Emit_c.Ir_builder.emit builder
                (Assign
                   ( Lowered.make_local_place status,
                     Binary
                       ( Add,
                         Copy (Lowered.make_local_place status),
                         Copy (Lowered.make_local_place middle) ) ));
              status);
        ]);
  Codegen_support.test
    "an array made of a storage has its elements, and the storage's buffer is freed" (fun () ->
      let storage_ty = Storage.make_storage_type Codegen_support.int32 in
      let array_ty =
        Ground.make_builtin Array ~arguments:[ Type Codegen_support.int32; Value (Z.of_int 3) ]
      in
      let operate builder ?destination operation arguments =
        Lowering.For_testing.Intrinsics.lower
          ~value_arguments:[ Z.of_int 3 ]
          (Codegen_support.make_shape_env ())
          builder intrinsic_types operation ~type_arguments:[ Codegen_support.int32 ] arguments
          ~destination
          ~site:{ definition = Codegen_support.definition "entry"; offset = 0 }
          ~trace:None
      in
      let make_program_with pushed =
        [
          build_entry (fun builder ->
              let storage =
                Emit_c.Ir_builder.allocate_local builder (Codegen_support.value storage_ty)
              in
              ignore
                (operate builder
                   ~destination:(Lowered.make_local_place storage)
                   (Buffer Storage_with_capacity)
                   [ Value (Lowered.make_uint64_constant 3) ]);
              List.iter
                (fun count ->
                  ignore
                    (operate builder (Buffer Storage_push)
                       [
                         Place (Lowered.make_local_place storage);
                         Value (Codegen_support.constant_int32 count);
                       ]))
                pushed;
              let array =
                Emit_c.Ir_builder.allocate_local builder ~name:"array"
                  (Codegen_support.value array_ty)
              in
              ignore
                (operate builder ~destination:(Lowered.make_local_place array)
                   (Buffer Array_from_storage)
                   [ Place (Lowered.make_local_place storage) ]);
              let status =
                Emit_c.Ir_builder.allocate_local builder
                  (Codegen_support.value Codegen_support.int32)
              in
              Emit_c.Ir_builder.emit builder
                (Assign
                   ( Lowered.make_local_place status,
                     Use
                       (Copy
                          (Lowered.project (Lowered.make_local_place array)
                             (Index (Lowered.make_uint64_constant 0)))) ));
              Emit_c.Ir_builder.emit builder
                (Assign
                   ( Lowered.make_local_place status,
                     Binary
                       ( Add,
                         Copy (Lowered.make_local_place status),
                         Copy
                           (Lowered.project (Lowered.make_local_place array)
                              (Index (Lowered.make_uint64_constant 2))) ) ));
              status);
        ]
      in
      Codegen_support.expect_status 46 (make_program_with [ 40; 5; 6 ]);
      Codegen_support.expect_status 101 (make_program_with [ 40; 5 ]));
  Codegen_support.test "a storage is shortened in place and keeps its room" (fun () ->
      let storage_ty = Storage.make_storage_type Codegen_support.uint8 in
      let operate_checked builder ?destination operation arguments =
        Lowering.For_testing.Intrinsics.lower
          (Codegen_support.make_shape_env ())
          builder intrinsic_types operation ~type_arguments:[ Codegen_support.uint8 ] arguments
          ~destination
          ~site:{ definition = Codegen_support.definition "entry"; offset = 0 }
          ~trace:None
      in
      let make_shortened ~to_ =
        [
          build_entry (fun builder ->
              let storage =
                Emit_c.Ir_builder.allocate_local builder (Codegen_support.value storage_ty)
              in
              ignore
                (operate_checked builder
                   ~destination:(Lowered.make_local_place storage)
                   (Buffer Storage_with_capacity)
                   [ Value (Lowered.make_uint64_constant 8) ]);
              String.iter
                (fun byte ->
                  ignore
                    (operate_checked builder (Buffer Storage_push)
                       [
                         Place (Lowered.make_local_place storage);
                         Value (Constant (Integer (UInt8, Z.of_int (Char.code byte))));
                       ]))
                "abcde";
              ignore
                (operate_checked builder (Buffer Storage_shorten)
                   [
                     Place (Lowered.make_local_place storage);
                     Value (Lowered.make_uint64_constant to_);
                   ]);
              let status =
                Emit_c.Ir_builder.allocate_local builder
                  (Codegen_support.value Codegen_support.int32)
              in
              let read_part place =
                let read =
                  Emit_c.Ir_builder.allocate_local builder
                    (Codegen_support.value Codegen_support.int32)
                in
                Emit_c.Ir_builder.emit builder
                  (Assign (Lowered.make_local_place read, Convert (Copy place, Integer Int32)));
                Emit_c.Ir_builder.emit builder
                  (Assign
                     ( Lowered.make_local_place status,
                       Binary
                         ( Add,
                           Copy (Lowered.make_local_place status),
                           Copy (Lowered.make_local_place read) ) ))
              in
              Emit_c.Ir_builder.emit builder
                (Assign (Lowered.make_local_place status, Use (Codegen_support.constant_int32 0)));
              read_part (Storage.project_length (Lowered.make_local_place storage));
              read_part (Storage.project_capacity (Lowered.make_local_place storage));
              read_part
                (Storage.index_element
                   (Lowered.make_local_place storage)
                   (Lowered.make_uint64_constant (to_ - 1)));
              status);
        ]
      in
      Codegen_support.expect_status (2 + 8 + Char.code 'b') (make_shortened ~to_:2);
      Codegen_support.expect_status 101 (make_shortened ~to_:6);
      match (Intrinsic_signatures.make_signature (Buffer Storage_shorten)).generics with
      | [ { kind = Type_generic [ { trait = Top { name = "Plain"; _ }; _ } ]; _ } ] -> ()
      | _ -> Codegen_support.fail "storage_shorten takes elements that are not known to be Plain");
  Codegen_support.test
    "a checked build stops a storage or view operation whose precondition does not hold" (fun () ->
      let storage_ty = Storage.make_storage_type Codegen_support.uint8 in
      let view_ty = Storage.make_storage_type Codegen_support.uint8 in
      let operate_checked builder ?destination operation arguments =
        ignore
          (Lowering.For_testing.Intrinsics.lower
             (Codegen_support.make_shape_env ())
             builder intrinsic_types operation ~type_arguments:[ Codegen_support.uint8 ] arguments
             ~destination
             ~site:{ definition = Codegen_support.definition "entry"; offset = 0 }
             ~trace:None)
      in
      let byte : Lowered.operand = Constant (Integer (UInt8, Z.of_int 1)) in
      let expect_stop saying run_operation =
        let status, _, errors =
          Codegen_support.run_program
            [
              build_entry (fun builder ->
                  let storage =
                    Emit_c.Ir_builder.allocate_local builder (Codegen_support.value storage_ty)
                  in
                  operate_checked builder
                    ~destination:(Lowered.make_local_place storage)
                    (Buffer Storage_with_capacity)
                    [ Value (Lowered.make_uint64_constant 3) ];
                  List.iter
                    (fun _ ->
                      operate_checked builder (Buffer Storage_push)
                        [ Place (Lowered.make_local_place storage); Value byte ])
                    [ 'a'; 'b'; 'c' ];
                  let view =
                    Emit_c.Ir_builder.allocate_local builder ~name:"view"
                      (Codegen_support.value view_ty)
                  in
                  Emit_c.Ir_builder.emit builder
                    (Assign
                       (Lowered.make_local_place view, Use (Copy (Lowered.make_local_place storage))));
                  run_operation builder ~storage ~view;
                  let status =
                    Emit_c.Ir_builder.allocate_local builder
                      (Codegen_support.value Codegen_support.int32)
                  in
                  Emit_c.Ir_builder.emit builder
                    (Assign (Lowered.make_local_place status, Use (Codegen_support.constant_int32 0)));
                  status);
            ]
        in
        if status <> 101 || not (String.includes ~affix:saying errors) then
          Codegen_support.fail "expected a panic saying %S, got status %d (%s)" saying status errors
      in
      let index = "index out of bounds" and range = "range out of bounds" in
      expect_stop "an element pushed to a storage that has no room" (fun builder ~storage ~view:_ ->
          operate_checked builder (Buffer Storage_push)
            [ Place (Lowered.make_local_place storage); Value byte ]);
      expect_stop "an element inserted into a storage that has no room"
        (fun builder ~storage ~view:_ ->
          operate_checked builder (Buffer Storage_insert)
            [
              Place (Lowered.make_local_place storage);
              Value (Lowered.make_uint64_constant 1);
              Value byte;
            ]);
      expect_stop index (fun builder ~storage ~view:_ ->
          operate_checked builder (Buffer Storage_insert)
            [
              Place (Lowered.make_local_place storage);
              Value (Lowered.make_uint64_constant 9);
              Value byte;
            ]);
      expect_stop "a storage lengthened to more than its capacity" (fun builder ~storage ~view:_ ->
          operate_checked builder (Buffer Storage_lengthen)
            [ Place (Lowered.make_local_place storage); Value (Lowered.make_uint64_constant 1) ]);
      expect_stop "a storage's capacity set to less than its length"
        (fun builder ~storage ~view:_ ->
          operate_checked builder (Buffer Storage_set_capacity)
            [ Place (Lowered.make_local_place storage); Value (Lowered.make_uint64_constant 2) ]);
      expect_stop index (fun builder ~storage ~view:_ ->
          let removed =
            Emit_c.Ir_builder.allocate_local builder (Codegen_support.value Codegen_support.uint8)
          in
          operate_checked builder
            ~destination:(Lowered.make_local_place removed)
            (Buffer Storage_remove)
            [ Place (Lowered.make_local_place storage); Value (Lowered.make_uint64_constant 3) ]);
      expect_stop index (fun builder ~storage ~view:_ ->
          operate_checked builder (Buffer Storage_swap)
            [
              Place (Lowered.make_local_place storage);
              Value (Lowered.make_uint64_constant 0);
              Value (Lowered.make_uint64_constant 3);
            ]);
      expect_stop index (fun builder ~storage ~view:_ ->
          operate_checked builder (Buffer Storage_at)
            [ Place (Lowered.make_local_place storage); Value (Lowered.make_uint64_constant 3) ]);
      expect_stop index (fun builder ~storage:_ ~view ->
          operate_checked builder (Buffer Storage_at)
            [ Place (Lowered.make_local_place view); Value (Lowered.make_uint64_constant 3) ]);
      expect_stop index (fun builder ~storage:_ ~view ->
          operate_checked builder (Buffer Storage_swap)
            [
              Place (Lowered.make_local_place view);
              Value (Lowered.make_uint64_constant 3);
              Value (Lowered.make_uint64_constant 0);
            ]);
      expect_stop range (fun builder ~storage:_ ~view ->
          let part = Emit_c.Ir_builder.allocate_local builder (Codegen_support.value view_ty) in
          operate_checked builder ~destination:(Lowered.make_local_place part)
            (Buffer Storage_range)
            [
              Place (Lowered.make_local_place view);
              Value (Lowered.make_uint64_constant 1);
              Value (Lowered.make_uint64_constant 4);
            ]);
      expect_stop range (fun builder ~storage:_ ~view ->
          let part = Emit_c.Ir_builder.allocate_local builder (Codegen_support.value view_ty) in
          operate_checked builder ~destination:(Lowered.make_local_place part)
            (Buffer Storage_range)
            [
              Place (Lowered.make_local_place view);
              Value (Lowered.make_uint64_constant 2);
              Value (Lowered.make_uint64_constant 1);
            ]);
      expect_stop "an element popped from an empty storage" (fun builder ~storage ~view:_ ->
          operate_checked builder (Buffer Storage_shorten)
            [ Place (Lowered.make_local_place storage); Value (Lowered.make_uint64_constant 0) ];
          let popped =
            Emit_c.Ir_builder.allocate_local builder (Codegen_support.value Codegen_support.uint8)
          in
          operate_checked builder ~destination:(Lowered.make_local_place popped)
            (Buffer Storage_pop)
            [ Place (Lowered.make_local_place storage) ]))

let () =
  Codegen_support.test
    "a small read-only value is passed by value unless it holds an array's elements" (fun () ->
      let make_array_type count =
        Ground.make_builtin Array ~arguments:[ Type Codegen_support.int32; Value (Z.of_int count) ]
      in
      let pair = Codegen_support.named "Pair" in
      let extra =
        [ ("Pair", Memory_layout.Record [ Codegen_support.field "cells" (make_array_type 2) ]) ]
      in
      let env = Codegen_support.make_shape_env ~extra () in
      let is_by_value ty =
        match Convention.classify_parameter env Read ty with
        | Some (Value _) -> true
        | Some _ -> false
        | None -> Codegen_support.fail "a parameter with a size is not passed"
      in
      if not (is_by_value Codegen_support.int64) then
        Codegen_support.fail "a number is passed by address";
      if is_by_value (make_array_type 4) then
        Codegen_support.fail "a small array is passed by value";
      if is_by_value pair then
        Codegen_support.fail "a small record that holds an array is passed by value";
      match Convention.classify_parameter env Own (make_array_type 4) with
      | Some (Value _) -> ()
      | _ -> Codegen_support.fail "a small array that is given away is passed by address")

let count_expected_results (cases : (Memory_layout.integer * Lowered.rvalue * string) list) =
  let passed = 0 in
  let locals =
    Codegen_support.local (Codegen_support.value Codegen_support.int32)
    :: List.concat_map
         (fun (integer, _, _) ->
           [
             Codegen_support.local (Raw (Integer integer));
             Codegen_support.local (Raw Bool);
             Codegen_support.local (Codegen_support.value Codegen_support.int32);
           ])
         cases
  in
  let statements =
    Lowered.Assign (Codegen_support.at passed, Use (Codegen_support.constant_int32 0))
    :: List.concat
         (List.mapi
            (fun index (integer, rvalue, expected) ->
              let result = 1 + (3 * index) in
              let is_expected = result + 1 and counted = result + 2 in
              [
                Lowered.Assign (Codegen_support.at result, rvalue);
                Assign
                  ( Codegen_support.at is_expected,
                    Compare
                      ( Equal,
                        Codegen_support.copy result,
                        Constant (Integer (integer, Z.of_string expected)) ) );
                Assign
                  ( Codegen_support.at counted,
                    Convert (Codegen_support.copy is_expected, Integer Int32) );
                Assign
                  ( Codegen_support.at passed,
                    Binary (Add, Codegen_support.copy passed, Codegen_support.copy counted) );
              ])
            cases)
  in
  Codegen_support.entry locals
    [ Codegen_support.block statements (Return (Some (Codegen_support.copy passed))) ]

let make_integer_constant integer text = Lowered.Constant (Integer (integer, Z.of_string text))

let make_binary_case (integer, op, left, right, expected) =
  ( integer,
    Lowered.Binary (op, make_integer_constant integer left, make_integer_constant integer right),
    expected )

let make_unary_case (integer, op, operand, expected) =
  (integer, Lowered.Unary (op, make_integer_constant integer operand), expected)

let expect_every_result cases =
  Codegen_support.expect_status (List.length cases) [ count_expected_results cases ]

let () =
  Codegen_support.test
    "arithmetic that does not overflow gives the sum, the difference, the product, and the opposite"
    (fun () ->
      expect_every_result
        (List.map make_binary_case
           [
             (Int8, Add_without_overflow, "100", "27", "127");
             (Int8, Multiply_without_overflow, "-64", "2", "-128");
             (UInt16, Multiply_without_overflow, "255", "257", "65535");
             (Int32, Subtract_without_overflow, "-2147483647", "1", "-2147483648");
             (Int64, Add_without_overflow, "9223372036854775806", "1", "9223372036854775807");
             (Int64, Multiply_without_overflow, "-4611686018427387904", "2", "-9223372036854775808");
             (UInt64, Subtract_without_overflow, "18446744073709551615", "1", "18446744073709551614");
           ]
        @ List.map make_unary_case
            [
              (Int8, Negate_without_overflow, "127", "-127");
              (Int64, Negate_without_overflow, "-9223372036854775807", "9223372036854775807");
            ]))

let () =
  let int32 = Codegen_support.value Codegen_support.int32 in
  let expect_declarations program ~declared ~undeclared =
    let c_file = render_c_file (Codegen_support.make_shape_env ()) [ (program, External) ] in
    List.iter
      (fun local ->
        let declaration = Printf.sprintf "int32_t l%d;" local in
        if not (String.includes ~affix:declaration c_file) then
          Codegen_support.fail "no %S in:\n%s" declaration c_file)
      declared;
    List.iter
      (fun local ->
        let declaration = Printf.sprintf "int32_t l%d;" local in
        if String.includes ~affix:declaration c_file then
          Codegen_support.fail "%S, though its range follows another local's, in:\n%s" declaration
            c_file)
      undeclared
  in
  let disjoint =
    Codegen_support.entry
      [ Codegen_support.local int32; Codegen_support.local int32; Codegen_support.local int32 ]
      [
        Codegen_support.block
          [
            Assign (Codegen_support.at 0, Use (Codegen_support.constant_int32 3));
            Assign (Codegen_support.at 2, Use (Codegen_support.copy 0));
            Assign (Codegen_support.at 1, Use (Codegen_support.constant_int32 5));
            Assign
              (Codegen_support.at 2, Binary (Add, Codegen_support.copy 2, Codegen_support.copy 1));
          ]
          (Return (Some (Codegen_support.copy 2)));
      ]
  in
  Codegen_support.test "a local whose range begins after another's ends shares its declaration"
    (fun () ->
      expect_declarations disjoint ~declared:[ 0; 2 ] ~undeclared:[ 1 ];
      Codegen_support.expect_status 8 [ disjoint ]);
  let pointed_into =
    Codegen_support.entry
      [
        Codegen_support.local int32;
        Codegen_support.local int32;
        Codegen_support.local (Pointer { target = int32; writable = false });
        Codegen_support.local int32;
      ]
      [
        Codegen_support.block
          [
            Assign (Codegen_support.at 0, Use (Codegen_support.constant_int32 3));
            Assign
              ( Codegen_support.at 2,
                Use (Address { place = Codegen_support.at 0; writable = false }) );
            Assign (Codegen_support.at 1, Use (Codegen_support.constant_int32 5));
            Assign
              ( Codegen_support.at 3,
                Binary (Add, Codegen_support.copy ~projections:[ Deref ] 2, Codegen_support.copy 1)
              );
          ]
          (Return (Some (Codegen_support.copy 3)));
      ]
  in
  Codegen_support.test
    "a local that a pointer still points into keeps its declaration while the pointer is read"
    (fun () ->
      expect_declarations pointed_into ~declared:[ 0; 1 ] ~undeclared:[];
      Codegen_support.expect_status 8 [ pointed_into ]);
  let view_of_int32 = Lowered.Pointer { target = int32; writable = false } in
  let consume =
    Codegen_support.define_function "consume"
      (Codegen_support.function_ ~parameters:[ 0; 1 ]
         [
           Codegen_support.local (Pointer { target = int32; writable = true });
           Codegen_support.local view_of_int32;
         ]
         [
           Codegen_support.block
             [
               Assign
                 ( Codegen_support.at ~projections:[ Deref ] 0,
                   Binary
                     ( Add,
                       Codegen_support.copy ~projections:[ Deref ] 0,
                       Codegen_support.copy ~projections:[ Deref ] 1 ) );
             ]
             (Return None);
         ])
  in
  let pass_to_consume viewed =
    Codegen_support.call "consume" ~result:None
      ~parameters:[ Pointer { target = int32; writable = true }; view_of_int32 ]
      [
        Address { place = Codegen_support.at 0; writable = true };
        Address { place = Codegen_support.at viewed; writable = false };
      ]
      None
  in
  let beside_mut_argument =
    Codegen_support.entry
      [ Codegen_support.local int32; Codegen_support.local int32; Codegen_support.local int32 ]
      [
        Codegen_support.block
          [
            Assign (Codegen_support.at 0, Use (Codegen_support.constant_int32 0));
            Assign (Codegen_support.at 1, Use (Codegen_support.constant_int32 3));
            pass_to_consume 1;
            Assign (Codegen_support.at 2, Use (Codegen_support.constant_int32 4));
            pass_to_consume 2;
          ]
          (Return (Some (Codegen_support.copy 0)));
      ]
  in
  Codegen_support.test
    "locals passed beside a mut argument that cannot hold a view share a declaration" (fun () ->
      expect_declarations beside_mut_argument ~declared:[ 0; 1 ] ~undeclared:[ 2 ];
      Codegen_support.expect_status 7 [ consume; beside_mut_argument ]);
  let keep =
    Codegen_support.define_function "keep"
      (Codegen_support.function_ ~parameters:[ 0; 1 ]
         [
           Codegen_support.local (Pointer { target = view_of_int32; writable = true });
           Codegen_support.local view_of_int32;
         ]
         [
           Codegen_support.block
             [ Assign (Codegen_support.at ~projections:[ Deref ] 0, Use (Codegen_support.copy 1)) ]
             (Return None);
         ])
  in
  let view_then_sum call =
    Codegen_support.entry
      [
        Codegen_support.local view_of_int32;
        Codegen_support.local int32;
        Codegen_support.local int32;
        Codegen_support.local int32;
      ]
      [
        Codegen_support.block
          [
            Assign (Codegen_support.at 1, Use (Codegen_support.constant_int32 3));
            call;
            Assign (Codegen_support.at 2, Use (Codegen_support.constant_int32 4));
            Assign
              ( Codegen_support.at 3,
                Binary (Add, Codegen_support.copy ~projections:[ Deref ] 0, Codegen_support.copy 2)
              );
          ]
          (Return (Some (Codegen_support.copy 3)));
      ]
  in
  let stored_in_mut_view =
    view_then_sum
      (Codegen_support.call "keep" ~result:None
         ~parameters:[ Pointer { target = view_of_int32; writable = true }; view_of_int32 ]
         [
           Address { place = Codegen_support.at 0; writable = true };
           Address { place = Codegen_support.at 1; writable = false };
         ]
         None)
  in
  Codegen_support.test
    "a local that a call may store in a mut view keeps its declaration while the view is read"
    (fun () ->
      expect_declarations stored_in_mut_view ~declared:[ 1; 2 ] ~undeclared:[];
      Codegen_support.expect_status 7 [ keep; stored_in_mut_view ]);
  let identity =
    Codegen_support.define_function "identity"
      (Codegen_support.function_ ~parameters:[ 0 ] ~result:view_of_int32
         [ Codegen_support.local view_of_int32 ]
         [ Codegen_support.block [] (Return (Some (Codegen_support.copy 0))) ])
  in
  let returned_as_view =
    view_then_sum
      (Codegen_support.call "identity" ~result:(Some view_of_int32) ~parameters:[ view_of_int32 ]
         [ Address { place = Codegen_support.at 1; writable = false } ]
         (Some (Codegen_support.at 0)))
  in
  Codegen_support.test
    "a local that a call may return as a view keeps its declaration while the view is read"
    (fun () ->
      expect_declarations returned_as_view ~declared:[ 1; 2 ] ~undeclared:[];
      Codegen_support.expect_status 7 [ identity; returned_as_view ]);
  let callback =
    ({
       parameters = [ (Read, Codegen_support.int32) ];
       return_type = Codegen_support.int32;
       uses = [];
     }
      : Ground.function_type)
  in
  let pass_beside_lambda viewed =
    Codegen_support.call "apply" ~result:None
      ~parameters:[ view_of_int32; Codegen_support.value (Function callback) ]
      [ Address { place = Codegen_support.at viewed; writable = false }; Codegen_support.copy 3 ]
      None
  in
  let beside_lambda =
    Codegen_support.entry
      [
        Codegen_support.local int32;
        Codegen_support.local int32;
        Codegen_support.local int32;
        Codegen_support.local (Codegen_support.value (Function callback));
      ]
      [
        Codegen_support.block
          [
            Assign (Codegen_support.at 1, Use (Codegen_support.constant_int32 3));
            pass_beside_lambda 1;
            Assign (Codegen_support.at 2, Use (Codegen_support.constant_int32 4));
            pass_beside_lambda 2;
          ]
          (Return (Some (Codegen_support.copy 2)));
      ]
  in
  Codegen_support.test "locals passed beside a lambda share a declaration" (fun () ->
      expect_declarations beside_lambda ~declared:[ 1 ] ~undeclared:[ 2 ])

let lowered_int32 = Lowered.Value Codegen_support.int32
let add left right = Lowered.Binary (Add, Codegen_support.copy left, Codegen_support.copy right)
let take_address holder = Lowered.Address { place = Codegen_support.at holder; writable = false }

let call_outlined index holder : Lowered.statement =
  Call
    {
      target =
        Direct
          {
            function_ = Nested index;
            signature =
              { parameters = [ Raw (Nullable_pointer Opaque) ]; result = None; returns = true };
          };
      arguments = [ take_address holder ];
      result = Discarded;
    }

let expect_c_includes c texts =
  List.iter
    (fun text ->
      if not (String.includes ~affix:text c) then Codegen_support.fail "no %s in:\n%s" text c)
    texts

let () =
  Codegen_support.test
    "an outlined function's own local goes with it, a shared local it only reads arrives by value, \
     and one it writes arrives as a restrict pointer" (fun () ->
      let env = Codegen_support.make_shape_env () in
      let builder = Emit_c.Ir_builder.create env ~item:(Codegen_support.code_item "entry") in
      let parameter = Emit_c.Ir_builder.allocate_local builder lowered_int32 in
      let sum = Emit_c.Ir_builder.allocate_local builder lowered_int32 in
      let other = Emit_c.Ir_builder.allocate_local builder lowered_int32 in
      let own = Emit_c.Ir_builder.allocate_local builder ~name:"own" lowered_int32 in
      Emit_c.Ir_builder.start builder (Emit_c.Ir_builder.allocate_block builder);
      Emit_c.Ir_builder.emit builder
        (Assign (Codegen_support.at parameter, Use (Codegen_support.constant_int32 5)));
      let first =
        Emit_c.Ir_builder.outline builder ~index:0 ~parts:[] (fun () ->
            Emit_c.Ir_builder.emit builder
              (Assign (Codegen_support.at own, add parameter parameter));
            Emit_c.Ir_builder.emit builder (Assign (Codegen_support.at sum, add own parameter));
            Emit_c.Ir_builder.finish builder (Return None))
      in
      let second =
        Emit_c.Ir_builder.outline builder ~index:1 ~parts:[] (fun () ->
            Emit_c.Ir_builder.emit builder
              (Assign (Codegen_support.at other, Use (Codegen_support.copy parameter)));
            Emit_c.Ir_builder.finish builder (Return None))
      in
      Emit_c.Ir_builder.emit builder (call_outlined 0 first);
      Emit_c.Ir_builder.emit builder (call_outlined 1 second);
      Emit_c.Ir_builder.emit builder (Assign (Codegen_support.at sum, add sum other));
      Emit_c.Ir_builder.finish builder (Return (Some (Codegen_support.copy sum)));
      let fragment =
        Emit_c.Ir_builder.build builder
          { parameters = []; result = Some lowered_int32; returns = true }
      in
      expect_c_includes
        (Emit_c.For_testing.render_c fragment)
        [
          Printf.sprintf "_NestedBody_0(int32_t l%d, int32_t *restrict l%d_address)" parameter sum;
          Printf.sprintf "_NestedBody_1(int32_t l%d, int32_t *restrict l%d_address)" parameter other;
          Printf.sprintf "int32_t l%d_own;" own;
        ];
      Codegen_support.expect_status 20 [ Codegen_support.make_program_fragment fragment ])

let () =
  Codegen_support.test
    "a region nested in another reaches the enclosing function's locals through it, by address \
     where the inner region writes them and by value where it only reads them" (fun () ->
      let env = Codegen_support.make_shape_env () in
      let builder = Emit_c.Ir_builder.create env ~item:(Codegen_support.code_item "entry") in
      let written = Emit_c.Ir_builder.allocate_local builder ~name:"written" lowered_int32 in
      let read = Emit_c.Ir_builder.allocate_local builder ~name:"read" lowered_int32 in
      let target = Emit_c.Ir_builder.allocate_local builder ~name:"target" lowered_int32 in
      let pointer =
        Emit_c.Ir_builder.allocate_local builder ~name:"pointer"
          (Pointer { target = lowered_int32; writable = true })
      in
      let pointee = Codegen_support.at ~projections:[ Deref ] pointer in
      Emit_c.Ir_builder.start builder (Emit_c.Ir_builder.allocate_block builder);
      Emit_c.Ir_builder.emit builder
        (Assign (Codegen_support.at written, Use (Codegen_support.constant_int32 1)));
      Emit_c.Ir_builder.emit builder
        (Assign (Codegen_support.at read, Use (Codegen_support.constant_int32 3)));
      Emit_c.Ir_builder.emit builder
        (Assign (Codegen_support.at target, Use (Codegen_support.constant_int32 10)));
      Emit_c.Ir_builder.emit builder
        (Assign
           ( Codegen_support.at pointer,
             Use (Address { place = Codegen_support.at target; writable = true }) ));
      let outer =
        Emit_c.Ir_builder.outline builder ~index:0 ~parts:[] (fun () ->
            Emit_c.Ir_builder.emit builder
              (Assign (pointee, Binary (Add, Copy pointee, Codegen_support.constant_int32 6)));
            let inner =
              Emit_c.Ir_builder.outline builder ~index:1 ~parts:[] (fun () ->
                  Emit_c.Ir_builder.emit builder
                    (Assign
                       ( Codegen_support.at written,
                         Binary (Add, Codegen_support.copy read, Codegen_support.constant_int32 4)
                       ));
                  Emit_c.Ir_builder.finish builder (Return None))
            in
            Emit_c.Ir_builder.emit builder (call_outlined 1 inner);
            Emit_c.Ir_builder.finish builder (Return None))
      in
      Emit_c.Ir_builder.emit builder (call_outlined 0 outer);
      Emit_c.Ir_builder.emit builder (Assign (Codegen_support.at written, add written target));
      Emit_c.Ir_builder.finish builder (Return (Some (Codegen_support.copy written)));
      let fragment =
        Emit_c.Ir_builder.build builder
          { parameters = []; result = Some lowered_int32; returns = true }
      in
      expect_c_includes
        (Emit_c.For_testing.render_c fragment)
        [
          Printf.sprintf
            "_NestedBody_0(int32_t *restrict l%d_written_address, int32_t l%d_read, int32_t \
             *restrict l%d_pointer)"
            written read pointer;
          Printf.sprintf "_NestedBody_1(int32_t *restrict l%d_written_address, int32_t l%d_read)"
            written read;
        ];
      Codegen_support.expect_status 23 [ Codegen_support.make_program_fragment fragment ])

let () =
  Codegen_support.test
    "a shared record that a region only reads arrives as a restrict pointer, not as a copy"
    (fun () ->
      let point_shape =
        ( "Point",
          Memory_layout.Record
            [
              Codegen_support.field "x" Codegen_support.int32;
              Codegen_support.field "y" Codegen_support.int32;
            ] )
      in
      let env = Codegen_support.make_shape_env ~extra:[ point_shape ] () in
      let builder = Emit_c.Ir_builder.create env ~item:(Codegen_support.code_item "entry") in
      let point =
        Emit_c.Ir_builder.allocate_local builder ~name:"point"
          (Codegen_support.value (Codegen_support.named "Point"))
      in
      let sum = Emit_c.Ir_builder.allocate_local builder ~name:"sum" lowered_int32 in
      let field name = Codegen_support.at ~projections:[ Field name ] point in
      Emit_c.Ir_builder.start builder (Emit_c.Ir_builder.allocate_block builder);
      Emit_c.Ir_builder.emit builder (Assign (field "x", Use (Codegen_support.constant_int32 3)));
      Emit_c.Ir_builder.emit builder (Assign (field "y", Use (Codegen_support.constant_int32 4)));
      let region =
        Emit_c.Ir_builder.outline builder ~index:0 ~parts:[] (fun () ->
            Emit_c.Ir_builder.emit builder
              (Assign (Codegen_support.at sum, Binary (Add, Copy (field "x"), Copy (field "y"))));
            Emit_c.Ir_builder.finish builder (Return None))
      in
      Emit_c.Ir_builder.emit builder (call_outlined 0 region);
      Emit_c.Ir_builder.finish builder (Return (Some (Codegen_support.copy sum)));
      let fragment =
        Emit_c.Ir_builder.build builder
          { parameters = []; result = Some lowered_int32; returns = true }
      in
      expect_c_includes
        (Emit_c.For_testing.render_c fragment)
        [
          Printf.sprintf " *restrict l%d_point_address, int32_t *restrict l%d_sum_address)" point
            sum;
        ];
      Codegen_support.expect_status ~extra:[ point_shape ] 7
        [ Codegen_support.make_program_fragment fragment ])
