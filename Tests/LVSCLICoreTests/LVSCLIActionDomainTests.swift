import Foundation
import Testing
import LVSCore
import LVSCLICore

extension LVSCLIOptionsTests {
@Test func capabilitiesCLIReturnsSuccess() async throws {
    let exitCode = await LVSCLI.run(arguments: ["--capabilities", "--json"])

    #expect(exitCode == 0)
}

@Test func catalogListsOnlyExecutableOperations() throws {
    let snapshot = LVSActionDomainExporter().snapshot()

    #expect(snapshot.schemaVersion == 1)
    #expect(snapshot.domainID == "lvs-signoff")
    #expect(snapshot.ownerPackages == ["LVSEngine"])
    #expect(snapshot.operations.map(\.operationID) == [
        "lvs.run-native",
        "lvs.inspect-foundry-deck-semantics",
        "lvs.import-foundry-device-seed",
        "lvs.audit-device-import",
        "lvs.assess-corpus",
        "lvs.audit-corpus-coverage",
        "lvs.export-corpus-observations",
        "lvs.export-evidence-packet",
        "lvs.waiver-review",
    ])

    for operation in snapshot.operations {
        #expect(operation.maturity == "implemented")
        for values in [operation.inputRefs, operation.preconditions, operation.effects,
                       operation.producedArtifacts, operation.verificationGates] {
            #expect(!values.isEmpty && values.count == Set(values).count, "\(operation.operationID)")
        }
        let claims = (operation.preconditions + operation.effects + operation.producedArtifacts
            + operation.verificationGates).joined(separator: " ")
        for foreign in ["human", "approval", "decision", "repair", "hint", "planning", "design-diff", "xcircuite"] {
            #expect(!claims.contains(foreign), "\(operation.operationID) claims \(foreign)")
        }
    }

    let run = try #require(snapshot.operations.first { $0.operationID == "lvs.run-native" })
    #expect(run.producedArtifacts == ["lvs-report", "lvs-artifact-manifest", "lvs-summary"])
    #expect(run.verificationGates.contains("lvs-artifacts"))

    let waiver = try #require(snapshot.operations.first { $0.operationID == "lvs.waiver-review" })
    #expect(waiver.inputRefs == ["lvs-report", "waiver-policy"])
    #expect(waiver.effects == ["lvs-waiver-report-produced"])
    #expect(waiver.producedArtifacts == ["lvs-waiver-report"])

    let audit = try #require(snapshot.operations.first { $0.operationID == "lvs.audit-corpus-coverage" })
    #expect(audit.inputRefs.contains("lvs-corpus-report"))
    #expect(audit.producedArtifacts == ["lvs-corpus-coverage-audit"])
    #expect(audit.verificationGates.contains("coverage-requirements"))

    let deckSemantics = try #require(snapshot.operations.first {
        $0.operationID == "lvs.inspect-foundry-deck-semantics"
    })
    #expect(deckSemantics.producedArtifacts == ["signoff-foundry-deck-semantics"])
    #expect(deckSemantics.preconditions == ["netgen-lvs-deck-readable"])
    #expect(deckSemantics.verificationGates.contains("semantic-coverage"))

    let importSeed = try #require(snapshot.operations.first {
        $0.operationID == "lvs.import-foundry-device-seed"
    })
    #expect(importSeed.producedArtifacts == ["lvs-device-policy-seed", "lvs-foundry-device-import-report"])
    #expect(importSeed.verificationGates.contains("device-import-audit"))
    #expect(importSeed.verificationGates.contains("import-coverage"))

    let importAudit = try #require(snapshot.operations.first {
        $0.operationID == "lvs.audit-device-import"
    })
    #expect(importAudit.inputRefs.contains("lvs-device-policy-seed"))
    #expect(importAudit.producedArtifacts == ["lvs-device-import-audit"])
}

}
