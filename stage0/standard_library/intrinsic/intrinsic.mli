val convert_libc_scalar : Libc.scalar -> Language.Builtin_type.t

type scalar =
  | Add
  | Subtract
  | Multiply
  | Divide
  | Remainder
  | Negate
  | Wrapping_add
  | Wrapping_subtract
  | Wrapping_multiply
  | Add_overflows
  | Subtract_overflows
  | Multiply_overflows
  | Equal
  | Less
  | Ieee_equal
  | Ieee_less
  | Bit_and
  | Bit_or
  | Bit_xor
  | Complement
  | Shift_left
  | Shift_right
  | Convert
  | Fits
  | Square_root
  | Fused_multiply_add
  | Floor
  | Ceiling
  | Truncate
  | Round_to_even
  | To_bits
  | From_bits
  | Is_nan
  | Leading_zeros
  | Trailing_zeros
  | Count_ones
  | Swap_bytes
  | Rotate_left
  | Rotate_right
  | Multiply_high
  | Discriminant

type buffer =
  | Compare_bytes
  | Find_byte
  | Storage_empty
  | Storage_with_capacity
  | Storage_length
  | Storage_at
  | Storage_capacity
  | Storage_set_capacity
  | Storage_lengthen
  | Storage_shorten
  | Storage_push
  | Storage_pop
  | Storage_insert
  | Storage_remove
  | Storage_swap
  | Storage_from_array
  | Array_from_storage
  | Storage_range
  | Storage_as
  | Storage_model
  | Array_model
  | Storage_address

type sqlite =
  | Open
  | Open_read_only
  | Open_memory
  | Close
  | Busy_timeout
  | Exec
  | Prepare
  | Finalize
  | Reset
  | Step
  | Bind_null
  | Bind_int64
  | Bind_float64
  | Bind_text
  | Bind_blob
  | Column_count
  | Column_type
  | Column_int64
  | Column_float64
  | Column_text
  | Column_blob
  | Changes
  | Last_insert_rowid
  | Errmsg

type runtime =
  | Crash
  | Handle_from
  | Handle_descriptor
  | Handle_release
  | Run_test
  | Report_tests_to
  | Live_blocks
  | Seed_part
  | Environment_entry
  | Coroutine_start
  | Coroutine_resume
  | Coroutine_suspend
  | Tasks_spawn
  | Shared_new
  | Shared_update
  | Shared_key
  | System_is_os of Libc.os
  | System_is_architecture of Libc.architecture
  | Libc of Libc.function_
  | Libc_number of Libc.number
  | Sqlite of sqlite

type operation = Scalar of scalar | Buffer of buffer | Runtime of runtime

val operations : operation list
val show_sqlite : sqlite -> string
val show_operation : operation -> string
val make_operation_path : operation -> Path.t
val has_contract : operation -> bool
val may_abort : operation -> bool
val make_contract_path : operation -> Path.t
val find_operation : Path.t -> operation option
val find_contract_operation : Path.t -> operation option

type time = Constant_time | Linear_in of int | Unbounded_time
type allocations = No_allocations | Unknown_allocations
type cost = { time : time; allocations : allocations }

val classify_cost : operation -> cost
