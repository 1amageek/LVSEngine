# Standalone LVS evidence

Apply [ADR 0001](docs/adr/0001-lvs-result-v2-and-canonical-authority.md)
to [comparison and corpus execution](DESIGN.md).

| Input | Required observation |
|---|---|
| Extracted layout | Backend, comparison request and retained provenance agree in canonical specification order with the exact source and derived identities. Altered materializations still fail. |
| Netgen report | One recognized final result yields one explicit match or mismatch before completion. A standalone `Top level cell failed pin matching` final result, with optional trailing period, is a definitive mismatch. A progress line alone, appended text, malformed, duplicate, contradictory or failed output cannot establish a verdict. |
| Verdict comparison | Both executions must be completed and ready with no blocking reason, an equal definitive verdict and consistent pass values. A blocked result cannot agree with a mismatch, in either direction. Strict modes retain their additional checks. |
| Independent evidence | An unusable comparison cannot qualify. Repeated use of one implementation remains non-independent even when verdicts agree. |

Verify the parser, execution and retained report paths, including failures,
then run the unchanged Sky130 production corpus and reassess its report.
This work concerns ordered value projection and predicates on terminal results.
It introduces no transition, scheduling, ownership or deadline changes.

## Tool and agent responsibility

LVSEngine extracts, compares, applies supplied policies and reports. Its caller,
an agent or a person, decides what a mismatch means and what to change. The
package remains fully useful to a developer when no agent exists.

| Subject | Caller decides | LVSEngine returns |
|---|---|---|
| Comparison | Layout, schematic, process profile, deck, policies and limits | Verdict for exactly those inputs, or a typed failure |
| Mismatch | Cause, design or policy change, and whether to run again | Rule, category, both sides' ports, models, values and counts when established, object references and provenance |
| Blocked search | Limits of the next run | Reason, explored states and every applied limit |
| Waivers | Waiver file and its approval | Matched, unmatched and unused entries |
| Corpus and coverage | Cases, oracle, policy and thresholds | Observations, findings and missing requirements |

### Failure facts

No output proposes a layout, schematic, label, policy, waiver, limit, oracle or
corpus change, and none ranks or schedules work. There is no repair hint, repair
plan, decision hint, priority, suggested fix or suggested action. A fact that
exists only as advice is reported as a fact or omitted.

An input that violates its own contract fails with a typed error that names the
defect: the missing option or value, the unknown option, the unscoped, blank or
duplicate waiver, the unsupported schema version, or the invalid policy field.

Evidence confidence classifies retained evidence only. It is neither confidence in
a change nor an authorization.

### Waiver review

The review deterministically matches active errors against a caller-supplied
waiver file. Its status is `noActiveErrors`, `fullyMatched` or `unmatched`. It
records no approval, claims no reviewer and changes neither the source report nor
its counts.

### Operation catalog

The catalog lists only operations with a public LVSEngine entry point, owned by
LVSEngine. It contains no repair, planning or approval operation and claims no
artifact or effect that its entry point does not produce.

### Removed surfaces

`--repair-hints-from-report` fails as an unknown argument, without an alias.
Results, run summaries, corpus reports, coverage audits and policies, evidence
packets and waiver reviews use a new schema version. Readers that check a version
refuse the previous one.

### Acceptance

| Owner | Verification |
|---|---|
| Native comparison | `mismatchReportsContainFactsWithoutProposals` and `blockedSearchReportsAppliedLimits` run real comparisons and scan every encoded key |
| Corpus evidence | `corpusEvidenceContainsFactsWithoutProposals` scans the report, packet and coverage audit of a real failing corpus |
| Waivers | `waiverReviewReportsMatchStateWithoutApproval` checks the written review |
| Input contract | `inputContractErrorsNameTheirCorrection` checks typed errors |
| CLI | `removedRepairHintOptionIsUnknown` |
| Catalog | `catalogListsOnlyExecutableOperations` pins the exact operation IDs and claims |
| Schemas | `persistedFormatsRejectProposalEraSchemas` |
