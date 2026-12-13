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
