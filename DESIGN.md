# LVSEngine Design Contract

## Responsibility

LVSEngine compares schematic and layout connectivity, performs optional
layout-netlist extraction, applies device and terminal equivalence policy,
and records a fail-closed verdict with readiness and blocking reasons.

```mermaid
flowchart TD
    Input["Layout + schematic + process artifacts"] --> Validate["Request / budget / profile integrity validation"]
    Validate --> Extract["Native extraction or external extraction adapter"]
    Extract --> Match["Hierarchical graph match"]
    Match --> Domain["LVSResult + correspondence"]
    Domain --> Persist["LVS artifact manifest"]
    Domain --> Flow["Caller"]
```

## Foundation integration

`LVSExecuting` refines `CircuiteFoundation.Engine` with
`LVSRequest`/`LVSExecutionResult`. `DefaultLVSEngine.execute` delegates to the
same `run` path used by direct callers. Runtime backend injection accepts only
`LVSCancellableBackend`; a plain `LVSBackend` cannot be registered in the
default engine because it cannot satisfy the timeout contract.

Backend execution and the deadline race use structured concurrency. On timeout
or parent cancellation the engine cancels the backend task and drains it before
returning control, so no detached LVS operation can continue mutating output
after the caller receives a terminal result. Backend implementations must
cooperate with task cancellation and the supplied
`LVSExecutionCancellationCheck`.

The domain result retains its fail-closed verdict, diagnostics, correspondence,
and artifact manifest directly. No projection silently hashes or blesses an
unverified report URL.

`ArtifactReference` is location-independent. `LVSArtifactBinding` owns the
execution-scoped connection to `ArtifactAvailability`; extraction output
bindings also retain the producing tool identity. Request-bound identities are
never accepted as proof by themselves: the runtime verifies the bound local
materialization before execution and before publishing retained evidence.

`LVSRequest.designObjectReference()` gives the requested top cell a stable
Foundation identity. Hierarchical correspondence remains an LVS concern.

## Responsibility boundary

| Concern | Owner |
|---|---|
| Extraction, graph matching, equivalence policy | LVSEngine |
| Raw execution evidence and independent-oracle observations | LVSEngine |
| Tool/deck qualification and trust policy | ToolQualification / flow policy |
| Shared evidence/artifact vocabulary | CircuiteFoundation |
| Project state, approvals, resume orchestration | Xcircuite / DesignFlowKernel |

Native LVS may establish a useful development result, but production
qualification still requires the existing independent-oracle and PDK gates.
An independent-oracle case uses a different backend and a different complete
implementation identity. Repeating the primary backend is a comparison retry,
not independent evidence, even when its verdict agrees.

The [standalone evidence contract](SPEC.md) governs these boundaries, including
the [tool and agent responsibility](SPEC.md#tool-and-agent-responsibility).
The runtime supplies the extracted binding in the order defined by
`LVSExecutionProvenance` and retains its producer. Netgen's driver normalizes
only recognized final report lines. The parser distinguishes a diagnostic
from a usable verdict. The runner compares the terminal tuples before
applying the requested diagnostic comparison mode. A comparison failure
retains both reports and the reason for excluding the observation.
Historical summaries alone cannot establish the original terminal tuples.

Native layout extraction consumes a versioned process-owned profile and its
source deck. Profile schema, semantic completeness, identity, and deck digest
must validate before geometry extraction begins; no process default is embedded
in the engine.

## Native execution and retained-source contract

| Owner | Assumption | Guarantee | Behavioral evidence |
|---|---|---|---|
| LVSCore source loader | Local SPICE source and explicit byte/depth budgets | The parser and provenance use the same include/library-section resolver; every consumed source is bound and drift is refused | Recursive/selected-library sources, tamper, missing source and retained source closure |
| LVSNetlistParsing | Resolved source text | Existing primitives, expression and hierarchy semantics remain intact; an empty comparison cannot establish circuit equivalence | Native primitive/hierarchy regressions and empty-input refusal |
| LVSNative | Exact extraction profile/deck, source-bound terminals | Every requested equivalence/device policy and matcher budget is applied; projection preserves the complete extracted port set | Paired alias/policy, extra-port, open/short and budget tests |
| LVSMatching | Valid graphs and positive finite budgets | Admission and candidate construction respect work/storage budgets and task cancellation before search | Low-memory/low-depth, ambiguous candidates and cancellation |
| LVSPersistence | Producer-bound execution and unchanged inputs | Reports publish only with a complete manifest; retained input bytes and extraction outputs cannot be overwritten by later runs | Two runs in one directory, include retention and failed-publication tests |
| External adapters | Qualified explicit process selection | Caller-owned cancellation control is monitored outside the process runner; cleanup is joined before terminal domain failure | Cancellation-check error, timeout and process cleanup regressions |

```text
source root + selected include/lib closure -> exact input bindings
    -> common source resolver -> native graphs / exact mask extraction
    -> requested policies + complete ports + bounded matcher
    -> unique extraction outputs + immutable retained inputs
    -> complete manifest publication -> consuming flow
```

The loader owns only source resolution; it does not interpret circuit devices or
infer a process. Source byte/depth limits use the request's working-set/search-depth
budgets. Source bindings remain input artifacts, not qualification evidence.
Materialized source URLs are execution availability and do not change content
identity. The artifact store copies mutable inputs into content-addressed retained
locations even when the originals reside inside the output directory. A manifest
is the publication point; incomplete writes never return a published report.
Runtime failure evidence binds the same complete input request used by its
provenance before publication, including cancellation outcomes. Corpus observation
report paths are validated workspace-relative locators, independently of content
identity; absolute paths and traversal are refused.
Runtime keeps the caller's original request separate from captured execution
bindings; successful source/extractor results preserve that original request.
The generated series corpus source declares its four external terminals on actual
source metal via DEF import, retaining `mid` solely as an internal net label.
The store's retained-source replay validates each retained source identity and uses
an original-URL to retained-materialization map in the common loader. Relative
include/library resolution keeps its original meaning after original files are
removed; no source rewriting or inferred include paths are used. A retained map
is complete: a missing dependency refuses instead of reading a live original. GDS extracted
ports retain named membership; only common names are ordered to the comparator's
explicit SPICE signature, while missing/extra names remain mismatches.
The typed semantic path and port-binding authority are owned by [LVSNative](Sources/LVSNative/DESIGN.md) and [LVSNetlistParsing](Sources/LVSNetlistParsing/DESIGN.md).
Per-run extraction filenames are unique. All native state is invocation-local;
there is no target-specific mutable storage or isolation exception.

Requested terminal/model policies apply without requiring a device-policy seed.
MOS source/drain equivalence remains the existing default, while an explicit policy
is validated and used. Device-policy SPICE projection must compare extracted and
schematic port sets before serialization rather than deriving the layout interface
from the reference. Empty geometry/circuits are explicit invalid inputs.

Native fixture and API/actual executable regressions prove these development
contracts. Exact adopted Xcircuite feedback proves composition separately; neither
establishes process qualification. Public request/result schemas, existing native
primitive/policy coverage and intentional unsupported cases remain unchanged.

## Dependency revision compatibility

Foundation `c952ac5` preserves the consumed Core, Foundation conversion and Crypto
source trees; added Linux FileSystem support retains the existing macOS contract.
Layout `fb5b979` and its Mask `272a877` dependency preserve production and test
sources from the previously verified `f66c9b0` and `c00511a` revisions.
LVSEngine production and test sources remain unchanged from `22faeb3`.
Native adoption verifies explicit model aliases, source-port connectivity and typed
policy refusal through existing APIs and the actual CLI. Published artifact bytes
remain verified; original matching, source and corpus proofs retain their scope.
Exact pins, source hashes and consuming results belong to the
[compatibility evidence](../../.verification/runs/s3-stageIII-20261013-2e1f3af7/s3m-lvs/completion.json).
This is macOS CPU compatibility, not process, Metal or release qualification.
