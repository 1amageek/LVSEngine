# LVSNative

## Purpose and Scope
Native netlist and standard-mask LVS. Parent: [LVSEngine](../../DESIGN.md). No child designs.

## Responsibilities and Boundaries
Owns semantic comparison, policy application, native graph construction and the mask-to-LVS intake. LayoutIO owns source-bound BOUNDARY/TEXT validation; LayoutLVSExtraction owns geometry/connectivity. This module consumes their public facts without duplicate geometry algorithms.

## Related Designs
| Design | Relationship | Contract Used | Summary | Cautions |
|---|---|---|---|---|
| [LVSEngine](../../DESIGN.md) | parent | exact execution request and evidence | composition | development evidence is not process qualification |
| [LVSNetlistParsing](../LVSNetlistParsing/DESIGN.md) | depends on | typed devices and portNetBindings | semantic input | legacy unbound ports retain existing semantics |
| [Layout](../../../semiconductor-layout/DESIGN.md) | depends on | validated source pins and extraction IR | source truth | retain all ordinary labels as net names |

## Architecture
```text
file parser ---------> semantic compare -> policies/topology -> graph builder -> matcher
mask public facts ----^                         port name -> actual net ID
          -> extraction JSON + optional lossless SPICE -> retained execution artifacts
```

## Contracts and Invariants
Both file and standard-mask input use the same model, terminal, device, parameter and topology policy pipeline. Interface membership comes from validated top-cell source pins when present, otherwise the existing full label-only extraction membership. Common names can be ordered to an existing source signature; no interface member is manufactured or removed from the reference. Declared aliases retain the same extracted net ID through typed `portNetBindings` and canonicalization. The intake uses source pin net names in an invocation-local extraction document while preserving geometry and all ordinary labels. Extraction JSON and exact source artifacts remain semantic evidence; plain SPICE is optional and emitted only when its existing syntax faithfully represents connectivity.
Extraction net IDs remain identity through projection. Preferred/display names
cannot join separate extracted conductors and are used only for explicit source
name resolution or output naming.

## Runtime Flows
Capture exact input closure -> parse or extract actual facts -> load explicit policies -> canonicalize while preserving port bindings -> validate names/budgets -> graph match -> retain verdict, correspondence and extraction evidence. Cancellation is checked at admission and execution boundaries; failures remain typed.

## State, Ownership, and Lifecycle
Invocation-local immutable semantic values; no shared mutable state. Native comparison borrows captured source identities and returns producer-bound evidence. Optional export does not define comparison identity or lifetime.

## Failure, Concurrency, and Constraints
Invalid bindings/source policies and empty compared circuits refuse. Unknown extracted target nets refuse at intake; valid connectivity differences produce mismatch. Matcher depth, working-set, duration and search-state limits apply identically to both semantic input paths. Lossy optional transport cannot block a valid native comparison.

## Verification and Change Impact
[LVSNativeTests](../../Tests/LVSNativeTests) proves legacy decoding, unknown/invalid binding refusal, alias tamper mismatch, identical typed alias match, explicit-policy alias connectivity mismatch, declared internal-label separation and existing device/hierarchy/profile behavior. Actual built CLI proves mask match and alias connectivity mismatch with retained JSON/correspondence. Runtime and persistence tests retain exact input identities and cancellation evidence. Policy pipeline changes affect both native backends.
