# LVSEngine Requirements

## Required boundary

- Depend on `CircuiteFoundation` for the engine and cross-engine evidence
  vocabulary.
- Expose `LVSExecuting` as a Foundation `Engine` contract.
- Keep extraction, graph, matching, waiver, correspondence, corpus assessment,
  and raw evidence models in LVSEngine.
- Keep typed diagnostics, provenance, and artifacts on domain-owned records
  without a Foundation projection wrapper.
- Provide `LVSRequest.designObjectReference()` for top-cell addressing.
- Preserve blocked and mismatch states; never collapse extraction failure or
  incomplete readiness into `match`.
- Require cancellable backends in the default runtime. Timeout and cancellation
  must cancel and drain backend work before returning a terminal result.

## Non-goals

- Foundation does not own netlist semantics or matching policy.
- LVS does not own project lifecycle or human approval.
- A native result is not automatically accepted for foundry signoff;
  ToolQualification owns trust and qualification decisions.

## Verification

`swift build` must pass. Timeout-bounded Xcode package tests must continue to
cover parser boundaries, graph matching budgets, native extraction, external
adapters, persistence, cooperative cancellation, assessment evidence,
ToolQualification handoff, and fail-closed diagnostics.
