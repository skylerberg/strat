type 'node range = 'node Description.range = { covering : 'node list }

type 'node location = 'node Description.location = private
  | At of 'node
  | Over of 'node range
  | Before of 'node
  | After of 'node

type 'node piece = 'node Description.piece = private
  | Text of string
  | Quote of 'node
  | Quote_over of 'node range

type 'node t = 'node Description.t = private {
  code : Diagnostic.Code.t;
  severity : Diagnostic.severity;
  location : 'node location;
  message : 'node piece list;
  notes : ('node location * 'node piece list) list;
}

type node = Nodes.node = private
  | Node of Source.origin
  | Definition
  | In_definition of Path.key * Source.origin

type description = node t

type diagnostic =
  | Resolve of Resolve.t
  | Derive of Derive.t
  | Interface of Interface.t
  | Inference of Inference.t
  | Usage of Usage.t
  | Ownership of Ownership.t
  | Package of Package.t
  | Package_usage of Package_usage.t
  | Prover of Prover.t

val describe : diagnostic -> description
val is_error : diagnostic -> bool

type reported = Diagnostic.reported

val make_reported : diagnostic -> reported
val reported_elsewhere : reported

module Codegen = Codegen
module Codegen_description = Codegen_description
module Resolve = Resolve
module Resolve_description = Resolve_description
module Derive = Derive
module Interface = Interface
module Interface_description = Interface_description
module Inference = Inference
module Usage = Usage
module Ownership = Ownership
module Ownership_description = Ownership_description
module Package = Package
module Package_usage = Package_usage
module Ghost = Ghost
module Prover = Prover
module Prover_description = Prover_description
