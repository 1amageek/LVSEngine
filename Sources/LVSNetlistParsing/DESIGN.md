# LVSNetlistParsing

## Purpose and Scope
Parsed SPICE semantic values and the existing native frontend. Parent: [LVSEngine](../../DESIGN.md). No child designs.

## Responsibilities and Boundaries
The parser owns the declared SPICE profile. `NativeLVSNetlist` carries device facts and ordered interface names independently of their explicit net bindings; the native-GDS intake can supply these existing semantic values without textual transport.

## Related Designs
| Design | Relationship | Contract Used | Summary | Cautions |
|---|---|---|---|---|
| [LVSEngine](../../DESIGN.md) | parent | execution and source retention | package composition | input identity remains source-bound |
| [LVSNative](../LVSNative/DESIGN.md) | used by | netlist components and port bindings | semantic comparison | graph admission validates bindings |

## Architecture
```text
SPICE source -> existing parser -> NativeLVSNetlist -> native semantic comparison
source mask -> native intake ------^
```

## Contracts and Invariants
`portNetBindings` maps declared interface names to actual semantic net names. An absent binding preserves legacy name-equals-net semantics; absent JSON fields decode to an empty map. Bindings never manufacture interface names. Parser syntax and supported directives remain unchanged. Native comparison preserves bindings through policy canonicalization.

## State, Ownership, and Lifecycle
Values are immutable and Sendable; each execution owns its parsed snapshots. The package source loader owns file closure and bounded reads.

## Failure, Concurrency, and Constraints
Unknown interface keys, normalized collisions, and empty/control-containing names or targets are invalid input at graph admission. Source intake validates targets against actual extracted nets; isolated declared nets remain representable. Altered valid connectivity produces a different graph verdict.

## Verification and Change Impact
[LVSNativeTests](../../Tests/LVSNativeTests) owns binding validation, alias match/mismatch, policy and graph budget evidence. Legacy decode and bound-value roundtrip regression tests belong to the same consuming test target. Changes affect native comparison and standard-mask intake; no parser syntax expansion is implied.
