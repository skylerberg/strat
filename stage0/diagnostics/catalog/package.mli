type holder = Own | Of_list of Types.ty

type clash =
  | Same_receiver of { receiver : Path.receiver; trait : Types.trait_reference }
  | Other_package
  | Unwritten of { trait : Types.trait_reference }

type t =
  | Impl_location of { header : Source.origin; trait : Types.trait_reference; for_type : Types.ty }
  | Sealed_trait_impl of {
      header : Source.origin;
      trait : Path.t;
      type_ : Path.t;
      is_floating_point : bool;
    }
  | Method_name_clash of {
      header : Source.origin;
      for_type : Types.ty;
      method_name : string;
      holder : holder;
      clash : clash;
    }
  | Overlapping_impls of {
      header : Source.origin;
      trait : Types.trait_reference;
      for_type : Types.ty;
    }
  | Variant_in_place of { variant : Source.origin }
  | Record_in_place of { header : Source.origin }
  | Associated_type_in_place of { member : Source.origin; name : string; recursive : Types.ty }
  | Function_input_field of { field : Source.origin; type_name : string }
  | Associated_function_input of { member : Source.origin; name : string; recursive : Types.ty }
  | Growing_type of { header : Source.origin }
  | Instantiation_cycle of { header : Source.origin }
  | Duplicate_test of { name : string }
