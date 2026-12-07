val check_contract : Lookups.t -> Names.key -> Core.t -> Catalog.diagnostic list
val check_body : Lookups.t -> Names.key -> Core.block -> Catalog.diagnostic list
val check_proof_blocks : Lookups.t -> Names.key -> Core.block -> Catalog.diagnostic list
