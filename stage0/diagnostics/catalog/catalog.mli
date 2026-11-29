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
  | Usage of Usage.t
  | Package of Package.t
  | Typing of Typing.t
  | Resolve of Resolve.t
  | Derive of Derive.t
  | Patterns of Patterns.t
  | Capabilities of Capabilities.t
  | Ownership of Ownership.t
  | Inference of Inference.t
  | Prover of Prover.t

val describe : diagnostic -> description
val is_error : diagnostic -> bool

type reported = Diagnostic.reported

val make_reported : diagnostic -> reported
val reported_elsewhere : reported

module Codegen = Codegen
module Codegen_description = Codegen_description
module Usage = Usage
module Usage_description = Usage_description
module Package = Package
module Package_description = Package_description
module Typing = Typing
module Typing_description = Typing_description
module Resolve = Resolve
module Resolve_description = Resolve_description
module Derive = Derive
module Derive_description = Derive_description
module Patterns = Patterns
module Patterns_description = Patterns_description
module Capabilities = Capabilities
module Capabilities_description = Capabilities_description
module Ownership = Ownership
module Ownership_description = Ownership_description
module Inference = Inference
module Inference_description = Inference_description
module Prover = Prover
module Prover_description = Prover_description
