# LVSEngine Remaining Tasks

Updated: 2026-07-26

The canonical graph, bounded matcher, native/native-GDS/Netgen paths, process
profile validation, cancellation, artifacts, corpus, and evidence contracts are
implemented. No package-owned P1 implementation remains; production-scope
breadth requires external process assets and independently operated tools.

## Remaining tasks

| ID | Priority | Owner | Task | Exit criteria |
|---|---|---|---|---|
No package-owned P1 implementation remains.

## External prerequisites

| Former ID | Owner | Required evidence |
|---|---|---|
| LVS-1 | LVS qualification workflow | Process/deck/build-bound independent-oracle cases beyond the bundled Sky130 1.8 V digital-MOS standard-cell scope, covering selected analog, RF, memory, high-voltage, additional-PDK, and hierarchical scopes with exact extraction profile, device policy, executable, PDK, deck, input, result, and correspondence artifacts. |

Netgen, Magic, exact PDK inputs, and process qualification are external. Their
absence or an unsupported policy remains blocked and cannot become a match.

## Evidence reviewed

- `GOAL_STATUS.md`
- `README.md`, especially `Production scope`
- Native graph/matcher, extraction, policy, corpus, and cancellation paths
- `Sources` incomplete-implementation marker scan
