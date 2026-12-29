# LVSEngine

LVSEngine compares layout-derived and schematic circuit topology through typed graph,
matching, native, and external-backend contracts.

## Responsibility

| LVSEngine owns | LVSEngine does not own |
|---|---|
| LVS graph representation, normalization, matching, and diagnostics | Layout editing or schematic authoring |
| Native netlist comparison and standard-layout extraction adapters | Generic PDK discovery or process-tree safety |
| Backend capability selection, waivers, and evidence artifacts | Workspace orchestration or approval policy |
| Foundry device-equivalence policy inputs | Tool qualification or release authorization |

Layout extraction remains in `semiconductor-layout`; SPICE parsing remains in its
owning parser package. Xcircuite executes the chosen LVS path through FlowRuntime and
binds the result to an exact candidate revision.

## Public products

| Product group | Role |
|---|---|
| `LVSGraph`, `LVSMatching`, `LVSCore` | Domain graph and matching contracts |
| `LVSNative`, `LVSNetlistParsing` | Native execution and netlist parsing |
| `LVSAdapters`, `LVSExtractionAdapters`, `LVSRuntime` | Backend and extraction composition |
| `LVSPersistence`, `LVSEngine` | Immutable artifacts and high-level API |
| `LVSCLICore`, `lvsengine` | CLI surfaces |

## Start here

```bash
swift build
swift run lvsengine --capabilities --json
```

## Documentation

- [Detailed backend and CLI reference](docs/reference.md)
- [Design authority ADR](docs/adr/0001-lvs-result-v2-and-canonical-authority.md)
- [Design](DESIGN.md)
- [Current work](REMAINING_TASKS.md)
