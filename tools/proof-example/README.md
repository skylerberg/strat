# Proof work for adjacent comparisons

Run these commands from the repository root with the installed release.

```sh
strat-proofs -C tools/proof-example obligations
strat-proofs -C tools/proof-example queries --workers 1 --solve --sort rlimit
strat-proofs -C tools/proof-example queries --definition rising_run --show-smt
```

Compare the scalar predicate with the fixed prefixes and the range loop.
The preconditions supply the minimum list lengths. The triple reads the
middle element twice. Check whether the second read generates another
query. The loop needs bounds for both indices and an overflow check for
unsigned subtraction. The loop has no clause that mentions `visited`.

Use the sum of Z3 resource counts (`rlimit`) to compare solver work with
the same Z3 build. The first query can include solver startup time.
The queries cover safety obligations. The functions have no postconditions
specifying the ordering of the samples.

## Inspect the assumptions

Use `--dump-dir _build` on the queries command to save the SMT-LIB inputs
in this package. Run `z3 file.smt2` on each original input and each
variant. Keep the options, declarations and negated goal unchanged.
Each successful proof returns `unsat`.

1. In the range loop, omit assertions about the visited prefix. The legend
   identifies the prefix variables and the operations on `Sequence[UInt64]`.
   The samples have type `List[Int64]`, so their model is distinct.
2. In all queries, keep only the quantified assertion for the postcondition
   of `List.length` among the remaining quantified assertions.
3. Replace that assertion with its length equality instantiated at
   `samples`. Each query assumes the validity of `samples`. The contract
   in `standard/list/list.strat` supplies the equality.

These variants measure the cost of assumptions on this example. Other
programs can depend on the omitted facts.
