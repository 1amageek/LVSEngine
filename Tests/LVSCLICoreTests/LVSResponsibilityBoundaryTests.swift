import Foundation
import Testing
import LVSCLICore
import LVSCore

/// Proves that LVSEngine reports facts and leaves every decision to its caller.
extension LVSCLIOptionsTests {
    @Test func corpusEvidenceContainsFactsWithoutProposals() async throws {
        let root = try makeTemporaryDirectory()
        defer { removeTemporaryDirectory(root) }
        let corpus = try prepareFailingCorpus(in: root)
        let output = root.appending(path: "out")

        let corpusExit = await LVSCLI.run(arguments: [
            "--corpus", corpus.path(percentEncoded: false),
            "--out", output.path(percentEncoded: false),
        ])
        #expect(corpusExit != 0)

        let reportURL = output.appending(path: "lvs-corpus-report.json")
        let packetURL = root.appending(path: "packet.json")
        let auditURL = root.appending(path: "audit.json")
        let packetExit = await LVSCLI.run(arguments: [
            "--evidence-packet-from-corpus-report", reportURL.path(percentEncoded: false),
            "--out", packetURL.path(percentEncoded: false),
        ])
        let auditExit = await LVSCLI.run(arguments: [
            "--audit-corpus-coverage", reportURL.path(percentEncoded: false),
            "--out", auditURL.path(percentEncoded: false),
        ])
        #expect(packetExit == 0)
        #expect(auditExit == 2)

        let report = try JSONDecoder().decode(LVSCorpusReport.self, from: Data(contentsOf: reportURL))
        let observedRules = Set(report.caseResults.flatMap(\.actualActiveErrorRuleIDs))
        #expect(observedRules.isSuperset(of: [
            "LVS_PORT_MISMATCH", "LVS_MODEL_MISMATCH", "LVS_PARAMETER_MISMATCH",
        ]))
        #expect(report.caseResults.contains {
            $0.caseID == "standard-gds-nmos-match" && $0.actualPassed == false
        })
        #expect(report.caseResults.allSatisfy { !$0.matched && !$0.failureReasons.isEmpty })

        let packet = try JSONDecoder().decode(LVSEvidencePacket.self, from: Data(contentsOf: packetURL))
        #expect(packet.validateIntegrity().isEmpty)
        #expect(Set(packet.diagnostics.compactMap(\.ruleID)).isSuperset(of: [
            "LVS_PORT_MISMATCH", "LVS_MODEL_MISMATCH", "LVS_PARAMETER_MISMATCH",
        ]))

        let audit = try JSONDecoder().decode(LVSCorpusCoverageAudit.self, from: Data(contentsOf: auditURL))
        #expect(audit.status != .satisfied)
        #expect(audit.missingRequirements.contains { !$0.missingAssertions.isEmpty && !$0.reason.isEmpty })

        for url in [reportURL, packetURL, auditURL] {
            #expect(try proposalKeys(in: Data(contentsOf: url)).isEmpty, "\(url.lastPathComponent)")
        }
        for caseResult in report.caseResults {
            let path = try #require(caseResult.reportPath)
            #expect(try proposalKeys(in: Data(contentsOf: URL(filePath: path))).isEmpty, "\(path)")
        }
    }

    @Test func waiverReviewReportsMatchStateWithoutApproval() async throws {
        let root = try makeTemporaryDirectory()
        defer { removeTemporaryDirectory(root) }
        let reportURL = try await writeModelMismatchReport(in: root)
        let original = try Data(contentsOf: reportURL)

        let unmatched = try await reviewWaivers(
            [LVSWaiver(id: "other-rule", reason: "Covers another rule", ruleID: "LVS_PORT_MISMATCH")],
            reportURL: reportURL, name: "unmatched", in: root
        )
        #expect(unmatched.exitCode == 2)
        #expect(unmatched.report.status == .unmatched)
        #expect(unmatched.report.unusedWaiverIDs == ["other-rule"])
        #expect(unmatched.report.unmatchedDiagnostics.first?.ruleID == "LVS_MODEL_MISMATCH")

        let matched = try await reviewWaivers(
            [LVSWaiver(id: "known-model", reason: "Known model", ruleID: "LVS_MODEL_MISMATCH")],
            reportURL: reportURL, name: "matched", in: root
        )
        #expect(matched.exitCode == 0)
        #expect(matched.report.status == .fullyMatched)
        #expect(!matched.report.matches.isEmpty)
        #expect(matched.report.matches.allSatisfy { $0.waiverID == "known-model" })

        for data in [unmatched.data, matched.data] {
            #expect(try proposalKeys(in: data).isEmpty)
            let text = try #require(String(data: data, encoding: .utf8))
            #expect(!text.localizedCaseInsensitiveContains("human"))
            #expect(!text.localizedCaseInsensitiveContains("approval"))
        }
        #expect(try Data(contentsOf: reportURL) == original)
    }

    @Test func inputContractErrorsNameTheirCorrection() throws {
        let missing = #expect(throws: LVSCLIError.self) {
            _ = try LVSCLIOptions(arguments: ["--layout-netlist", "/tmp/layout.spice"])
        }
        #expect(missing == .missingRequired("--schematic-netlist"))
        #expect(missing?.errorDescription == "Missing required argument: --schematic-netlist")

        let unscoped = LVSWaiverFile(waivers: [LVSWaiver(id: "blanket", reason: "No selector")])
        #expect(throws: LVSError.unscopedWaiver(id: "blanket")) {
            _ = try LVSWaiverReviewer().review(diagnostics: [], waiverFile: unscoped)
        }
    }

    @Test func removedRepairHintOptionIsUnknown() async {
        let arguments = ["--repair-hints-from-report", "/tmp/lvs-report.json"]
        #expect(throws: LVSCLIError.unknownArgument("--repair-hints-from-report")) {
            _ = try LVSCLIOptions(arguments: arguments)
        }
        #expect(await LVSCLI.run(arguments: arguments) == 1)
    }

    @Test func persistedFormatsRejectProposalEraSchemas() async throws {
        let root = try makeTemporaryDirectory()
        defer { removeTemporaryDirectory(root) }
        let reportURL = try await writeModelMismatchReport(in: root)
        let execution = try JSONDecoder().decode(LVSExecutionResult.self, from: Data(contentsOf: reportURL))
        #expect(LVSResult.currentSchemaVersion == 3)
        try expectRejection(of: execution.result, version: 2)

        #expect(LVSCorpusReport.currentSchemaVersion == 5)
        try expectRejection(of: failingLVSCorpusReport(), version: 4)

        #expect(LVSCorpusCoverageAuditPolicy.currentSchemaVersion == 4)
        let policy = LVSCorpusCoverageAuditPolicy(
            policyID: "boundary",
            requirements: [.init(requirementID: "match", title: "Match", requiredObservedAssertions: ["verdict:match"])]
        )
        try expectRejection(of: policy, version: 3)
    }

    // MARK: - Fixtures

    /// Expects the current payload to decode and the same payload with an older version to fail.
    private func expectRejection<Value: Codable>(of value: Value, version: Int) throws {
        let data = try JSONEncoder().encode(value)
        _ = try JSONDecoder().decode(Value.self, from: data)
        var object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["schemaVersion"] = version
        let old = try JSONSerialization.data(withJSONObject: object)
        #expect(throws: DecodingError.self, "\(Value.self) version \(version)") {
            _ = try JSONDecoder().decode(Value.self, from: old)
        }
    }

    /// Builds a corpus from the committed mismatch inputs whose expectations deliberately fail.
    private func prepareFailingCorpus(in root: URL) throws -> URL {
        let source = fixtureCorpusSpecURL("lvs-corpus.json")
        let directory = root.appending(path: "corpus")
        try FileManager.default.copyItem(at: source.deletingLastPathComponent(), to: directory)
        var spec = try #require(
            JSONSerialization.jsonObject(with: Data(contentsOf: source)) as? [String: Any]
        )
        let selected = ["port-mismatch", "model-mismatch", "parameter-mismatch", "standard-gds-nmos-match"]
        let allCases = try #require(spec["cases"] as? [[String: Any]])
        var cases = allCases.filter { selected.contains($0["caseID"] as? String ?? "") }
        #expect(cases.count == selected.count)
        for index in cases.indices {
            cases[index]["expectedPassed"] = true
            cases[index]["expectedActiveErrorRuleIDs"] = nil
            if cases[index]["caseID"] as? String == "standard-gds-nmos-match" {
                cases[index]["schematicNetlistPath"] = "standard-gds-pmos-schematic.spice"
            }
        }
        spec["cases"] = cases
        let url = directory.appending(path: "failing-corpus.json")
        try JSONSerialization.data(withJSONObject: spec).write(to: url, options: .atomic)
        return url
    }

    /// Runs the native comparison through the CLI and returns its written report.
    private func writeModelMismatchReport(in root: URL) async throws -> URL {
        let fixtures = fixtureCorpusSpecURL("lvs-corpus.json").deletingLastPathComponent()
        let output = root.appending(path: "run")
        let exitCode = await LVSCLI.run(arguments: [
            "--layout-netlist", fixtures.appending(path: "layout.spice").path(percentEncoded: false),
            "--schematic-netlist",
            fixtures.appending(path: "model-mismatch-schematic.spice").path(percentEncoded: false),
            "--top-cell", "inv",
            "--backend", "native",
            "--out", output.path(percentEncoded: false),
        ])
        #expect(exitCode == 2)
        return try onlyArtifact(in: output, prefix: "lvs-report")
    }

    private func reviewWaivers(
        _ waivers: [LVSWaiver],
        reportURL: URL,
        name: String,
        in root: URL
    ) async throws -> (exitCode: Int32, report: LVSWaiverReviewReport, data: Data) {
        let waiverURL = root.appending(path: "\(name)-waivers.json")
        let reviewURL = root.appending(path: "\(name)-review.json")
        try writeJSON(LVSWaiverFile(waivers: waivers), to: waiverURL)
        let exitCode = await LVSCLI.run(arguments: [
            "--review-waivers-from-report", reportURL.path(percentEncoded: false),
            "--waivers", waiverURL.path(percentEncoded: false),
            "--report-out", reviewURL.path(percentEncoded: false),
        ])
        let data = try Data(contentsOf: reviewURL)
        return (exitCode, try JSONDecoder().decode(LVSWaiverReviewReport.self, from: data), data)
    }

    /// Returns every encoded key that names a proposal instead of a fact.
    private func proposalKeys(in data: Data) throws -> [String] {
        var keys: [String] = []
        func visit(_ value: Any) {
            if let object = value as? [String: Any] {
                keys.append(contentsOf: object.keys)
                object.values.forEach(visit)
            } else if let array = value as? [Any] {
                array.forEach(visit)
            }
        }
        visit(try JSONSerialization.jsonObject(with: data))
        #expect(!keys.isEmpty)
        let forbidden = ["suggest", "hint", "repair", "priority", "recommend", "nextaction", "reviewstate"]
        return keys.filter { key in forbidden.contains { key.lowercased().contains($0) } }
    }
}
