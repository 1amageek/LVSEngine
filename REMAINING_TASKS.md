# LVSEngine Remaining Tasks

Updated: 2026-07-26

The canonical graph, bounded matcher, native/native-GDS/Netgen paths, process
profile validation, cancellation, artifacts, corpus, and evidence contracts are
implemented. The remaining package task is production-scope breadth.

## Remaining tasks

| ID | Priority | Owner | Task | Exit criteria |
|---|---|---|---|---|
| LVS-1 | P1 | LVSEngine and qualification workflow | Expand process/deck/build-bound corpus beyond the current Sky130 1.8 V digital-MOS standard-cell scope. | Retained independent-oracle cases cover the selected analog, RF, memory, high-voltage, additional-PDK, and hierarchical design scopes with exact extraction profile, device policy, executable, PDK, deck, input, result, and correspondence artifacts. |

## External prerequisites

Netgen, Magic, exact PDK inputs, and process qualification are external. Their
absence or an unsupported policy remains blocked and cannot become a match.

## Evidence reviewed

- `GOAL_STATUS.md`
- `README.md`, especially `Production scope`
- Native graph/matcher, extraction, policy, corpus, and cancellation paths
- `Sources` incomplete-implementation marker scan
