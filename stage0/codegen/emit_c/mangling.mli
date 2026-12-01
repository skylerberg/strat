type symbol =
  | Item of Lowered.Item.t
  | Byte_constant of Lowered.Item.t * int
  | Nested_function of Lowered.Item.t * int
  | Nested_body of Lowered.Item.t * int
  | Static of Lowered.Item.t * int
  | Type_name of C_text.key
  | Site of Lowered.site
  | Capability of Path.t
  | Site_file of int

val render : symbol -> string
