type 'node range = 'node Description.range = { covering : 'node list }

type 'node location = 'node Description.location =
  | At of 'node
  | Over of 'node range
  | Before of 'node
  | After of 'node

type 'node piece = 'node Description.piece =
  | Text of string
  | Quote of 'node
  | Quote_over of 'node range

type 'node t = 'node Description.t = {
  code : Diagnostic.Code.t;
  severity : Diagnostic.severity;
  location : 'node location;
  message : 'node piece list;
  notes : ('node location * 'node piece list) list;
}

type node = Nodes.node =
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

let describe : diagnostic -> description = function
  | Resolve diagnostic -> Resolve_description.describe diagnostic
  | Derive diagnostic -> Derive_description.describe diagnostic
  | Interface diagnostic -> Interface_description.describe diagnostic
  | Inference diagnostic -> Inference_description.describe diagnostic
  | Usage diagnostic -> Usage_description.describe diagnostic
  | Ownership diagnostic -> Ownership_description.describe diagnostic
  | Package diagnostic -> Package_description.describe diagnostic
  | Package_usage diagnostic -> Package_usage_description.describe diagnostic
  | Prover diagnostic -> Prover_description.describe diagnostic

let is_error diagnostic = (describe diagnostic).severity = Error

type reported = Diagnostic.reported

let make_reported (_ : diagnostic) = Diagnostic.reported_elsewhere
let reported_elsewhere = Diagnostic.reported_elsewhere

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
