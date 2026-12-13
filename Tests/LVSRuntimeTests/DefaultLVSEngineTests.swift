import CircuiteFoundation
import CircuiteFoundationCrypto
import CircuiteFoundationFileSystem
import CircuiteFoundationFoundation
import Foundation
import CryptoKit
import Testing
import LVSCore
import LVSRuntime

private protocol TestLVSCancellableBackend: LVSCancellableBackend {}

private extension TestLVSCancellableBackend {
    func run(
        _ request: LVSRequest,
        cancellationCheck: LVSExecutionCancellationCheck?
    ) async throws -> LVSExecutionResult {
        try Task.checkCancellation()
        if try await cancellationCheck?() == true {
            throw LVSError.cancelled("Test backend cancellation requested.")
        }
        let result = try await run(request)
        try Task.checkCancellation()
        return result
    }
}

private actor CancellationProbe {
    private(set) var wasStarted = false
    private(set) var wasCancelled = false

    func recordStart() {
        wasStarted = true
    }

    func recordCancellation() {
        wasCancelled = true
    }
}

@Suite("Default LVS engine")
struct DefaultLVSEngineTests {
    @Test(.timeLimit(.minutes(1))) func nativeGateTaskCancellationRetainsBoundFailureEvidence() async throws {
        let directory = try makeTemporaryDirectory()
        defer { removeTemporaryDirectory(directory) }
        let layoutURL = directory.appending(path: "layout.spice")
        let schematicURL = directory.appending(path: "schematic.spice")
        let source = ".subckt top in out\nR1 in out 1k\n.ends top\n"
        try source.write(to: layoutURL, atomically: true, encoding: .utf8)
        try source.write(to: schematicURL, atomically: true, encoding: .utf8)
        let probe = CancellationProbe()
        let engine = DefaultLVSEngine(backends: [SlowCancellableLVSBackend(cancellationProbe: probe)],
            layoutNetlistExtractor: nil)
        let request = LVSRequest(layoutNetlistURL: layoutURL, schematicNetlistURL: schematicURL,
            topCell: "top", workingDirectory: directory,
            backendSelection: LVSBackendSelection(backendID: "slow-cancellable"))
        let task = Task { try await engine.run(request) }
        while !(await probe.wasStarted) { try await Task.sleep(for: .milliseconds(10)) }
        task.cancel()
        do {
            _ = try await task.value
            Issue.record("Cancelled execution unexpectedly completed")
        } catch let error as LVSError {
            guard case .cancelled = error else { Issue.record("Unexpected failure: \(error)"); return }
        } catch is CancellationError {
            // The deadline race preserves the caller task's original cancellation.
        }
        let manifests = try FileManager.default.contentsOfDirectory(at: directory,
            includingPropertiesForKeys: nil).filter { $0.lastPathComponent.hasPrefix("lvs-artifact-manifest-") }
        #expect(manifests.count == 1)
        let manifestURL = try #require(manifests.first)
        let manifest = try JSONDecoder().decode(LVSArtifactManifest.self, from: Data(contentsOf: manifestURL))
        #expect(manifest.executionStatus == .cancelled)
        #expect(manifest.inputs.count == 2)
        #expect(await probe.wasCancelled)
    }

    @Test func backendDeadlineIsEnforced() async throws {
        let directory = try makeTemporaryDirectory()
        defer { removeTemporaryDirectory(directory) }
        let layoutURL = directory.appending(path: "layout.spice")
        let schematicURL = directory.appending(path: "schematic.spice")
        try ".subckt top in out\n.ends top\n".write(
            to: layoutURL,
            atomically: true,
            encoding: .utf8
        )
        try ".subckt top in out\n.ends top\n".write(
            to: schematicURL,
            atomically: true,
            encoding: .utf8
        )
        let cancellationProbe = CancellationProbe()
        let engine = DefaultLVSEngine(
            backends: [SlowCancellableLVSBackend(cancellationProbe: cancellationProbe)],
            layoutNetlistExtractor: nil
        )

        await #expect(throws: LVSError.self) {
            _ = try await engine.run(LVSRequest(
                layoutNetlistURL: layoutURL,
                schematicNetlistURL: schematicURL,
                topCell: "top",
                backendSelection: LVSBackendSelection(backendID: "slow-cancellable"),
                options: LVSOptions(timeoutSeconds: 0.01)
            ))
        }
        #expect(await cancellationProbe.wasCancelled)
    }

    @Test func nativeRunPersistsCanonicalCorrespondenceAsManifestArtifact() async throws {
        let directory = try makeTemporaryDirectory()
        defer { removeTemporaryDirectory(directory) }
        let layoutURL = directory.appending(path: "layout.spice")
        let schematicURL = directory.appending(path: "schematic.spice")
        try """
        .subckt top in out
        Rlayout in internal 1k
        C_layout internal out 1p
        .ends top
        """.write(to: layoutURL, atomically: true, encoding: .utf8)
        try """
        .subckt top in out
        C_schematic renamed out 1p
        Rschematic in renamed 1k
        .ends top
        """.write(to: schematicURL, atomically: true, encoding: .utf8)

        let execution = try await DefaultLVSEngine().run(LVSRequest(
            layoutNetlistURL: layoutURL,
            schematicNetlistURL: schematicURL,
            topCell: "top",
            workingDirectory: directory,
            backendSelection: LVSBackendSelection(backendID: "native")
        ))

        #expect(execution.result.passed)
        let correspondence = try #require(execution.correspondence)
        #expect(correspondence.deviceMappings.count == 2)
        #expect(correspondence.netMappings.count == 3)
        let correspondenceURL = try #require(execution.correspondenceURL)
        #expect(FileManager.default.fileExists(atPath: correspondenceURL.path(percentEncoded: false)))
        let manifestURL = try #require(execution.artifactManifestURL)
        let manifest = try JSONDecoder().decode(
            LVSArtifactManifest.self,
            from: Data(contentsOf: manifestURL)
        )
        #expect(manifest.schemaVersion == LVSArtifactManifest.currentSchemaVersion)
        #expect(manifest.producer == execution.provenance.producer)
        #expect(manifest.producer.build?.count == 64)
        #expect(manifest.executionStatus == .completed)
        #expect(manifest.verdict == .match)
        #expect(manifest.readiness == .ready)
        #expect(Set(manifest.inputs.compactMap(\.sourceReference)) == Set(execution.provenance.inputs))
        #expect(manifest.inputs.allSatisfy { $0.sourceAvailability != nil })
        #expect(manifest.inputs.allSatisfy { $0.derivedReference == nil })
        #expect(manifest.outputs.allSatisfy {
            $0.sourceReference == nil
                && $0.sourceAvailability == nil
                && $0.derivedReference == nil
                && $0.derivedAvailability == nil
        })
        #expect(manifest.outputs.contains {
            $0.id == "lvs-correspondence" && $0.kind == .correspondence && $0.sha256 != nil
        })
    }

    @Test func artifactStoreAcceptsExistingTemporaryDirectoryAlias() async throws {
        let directory = URL(filePath: "/private/tmp")
            .appending(path: "DefaultLVSEngineTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { removeTemporaryDirectory(directory) }
        let layoutURL = directory.appending(path: "layout.spice")
        let schematicURL = directory.appending(path: "schematic.spice")
        try ".subckt top in out\nR1 in out 1k\n.ends top\n".write(to: layoutURL, atomically: true, encoding: .utf8)
        try ".subckt top in out\nR1 in out 1k\n.ends top\n".write(to: schematicURL, atomically: true, encoding: .utf8)

        let execution = try await DefaultLVSEngine().run(LVSRequest(
            layoutNetlistURL: layoutURL,
            schematicNetlistURL: schematicURL,
            topCell: "top",
            workingDirectory: directory,
            backendSelection: LVSBackendSelection(backendID: "native")
        ))

        #expect(execution.result.passed)
        #expect(execution.artifactManifestURL != nil)
        #expect(execution.provenance.inputs.count == 2)
        #expect(Set(execution.provenance.inputs).count == 1)
        let manifestURL = try #require(execution.artifactManifestURL)
        let manifest = try JSONDecoder().decode(
            LVSArtifactManifest.self,
            from: Data(contentsOf: manifestURL)
        )
        let layoutInput = try artifact("input-layout-netlist", in: manifest.inputs)
        let schematicInput = try artifact("input-schematic-netlist", in: manifest.inputs)
        #expect(layoutInput.sourceReference == schematicInput.sourceReference)
    }

    @Test func injectedExtractorPreparesLayoutNetlistForBackend() async throws {
        let directory = try makeTemporaryDirectory()
        let layoutGDSURL = directory.appending(path: "inverter.gds")
        let schematicNetlistURL = directory.appending(path: "inverter.spice")
        try Data([0x00, 0x01, 0x02]).write(to: layoutGDSURL)
        try ".subckt inv in out vdd vss\n.ends inv\n".write(
            to: schematicNetlistURL,
            atomically: true,
            encoding: .utf8
        )
        let request = LVSRequest(
            layoutGDSURL: layoutGDSURL,
            schematicNetlistURL: schematicNetlistURL,
            topCell: "inv",
            workingDirectory: directory,
            backendSelection: LVSBackendSelection(backendID: "stub")
        )

        let result = try await DefaultLVSEngine(
            backend: StubLVSBackend(),
            layoutNetlistExtractor: StubLayoutNetlistExtractor()
        ).run(request)

        #expect(result.result.passed)
        #expect(result.result.verdict == .match)
        #expect(result.extractedLayoutNetlistURL?.lastPathComponent.hasPrefix("inv.extracted") == true)
        #expect(result.request == request)
        #expect(result.comparisonRequest.layoutNetlistURL == directory.appending(path: "inv.extracted.spice"))
        let captured = try LVSExecutionProvenance.captureInputBindings(for: result.comparisonRequest)
        #expect(result.comparisonRequest.executionInputBindings == captured)
        #expect(result.provenance.inputs == captured.map(\.reference))
        #expect(captured.first == result.layoutNetlistExtraction?.netlist)
        #expect(result.layoutNetlistExtraction?.provenance.producer.identifier == "stub-layout-netlist-extractor")
        let expectedLayoutDigest = try sha256(layoutGDSURL)
        #expect(result.layoutNetlistExtraction?.provenance.inputs.contains(where: {
            $0.descriptor.kind == .layout
                && $0.digest.hexadecimalValue == expectedLayoutDigest
        }) == true)
        #expect(result.reportURL?.lastPathComponent.hasPrefix("lvs-report-") == true)
        #expect(result.reportURL?.pathExtension == "json")
        #expect(result.artifactManifestURL?.lastPathComponent.hasPrefix("lvs-artifact-manifest-") == true)
        let reportURL = try #require(result.reportURL)
        let data = try Data(contentsOf: reportURL)
        let decoded = try JSONDecoder().decode(LVSExecutionResult.self, from: data)
        #expect(decoded.result.provenance?.executablePath == "/bin/stub-lvs")
        let manifestURL = try #require(result.artifactManifestURL)
        let manifest = try JSONDecoder().decode(LVSArtifactManifest.self, from: Data(contentsOf: manifestURL))
        let inputLayout = try artifact("input-layout", in: manifest.inputs)
        let inputLayoutNetlist = try artifact("input-layout-netlist", in: manifest.inputs)
        let inputSchematic = try artifact("input-schematic-netlist", in: manifest.inputs)
        let report = try artifact("report", in: manifest.outputs)
        let expectedInputLayoutSHA256 = try sha256(layoutGDSURL)
        let expectedInputLayoutNetlistSHA256 = try sha256(directory.appending(path: "inv.extracted.spice"))
        let expectedInputSchematicSHA256 = try sha256(schematicNetlistURL)
        let expectedReportSHA256 = try sha256(reportURL)
        #expect(inputLayout.sha256 == expectedInputLayoutSHA256)
        #expect(inputLayout.byteCount == 3)
        #expect(inputLayoutNetlist.sha256 == expectedInputLayoutNetlistSHA256)
        #expect(inputLayout.sourceReference != nil)
        #expect(inputLayout.sourceAvailability != nil)
        #expect(inputLayout.derivedReference == nil)
        #expect(inputLayoutNetlist.sourceReference == nil)
        #expect(inputLayoutNetlist.derivedReference == result.layoutNetlistExtraction?.netlist.reference)
        #expect(inputLayoutNetlist.derivedAvailability == result.layoutNetlistExtraction?.netlist.availability)
        #expect(inputSchematic.sourceReference != nil)
        #expect(inputSchematic.sourceAvailability != nil)
        #expect(inputSchematic.derivedReference == nil)
        #expect(Set(manifest.inputs.compactMap { $0.sourceReference ?? $0.derivedReference }) == Set(result.provenance.inputs))
        #expect(inputSchematic.sha256 == expectedInputSchematicSHA256)
        #expect(report.sha256 == expectedReportSHA256)
        #expect(report.byteCount == data.count)
    }

    @Test func artifactManifestRetainsExternalInputsInsideRunDirectory() async throws {
        let inputDirectory = try makeTemporaryDirectory()
        let outputDirectory = try makeTemporaryDirectory()
        defer {
            removeTemporaryDirectory(inputDirectory)
            removeTemporaryDirectory(outputDirectory)
        }
        let layoutNetlistURL = inputDirectory.appending(path: "layout.spice")
        let schematicNetlistURL = inputDirectory.appending(path: "schematic.spice")
        try ".subckt inv in out vdd vss\n.ends inv\n".write(
            to: layoutNetlistURL,
            atomically: true,
            encoding: .utf8
        )
        try ".subckt inv in out vdd vss\n.ends inv\n".write(
            to: schematicNetlistURL,
            atomically: true,
            encoding: .utf8
        )
        let request = LVSRequest(
            layoutNetlistURL: layoutNetlistURL,
            schematicNetlistURL: schematicNetlistURL,
            topCell: "inv",
            workingDirectory: outputDirectory,
            backendSelection: LVSBackendSelection(backendID: "stub")
        )

        let result = try await DefaultLVSEngine(
            backend: StubLVSBackend(),
            layoutNetlistExtractor: FailingLayoutNetlistExtractor()
        ).run(request)

        let manifestURL = try #require(result.artifactManifestURL)
        let manifest = try JSONDecoder().decode(
            LVSArtifactManifest.self,
            from: Data(contentsOf: manifestURL)
        )
        let layoutNetlist = try artifact("input-layout-netlist", in: manifest.inputs)
        let schematicNetlist = try artifact("input-schematic-netlist", in: manifest.inputs)
        for retainedInput in [layoutNetlist, schematicNetlist] {
            #expect(!retainedInput.path.hasPrefix("/"))
            #expect(retainedInput.path.hasPrefix("retained-artifacts/"))
            let retainedURL = outputDirectory.appending(path: retainedInput.path)
            #expect(FileManager.default.fileExists(atPath: retainedURL.path(percentEncoded: false)))
        }
        #expect(try Data(contentsOf: outputDirectory.appending(path: layoutNetlist.path)) == Data(contentsOf: layoutNetlistURL))
        #expect(try Data(contentsOf: outputDirectory.appending(path: schematicNetlist.path)) == Data(contentsOf: schematicNetlistURL))
        #expect(layoutNetlist.sha256 == (try sha256(layoutNetlistURL)))
        #expect(schematicNetlist.sha256 == (try sha256(schematicNetlistURL)))
    }

    @Test func symlinkedInputIsRejectedBeforeExecution() async throws {
        let externalDirectory = try makeTemporaryDirectory()
        let outputDirectory = try makeTemporaryDirectory()
        defer {
            removeTemporaryDirectory(externalDirectory)
            removeTemporaryDirectory(outputDirectory)
        }
        let layoutNetlistURL = outputDirectory.appending(path: "layout.spice")
        let externalSchematicURL = externalDirectory.appending(path: "schematic.spice")
        let symlinkSchematicURL = outputDirectory.appending(path: "linked-schematic.spice")
        try ".subckt inv in out vdd vss\n.ends inv\n".write(
            to: layoutNetlistURL,
            atomically: true,
            encoding: .utf8
        )
        try ".subckt inv in out vdd vss\n.ends inv\n".write(
            to: externalSchematicURL,
            atomically: true,
            encoding: .utf8
        )
        try FileManager.default.createSymbolicLink(
            at: symlinkSchematicURL,
            withDestinationURL: externalSchematicURL
        )
        let request = LVSRequest(
            layoutNetlistURL: layoutNetlistURL,
            schematicNetlistURL: symlinkSchematicURL,
            topCell: "inv",
            workingDirectory: outputDirectory,
            backendSelection: LVSBackendSelection(backendID: "stub")
        )

        do {
            _ = try await DefaultLVSEngine(
                backend: StubLVSBackend(),
                layoutNetlistExtractor: FailingLayoutNetlistExtractor()
            ).run(request)
            Issue.record("Expected a symbolic-link input to be rejected")
        } catch let error as LVSError {
            guard case .invalidInput(let message) = error else {
                Issue.record("Unexpected LVS error: \(error)")
                return
            }
            #expect(message.contains("could not be captured immutably"))
            #expect(message.contains("linked-schematic.spice"))
        }
    }

    @Test func artifactStoreRejectsRetainedDirectorySymlinkEscape() async throws {
        let inputDirectory = try makeTemporaryDirectory()
        let outputDirectory = try makeTemporaryDirectory()
        let escapeDirectory = try makeTemporaryDirectory()
        defer {
            removeTemporaryDirectory(inputDirectory)
            removeTemporaryDirectory(outputDirectory)
            removeTemporaryDirectory(escapeDirectory)
        }
        let layoutNetlistURL = outputDirectory.appending(path: "layout.spice")
        let schematicNetlistURL = inputDirectory.appending(path: "schematic.spice")
        try ".subckt inv in out vdd vss\n.ends inv\n".write(
            to: layoutNetlistURL,
            atomically: true,
            encoding: .utf8
        )
        try ".subckt inv in out vdd vss\n.ends inv\n".write(
            to: schematicNetlistURL,
            atomically: true,
            encoding: .utf8
        )
        let retainedRoot = outputDirectory.appending(path: "retained-artifacts")
        try FileManager.default.createDirectory(at: retainedRoot, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: retainedRoot.appending(path: "input-schematic-netlist"),
            withDestinationURL: escapeDirectory
        )
        let request = LVSRequest(
            layoutNetlistURL: layoutNetlistURL,
            schematicNetlistURL: schematicNetlistURL,
            topCell: "inv",
            workingDirectory: outputDirectory,
            backendSelection: LVSBackendSelection(backendID: "stub")
        )

        do {
            _ = try await DefaultLVSEngine(
                backend: StubLVSBackend(),
                layoutNetlistExtractor: FailingLayoutNetlistExtractor()
            ).run(request)
            #expect(Bool(false), "Expected retained artifact directory symlink escape to fail")
        } catch let error as LVSError {
            #expect(error.errorDescription?.contains("retained artifact directory escapes") == true)
        }
    }

    @Test func existingLayoutNetlistDoesNotRequireExtractor() async throws {
        let directory = try makeTemporaryDirectory()
        let layoutNetlistURL = directory.appending(path: "layout.spice")
        let schematicNetlistURL = directory.appending(path: "schematic.spice")
        try ".subckt inv in out vdd vss\n.ends inv\n".write(
            to: layoutNetlistURL,
            atomically: true,
            encoding: .utf8
        )
        try ".subckt inv in out vdd vss\n.ends inv\n".write(
            to: schematicNetlistURL,
            atomically: true,
            encoding: .utf8
        )
        let request = LVSRequest(
            layoutNetlistURL: layoutNetlistURL,
            schematicNetlistURL: schematicNetlistURL,
            topCell: "inv",
            workingDirectory: directory,
            backendSelection: LVSBackendSelection(backendID: "stub")
        )

        let result = try await DefaultLVSEngine(
            backend: StubLVSBackend(),
            layoutNetlistExtractor: FailingLayoutNetlistExtractor()
        ).run(request)

        #expect(result.result.passed)
        #expect(result.extractedLayoutNetlistURL == nil)
        #expect(result.request.layoutNetlistURL == layoutNetlistURL)
    }

    @Test func artifactStoreRejectsNonFileInputURLBeforePersistenceRead() async throws {
        let directory = try makeTemporaryDirectory()
        let layoutNetlistURL = directory.appending(path: "layout.spice")
        try ".subckt inv in out vdd vss\n.ends inv\n".write(
            to: layoutNetlistURL,
            atomically: true,
            encoding: .utf8
        )
        let schematicNetlistURL = try #require(URL(string: "lvs-artifact://schematic.spice"))
        let request = LVSRequest(
            layoutNetlistURL: layoutNetlistURL,
            schematicNetlistURL: schematicNetlistURL,
            topCell: "inv",
            workingDirectory: directory,
            backendSelection: LVSBackendSelection(backendID: "stub")
        )

        do {
            _ = try await DefaultLVSEngine(backend: StubLVSBackend()).run(request)
            #expect(Bool(false), "Expected non-file artifact URL to fail before persistence read")
        } catch let error as LVSError {
            #expect(error.errorDescription?.contains("non-file artifact URL") == true)
            #expect(error.errorDescription?.contains("lvs-artifact://schematic.spice") == true)
        }
    }

    @Test func nativeBackendIsAvailableByDefault() async throws {
        let directory = try makeTemporaryDirectory()
        let layoutNetlistURL = directory.appending(path: "layout.spice")
        let schematicNetlistURL = directory.appending(path: "schematic.spice")
        let netlist = """
        .subckt inv in out vdd vss
        M1 out in vdd vdd pmos
        M2 out in vss vss nmos
        .ends inv
        """
        try netlist.write(to: layoutNetlistURL, atomically: true, encoding: .utf8)
        try netlist.write(to: schematicNetlistURL, atomically: true, encoding: .utf8)

        let result = try await DefaultLVSEngine(
            backend: nil,
            layoutNetlistExtractor: nil
        ).run(LVSRequest(
            layoutNetlistURL: layoutNetlistURL,
            schematicNetlistURL: schematicNetlistURL,
            topCell: "inv",
            backendSelection: LVSBackendSelection(backendID: "native")
        ))

        #expect(result.result.passed)
    }

    @Test func corpusEvidenceRejectsMissingReadinessFields() {
        let successfulOracleJSON = """
        {
          "backendID": "native",
          "passed": true,
          "activeErrorRuleIDs": [],
          "diagnosticSummary": {
            "infoCount": 0,
            "warningCount": 0,
            "errorCount": 0,
            "waivedErrorCount": 0
          },
          "durationSeconds": 0.01,
          "agreementPassed": true,
          "failureReasons": [],
          "executionError": null,
          "reportPath": "/tmp/report.json",
          "manifestPath": "/tmp/manifest.json",
          "extractedLayoutNetlistPath": null
        }
        """
        let blockedOracleJSON = """
        {
          "backendID": "netgen",
          "passed": false,
          "activeErrorRuleIDs": [],
          "diagnosticSummary": {
            "infoCount": 0,
            "warningCount": 0,
            "errorCount": 0,
            "waivedErrorCount": 0
          },
          "durationSeconds": 0.01,
          "agreementPassed": false,
          "failureReasons": ["oracle_execution_failed:missing tool"],
          "executionError": "missing tool",
          "reportPath": null,
          "manifestPath": null,
          "extractedLayoutNetlistPath": null
        }
        """
        let summaryJSON = """
        {
          "expectationMatchedCaseCount": 1,
          "durationBudgetPassedCaseCount": 1,
          "primaryExecutionFailedCaseCount": 0,
          "oracleCaseCount": 1,
          "oracleAgreementPassedCaseCount": 0,
          "oracleExecutionFailedCaseCount": 1,
          "failureCategoryCounts": {"oracle_execution_failed": 1},
          "passRate": 0,
          "oracleAgreementRate": 0
        }
        """

        #expect(throws: DecodingError.self) {
            _ = try JSONDecoder().decode(
                LVSCorpusOracleResult.self,
                from: Data(successfulOracleJSON.utf8)
            )
        }
        #expect(throws: DecodingError.self) {
            _ = try JSONDecoder().decode(
                LVSCorpusOracleResult.self,
                from: Data(blockedOracleJSON.utf8)
            )
        }
        #expect(throws: DecodingError.self) {
            _ = try JSONDecoder().decode(
                LVSCorpusSummary.self,
                from: Data(summaryJSON.utf8)
            )
        }
    }

    @Test func nativeGDSBackendBypassesExtractorAndPreservesTechnology() async throws {
        let directory = try makeTemporaryDirectory()
        let layoutGDSURL = directory.appending(path: "layout.gds")
        let schematicNetlistURL = directory.appending(path: "schematic.spice")
        let technologyURL = directory.appending(path: "tech.json")
        try Data([0x00, 0x01, 0x02]).write(to: layoutGDSURL)
        try ".subckt inv in out vdd vss\n.ends inv\n".write(
            to: schematicNetlistURL,
            atomically: true,
            encoding: .utf8
        )
        try "{}".write(to: technologyURL, atomically: true, encoding: .utf8)

        let request = LVSRequest(
            layoutGDSURL: layoutGDSURL,
            schematicNetlistURL: schematicNetlistURL,
            topCell: "inv",
            technologyURL: technologyURL,
            workingDirectory: directory,
            backendSelection: LVSBackendSelection(backendID: "native-gds")
        )
        let result = try await DefaultLVSEngine(
            backend: StubNativeGDSLVSBackend(),
            layoutNetlistExtractor: FailingLayoutNetlistExtractor()
        ).run(request)
        #expect(result.request == request)
        #expect(!result.comparisonRequest.executionInputBindings.isEmpty)

        #expect(result.result.passed)
        #expect(result.request.layoutGDSURL == layoutGDSURL)
        #expect(result.request.layoutNetlistURL == nil)
        #expect(result.request.technologyURL == technologyURL)
        #expect(result.extractedLayoutNetlistURL == nil)
        #expect(result.artifactManifestURL != nil)
    }

    @Test func removedBackendAliasIsRejected() async throws {
        let directory = try makeTemporaryDirectory()
        let layoutGDSURL = directory.appending(path: "layout.gds")
        let schematicNetlistURL = directory.appending(path: "schematic.spice")
        let technologyURL = directory.appending(path: "tech.json")
        try Data([0x00, 0x01, 0x02]).write(to: layoutGDSURL)
        try ".subckt inv in out vdd vss\n.ends inv\n".write(
            to: schematicNetlistURL,
            atomically: true,
            encoding: .utf8
        )
        try "{}".write(to: technologyURL, atomically: true, encoding: .utf8)

        await #expect(throws: LVSError.self) {
            try await DefaultLVSEngine(
                backend: StubNativeGDSLVSBackend(),
                layoutNetlistExtractor: FailingLayoutNetlistExtractor()
            ).run(LVSRequest(
                layoutGDSURL: layoutGDSURL,
                schematicNetlistURL: schematicNetlistURL,
                topCell: "inv",
                technologyURL: technologyURL,
                backendSelection: LVSBackendSelection(backendID: "pure-swift-gds")
            ))
        }
    }

    @Test func waiverFileMarksMatchingDiagnosticsAndIsPersisted() async throws {
        let directory = try makeTemporaryDirectory()
        let layoutNetlistURL = directory.appending(path: "layout.spice")
        let schematicNetlistURL = directory.appending(path: "schematic.spice")
        let waiverURL = directory.appending(path: "lvs-waivers.json")
        try ".subckt inv in out vdd vss\n.ends inv\n".write(
            to: layoutNetlistURL,
            atomically: true,
            encoding: .utf8
        )
        try ".subckt inv in out vdd vss\n.ends inv\n".write(
            to: schematicNetlistURL,
            atomically: true,
            encoding: .utf8
        )
        try writeWaivers(
            LVSWaiverFile(waivers: [
                LVSWaiver(
                    id: "waive-nmos-signature",
                    reason: "Known fixture mismatch",
                    ruleID: "LVS_COMPONENT_MISMATCH",
                    category: "componentCountMismatch",
                    componentSignature: "mos|nmos|out,in,vss,vss|"
                ),
                LVSWaiver(
                    id: "unused-waiver",
                    reason: "Should be reported as stale",
                    ruleID: "LVS_PORT_MISMATCH"
                ),
            ]),
            to: waiverURL
        )

        let result = try await DefaultLVSEngine(
            backend: WaiverStubLVSBackend(),
            layoutNetlistExtractor: nil
        ).run(LVSRequest(
            layoutNetlistURL: layoutNetlistURL,
            schematicNetlistURL: schematicNetlistURL,
            topCell: "inv",
            waiverURL: waiverURL,
            workingDirectory: directory,
            backendSelection: LVSBackendSelection(backendID: "waiver-stub")
        ))

        #expect(!result.result.passed)
        #expect(result.result.verdict == .mismatch)
        let diagnostic = try #require(result.result.diagnostics.first)
        #expect(diagnostic.waiverID == "waive-nmos-signature")
        #expect(diagnostic.waiverReason == "Known fixture mismatch")
        let waiverReport = try #require(result.waiverReport)
        #expect(waiverReport.waivedDiagnosticCount == 1)
        #expect(waiverReport.unusedWaiverIDs == ["unused-waiver"])
        let manifestURL = try #require(result.artifactManifestURL)
        let manifest = try JSONDecoder().decode(LVSArtifactManifest.self, from: Data(contentsOf: manifestURL))
        #expect(manifest.verdict != .match || manifest.readiness != .ready)
        #expect(manifest.verdict == .mismatch)
        #expect(manifest.diagnosticSummary.errorCount == 0)
        #expect(manifest.diagnosticSummary.waivedErrorCount == 1)
        #expect(manifest.waiverReport == waiverReport)
        #expect(manifest.inputs.contains { $0.id == "input-waivers" && $0.kind == .waiver && $0.sha256 != nil })
    }

    @Test(arguments: [false, true])
    func blockedVerdictCannotAgreeWithMismatch(blockPrimary: Bool) async throws {
        let directory = try makeTemporaryDirectory()
        defer { removeTemporaryDirectory(directory) }
        for name in ["layout.spice", "schematic.spice"] {
            try ".subckt inv in out\nR1 in out 1k\n.ends inv\n".write(
                to: directory.appending(path: name), atomically: true, encoding: .utf8
            )
        }
        let specURL = directory.appending(path: "corpus.json")
        let spec = LVSCorpusSpec(cases: [
            LVSCorpusCase(
                caseID: "blocked-verdict", layoutNetlistPath: "layout.spice",
                schematicNetlistPath: "schematic.spice", topCell: "inv",
                backendID: blockPrimary ? "blocked-stub" : "violation-stub",
                oracleBackendID: blockPrimary ? "violation-stub" : "blocked-stub",
                expectedPassed: false, expectedActiveErrorRuleIDs: ["oracle.port"],
                oracleComparisonMode: .verdict
            )
        ])
        try writeJSON(spec, to: specURL)
        let engine = DefaultLVSEngine(
            backends: [ViolationStubLVSBackend(), ViolationStubLVSBackend(blocked: true)],
            layoutNetlistExtractor: nil
        )
        let report = try await LVSCorpusRunner(engine: engine).run(
            specURL: specURL, outputDirectory: directory.appending(path: "output")
        )
        let result = try #require(report.caseResults.first)
        let oracle = try #require(result.oracleResult)
        #expect(oracle.executionError == nil)
        #expect(!report.passed)
        #expect(report.summary.oracleAgreementPassedCaseCount == 0)
        #expect(!oracle.agreementPassed)
        #expect(oracle.readinessStatus == .blocked)
        #expect(oracle.failureReasons.contains(blockPrimary ? "primary_verdict_unavailable" : "oracle_verdict_unavailable"))
        #expect(result.oracleComparison?.agreementPassed == false)
        #expect(result.oracleComparison?.passedMatched == false)
    }

    @Test func corpusRunnerFailsWhenOracleBackendDisagrees() async throws {
        let directory = try makeTemporaryDirectory()
        let layoutNetlistURL = directory.appending(path: "layout.spice")
        let schematicNetlistURL = directory.appending(path: "schematic.spice")
        let specURL = directory.appending(path: "lvs-corpus.json")
        let outputDirectory = directory.appending(path: "corpus-output")
        try ".subckt inv in out vdd vss\n.ends inv\n".write(
            to: layoutNetlistURL,
            atomically: true,
            encoding: .utf8
        )
        try ".subckt inv in out vdd vss\n.ends inv\n".write(
            to: schematicNetlistURL,
            atomically: true,
            encoding: .utf8
        )
        try writeJSON(LVSCorpusSpec(cases: [
            LVSCorpusCase(
                caseID: "oracle-mismatch",
                layoutNetlistPath: layoutNetlistURL.lastPathComponent,
                schematicNetlistPath: schematicNetlistURL.lastPathComponent,
                topCell: "inv",
                backendID: "clean-stub",
                oracleBackendID: "violation-stub",
                expectedPassed: true
            ),
        ]), to: specURL)

        let engine = DefaultLVSEngine(
            backends: [
                CleanStubLVSBackend(),
                ViolationStubLVSBackend(),
            ],
            layoutNetlistExtractor: nil
        )
        let report = try await LVSCorpusRunner(engine: engine).run(
            specURL: specURL,
            outputDirectory: outputDirectory
        )

        #expect(!report.passed)
        #expect(report.caseCount == 1)
        #expect(report.matchedCaseCount == 0)
        #expect(report.summary.primaryExecutionFailedCaseCount == 0)
        #expect(report.summary.oracleExecutionFailedCaseCount == 0)
        #expect(report.summary.failureCategoryCounts["oracle_agreement_mismatch"] == 1)
        #expect(report.summary.disagreementClassCounts["comparisonMismatch"] == 1)
        let result = try #require(report.caseResults.first)
        #expect(result.expectationMatched)
        #expect(result.oracleResult?.backendID == "violation-stub")
        #expect(result.oracleResult?.agreementPassed == false)
        #expect(result.oracleResult?.readinessStatus == .ready)
        #expect(result.oracleResult?.readinessDiagnostics.isEmpty == true)
        #expect(result.failureReasons.contains("oracle_agreement_mismatch"))
        #expect(result.oracleResult?.failureReasons.contains("passed_mismatch") == true)
        #expect(result.oracleResult?.failureReasons.contains("active_error_rule_ids_mismatch") == true)
        #expect(result.oracleResult?.failureReasons.contains("diagnostic_summary_mismatch") == true)
        #expect(result.oracleResult?.failureReasons.contains("oracle_agreement_mismatch") == true)
        #expect(result.oracleComparison?.primaryBackendID == "clean-stub")
        #expect(result.oracleComparison?.oracleBackendID == "violation-stub")
        #expect(result.oracleComparison?.passedMatched == false)
        #expect(result.oracleComparison?.activeErrorRuleIDsMatched == false)
        #expect(result.oracleComparison?.diagnosticSummaryMatched == false)
        #expect(result.oracleComparison?.mismatchReasons.contains("passed_mismatch") == true)
        let classification = try #require(result.oracleComparison?.disagreementClassifications.first)
        #expect(classification.kind == .comparisonMismatch)
        #expect(classification.affectedLayoutComponents == ["XINV_LAYOUT"])
        #expect(classification.affectedSchematicComponents == ["XINV_SCHEMATIC"])
        #expect(classification.affectedNets == ["out", "y"])
        #expect(classification.diagnosticRuleIDs == ["oracle.port"])
        #expect(classification.artifactPaths.contains {
            $0.hasSuffix("layout.spice")
        })
        #expect(result.primaryProvenance?.inputArtifacts.contains { $0.id == "input-layout-netlist" } == true)
        #expect(result.oracleResult?.provenance?.inputArtifacts.contains { $0.id == "input-layout-netlist" } == true)
    }

    @Test func corpusRunnerDoesNotTreatThePrimaryBackendAsAnIndependentOracle() async throws {
        let directory = try makeTemporaryDirectory()
        defer { removeTemporaryDirectory(directory) }
        let layoutNetlistURL = directory.appending(path: "layout.spice")
        let schematicNetlistURL = directory.appending(path: "schematic.spice")
        let specURL = directory.appending(path: "lvs-corpus.json")
        let outputDirectory = directory.appending(path: "corpus-output")
        let netlist = ".subckt inv in out vdd vss\n.ends inv\n"
        try netlist.write(to: layoutNetlistURL, atomically: true, encoding: .utf8)
        try netlist.write(to: schematicNetlistURL, atomically: true, encoding: .utf8)
        try writeJSON(LVSCorpusSpec(cases: [
            LVSCorpusCase(
                caseID: "same-backend-reference",
                layoutNetlistPath: layoutNetlistURL.lastPathComponent,
                schematicNetlistPath: schematicNetlistURL.lastPathComponent,
                topCell: "inv",
                backendID: "clean-stub",
                oracleBackendID: "clean-stub",
                expectedPassed: true,
                requiredAssertions: [
                    LVSCorpusAssertionRequirement(
                        assertionID: "oracle-independence",
                        kind: .oracleIndependence,
                        expectedValue: "ready"
                    ),
                ]
            ),
        ]), to: specURL)

        let report = try await LVSCorpusRunner(engine: DefaultLVSEngine(
            backends: [CleanStubLVSBackend()],
            layoutNetlistExtractor: nil
        )).run(
            specURL: specURL,
            outputDirectory: outputDirectory
        )

        #expect(!report.passed)
        let result = try #require(report.caseResults.first)
        #expect(result.oracleResult?.agreementPassed == true)
        #expect(result.oracleResult?.readinessStatus == .blocked)
        #expect(result.oracleResult?.readinessDiagnostics == [
            "The oracle backend is the same backend used by the primary comparison."
        ])
        #expect(result.observedAssertions.first?.kind == .oracleIndependence)
        #expect(result.observedAssertions.first?.status == .failed)
        #expect(result.observedAssertions.first?.failureCode == "oracle_not_independent")
    }

    @Test func corpusRunnerExecutesDeterminismAndCancellationAssertions() async throws {
        let directory = try makeTemporaryDirectory()
        defer { removeTemporaryDirectory(directory) }
        let layoutNetlistURL = directory.appending(path: "layout.spice")
        let schematicNetlistURL = directory.appending(path: "schematic.spice")
        let specURL = directory.appending(path: "lvs-corpus.json")
        let outputDirectory = directory.appending(path: "corpus-output")
        let netlist = ".subckt inv in out\nR1 in out 1k\n.ends inv\n"
        try netlist.write(to: layoutNetlistURL, atomically: true, encoding: .utf8)
        try netlist.write(to: schematicNetlistURL, atomically: true, encoding: .utf8)
        try writeJSON(LVSCorpusSpec(cases: [
            LVSCorpusCase(
                caseID: "execution-probes",
                layoutNetlistPath: layoutNetlistURL.lastPathComponent,
                schematicNetlistPath: schematicNetlistURL.lastPathComponent,
                topCell: "inv",
                backendID: "native",
                expectedPassed: true,
                requiredAssertions: [
                    LVSCorpusAssertionRequirement(
                        assertionID: "verdict",
                        kind: .verdict,
                        expectedValue: "match"
                    ),
                    LVSCorpusAssertionRequirement(
                        assertionID: "duration",
                        kind: .durationBudget,
                        expectedValue: "within-budget"
                    ),
                    LVSCorpusAssertionRequirement(
                        assertionID: "determinism",
                        kind: .determinism,
                        expectedValue: "stable"
                    ),
                    LVSCorpusAssertionRequirement(
                        assertionID: "cancellation",
                        kind: .cancellation,
                        expectedValue: "cancelled"
                    ),
                ],
                hardExecutionBudget: LVSCorpusHardExecutionBudget(
                    maximumDurationSeconds: 5,
                    determinismRunCount: 3
                )
            ),
        ]), to: specURL)

        let report = try await LVSCorpusRunner().run(
            specURL: specURL,
            outputDirectory: outputDirectory
        )

        #expect(report.passed)
        let result = try #require(report.caseResults.first)
        let determinism = try #require(result.observedAssertions.first { $0.kind == .determinism })
        #expect(determinism.status == .passed)
        #expect(determinism.observedValue == "runs=3;stable=true")
        #expect(determinism.sourceArtifactRefs.count == 3)
        let cancellation = try #require(result.observedAssertions.first { $0.kind == .cancellation })
        #expect(cancellation.status == .passed)
        #expect(cancellation.observedValue == "cancelled")
        #expect(cancellation.sourceArtifactRefs.count == 1)
    }

    @Test func corpusRunnerFailsWhenOracleDiagnosticSummaryDiffers() async throws {
        let directory = try makeTemporaryDirectory()
        let layoutNetlistURL = directory.appending(path: "layout.spice")
        let schematicNetlistURL = directory.appending(path: "schematic.spice")
        let specURL = directory.appending(path: "lvs-corpus.json")
        let outputDirectory = directory.appending(path: "corpus-output")
        try ".subckt inv in out vdd vss\n.ends inv\n".write(
            to: layoutNetlistURL,
            atomically: true,
            encoding: .utf8
        )
        try ".subckt inv in out vdd vss\n.ends inv\n".write(
            to: schematicNetlistURL,
            atomically: true,
            encoding: .utf8
        )
        try writeJSON(LVSCorpusSpec(cases: [
            LVSCorpusCase(
                caseID: "oracle-diagnostic-summary-mismatch",
                layoutNetlistPath: layoutNetlistURL.lastPathComponent,
                schematicNetlistPath: schematicNetlistURL.lastPathComponent,
                topCell: "inv",
                backendID: "warning-stub",
                oracleBackendID: "clean-stub",
                expectedPassed: true,
                oracleComparisonMode: .strictDiagnostics
            ),
        ]), to: specURL)

        let report = try await LVSCorpusRunner(engine: DefaultLVSEngine(
            backends: [
                WarningStubLVSBackend(),
                CleanStubLVSBackend(),
            ],
            layoutNetlistExtractor: nil
        )).run(
            specURL: specURL,
            outputDirectory: outputDirectory
        )

        #expect(!report.passed)
        #expect(report.matchedCaseCount == 0)
        #expect(report.summary.oracleAgreementPassedCaseCount == 0)
        #expect(report.summary.failureCategoryCounts["oracle_agreement_mismatch"] == 1)
        let result = try #require(report.caseResults.first)
        #expect(result.expectationMatched)
        #expect(result.oracleResult?.agreementPassed == false)
        #expect(result.oracleResult?.failureReasons.contains("diagnostic_summary_mismatch") == true)
        #expect(result.oracleComparison?.passedMatched == true)
        #expect(result.oracleComparison?.activeErrorRuleIDsMatched == true)
        #expect(result.oracleComparison?.diagnosticSummaryMatched == false)
        #expect(result.oracleComparison?.agreementPassed == false)
        #expect(result.oracleComparison?.mismatchReasons.contains("diagnostic_summary_mismatch") == true)
    }

    @Test func disagreementClassifierSeparatesRootCausesAndAffectedRefs() {
        let classifier = LVSDisagreementClassifier()
        let extraction = classifier.classify(
            primaryBackendID: "native-gds",
            oracleBackendID: "netgen",
            primaryPassed: false,
            oraclePassed: true,
            primaryDiagnostics: [
                LVSDiagnostic(
                    severity: .error,
                    message: "Layout extraction missed a device label",
                    ruleID: "extraction.missing-label",
                    category: "extraction",
                    layoutPorts: ["n1"],
                    rawLine: "EXTRACTION",
                    layoutComponentName: "M1"
                ),
            ],
            oracleDiagnostics: []
        )
        #expect(extraction.map(\.kind) == [.extraction])
        #expect(extraction.first?.affectedLayoutComponents == ["M1"])
        #expect(extraction.first?.affectedNets == ["n1"])

        let policyReport = LVSDevicePolicyApplicationReport(
            generatedAt: "2026-06-29T00:00:00Z",
            status: .partial,
            policyPath: "/tmp/policy.json",
            seedSourcePath: "/tmp/netgen_setup.tcl",
            knownDeviceCount: 1,
            observedKnownDeviceCount: 1,
            appliedRuleCount: 0,
            ignoredRuleCount: 1,
            deviceFamilyCounts: ["mos": 1],
            observedDeviceFamilyCounts: ["mos": 1],
            appliedRules: [],
            ignoredRules: [
                LVSDevicePolicyIgnoredRule(
                    kind: "property",
                    reasonCode: "unsupported-property-command",
                    message: "Unsupported property command",
                    sourceLineNumber: 12,
                    sourceLine: "property mos unsupported"
                ),
            ]
        )
        let policy = classifier.classify(
            primaryBackendID: "native",
            oracleBackendID: "netgen",
            primaryPassed: false,
            oraclePassed: true,
            primaryDiagnostics: [],
            oracleDiagnostics: [],
            primaryDevicePolicyReport: policyReport
        )
        #expect(policy.map(\.kind) == [.policyInterpretation])
        #expect(policy.first?.policyReasonCodes == ["unsupported-property-command"])
        #expect(policy.first?.policySourceLines == ["property mos unsupported"])

        let parsing = classifier.classify(
            primaryBackendID: "native",
            oracleBackendID: "netgen",
            primaryPassed: false,
            oraclePassed: true,
            primaryDiagnostics: [],
            oracleDiagnostics: [],
            primaryExecutionError: "Could not parse SPICE subckt include"
        )
        #expect(parsing.map(\.kind) == [.netlistParsing])
        #expect(parsing.first?.reasonCodes.contains("could-not-parse-spice-subckt-include") == true)

        let readiness = classifier.classify(
            primaryBackendID: "native",
            oracleBackendID: "missing-netgen",
            primaryPassed: true,
            oraclePassed: false,
            primaryDiagnostics: [],
            oracleDiagnostics: [],
            oracleExecutionError: "Unsupported LVS backend: missing-netgen",
            oracleReadinessStatus: .blocked
        )
        #expect(readiness.map(\.kind) == [.toolReadiness])
        #expect(readiness.first?.reasonCodes.contains("unsupported-lvs-backend-missing-netgen") == true)

        let comparison = classifier.classify(
            primaryBackendID: "native",
            oracleBackendID: "netgen",
            primaryPassed: true,
            oraclePassed: false,
            primaryDiagnostics: [],
            oracleDiagnostics: [
                LVSDiagnostic(
                    severity: .error,
                    message: "Oracle reports parameter mismatch",
                    ruleID: "oracle.param",
                    category: "parameterMismatch",
                    componentSignature: "nfet:4",
                    layoutValue: "1u",
                    schematicValue: "2u",
                    rawLine: "PARAM",
                    layoutComponentName: "M1",
                    schematicComponentName: "M1"
                ),
            ],
            mismatchReasons: ["passed_mismatch", "active_error_rule_ids_mismatch"]
        )
        #expect(comparison.map(\.kind) == [.comparisonMismatch])
        #expect(comparison.first?.affectedComponentSignatures == ["nfet:4"])
        #expect(comparison.first?.diagnosticRuleIDs == ["oracle.param"])

        let mixedRootCauses = classifier.classify(
            primaryBackendID: "native-gds",
            oracleBackendID: "netgen",
            primaryPassed: false,
            oraclePassed: true,
            primaryDiagnostics: [
                LVSDiagnostic(
                    severity: .error,
                    message: "Layout extraction missed a device label",
                    ruleID: "extraction.missing-label",
                    category: "extraction",
                    layoutPorts: ["extracted"],
                    rawLine: "EXTRACTION",
                    layoutComponentName: "M_EXTRACT"
                ),
                LVSDiagnostic(
                    severity: .warning,
                    message: "Device policy ignored a property mapping",
                    ruleID: "policy.ignored-property",
                    category: "device policy",
                    layoutPorts: ["policy"],
                    rawLine: "POLICY",
                    layoutComponentName: "M_POLICY"
                ),
            ],
            oracleDiagnostics: []
        )
        let extractionClass = mixedRootCauses.first { $0.kind == .extraction }
        let policyClass = mixedRootCauses.first { $0.kind == .policyInterpretation }
        #expect(mixedRootCauses.map(\.kind) == [.extraction, .policyInterpretation])
        #expect(extractionClass?.affectedLayoutComponents == ["M_EXTRACT"])
        #expect(extractionClass?.affectedNets == ["extracted"])
        #expect(extractionClass?.diagnosticRuleIDs == ["extraction.missing-label"])
        #expect(policyClass?.affectedLayoutComponents == ["M_POLICY"])
        #expect(policyClass?.affectedNets == ["policy"])
        #expect(policyClass?.diagnosticRuleIDs == ["policy.ignored-property"])
    }

    @Test func corpusRunnerWritesCaseFailureWhenPrimaryBackendIsUnavailable() async throws {
        let directory = try makeTemporaryDirectory()
        let layoutNetlistURL = directory.appending(path: "layout.spice")
        let schematicNetlistURL = directory.appending(path: "schematic.spice")
        let specURL = directory.appending(path: "lvs-corpus.json")
        let outputDirectory = directory.appending(path: "corpus-output")
        try ".subckt inv in out vdd vss\n.ends inv\n".write(
            to: layoutNetlistURL,
            atomically: true,
            encoding: .utf8
        )
        try ".subckt inv in out vdd vss\n.ends inv\n".write(
            to: schematicNetlistURL,
            atomically: true,
            encoding: .utf8
        )
        try writeJSON(LVSCorpusSpec(cases: [
            LVSCorpusCase(
                caseID: "missing-primary",
                layoutNetlistPath: layoutNetlistURL.lastPathComponent,
                schematicNetlistPath: schematicNetlistURL.lastPathComponent,
                topCell: "inv",
                backendID: "missing-backend",
                expectedPassed: true
            ),
        ]), to: specURL)

        let report = try await LVSCorpusRunner(engine: DefaultLVSEngine(
            backends: [],
            layoutNetlistExtractor: nil
        )).run(
            specURL: specURL,
            outputDirectory: outputDirectory
        )

        #expect(!report.passed)
        #expect(report.caseCount == 1)
        #expect(report.matchedCaseCount == 0)
        #expect(report.summary.primaryExecutionFailedCaseCount == 1)
        #expect(report.summary.failureCategoryCounts["primary_execution_failed"] == 1)
        let result = try #require(report.caseResults.first)
        #expect(result.executionError?.contains("Unsupported LVS backend: missing-backend") == true)
        #expect(result.failureReasons.contains {
            $0.hasPrefix("primary_execution_failed:")
        })
        #expect(result.reportPath == nil)
        #expect(result.manifestPath == nil)
        #expect(FileManager.default.fileExists(
            atPath: outputDirectory.appending(path: "lvs-corpus-report.json").path(percentEncoded: false)
        ))
    }

    @Test func corpusRunnerRejectsInputPathTraversalAsCaseFailure() async throws {
        let directory = try makeTemporaryDirectory()
        let schematicNetlistURL = directory.appending(path: "schematic.spice")
        let specURL = directory.appending(path: "lvs-corpus.json")
        let outputDirectory = directory.appending(path: "corpus-output")
        try ".subckt inv in out vdd vss\n.ends inv\n".write(
            to: schematicNetlistURL,
            atomically: true,
            encoding: .utf8
        )
        try writeJSON(LVSCorpusSpec(cases: [
            LVSCorpusCase(
                caseID: "path-traversal",
                layoutNetlistPath: "../outside-layout.spice",
                schematicNetlistPath: schematicNetlistURL.lastPathComponent,
                topCell: "inv",
                backendID: "clean-stub",
                expectedPassed: true
            ),
        ]), to: specURL)

        let report = try await LVSCorpusRunner(engine: DefaultLVSEngine(
            backends: [
                CleanStubLVSBackend(),
            ],
            layoutNetlistExtractor: nil
        )).run(
            specURL: specURL,
            outputDirectory: outputDirectory
        )

        #expect(!report.passed)
        #expect(report.summary.primaryExecutionFailedCaseCount == 1)
        let result = try #require(report.caseResults.first)
        #expect(result.executionError?.contains("path-traversal.layoutNetlistPath") == true)
        #expect(result.executionError?.contains("inside the LVS corpus spec directory") == true)
        #expect(result.failureReasons.contains {
            $0.hasPrefix("primary_execution_failed:")
        })
        #expect(FileManager.default.fileExists(
            atPath: outputDirectory.appending(path: "lvs-corpus-report.json").path(percentEncoded: false)
        ))
    }

    @Test func corpusRunnerRejectsCollidingCaseOutputDirectories() async throws {
        let directory = try makeTemporaryDirectory()
        let specURL = directory.appending(path: "lvs-corpus.json")
        let outputDirectory = directory.appending(path: "corpus-output")
        try writeJSON(LVSCorpusSpec(cases: [
            LVSCorpusCase(
                caseID: "same/path",
                layoutNetlistPath: "layout-a.spice",
                schematicNetlistPath: "schematic-a.spice",
                topCell: "inv",
                backendID: "clean-stub",
                expectedPassed: true
            ),
            LVSCorpusCase(
                caseID: "same_path",
                layoutNetlistPath: "layout-b.spice",
                schematicNetlistPath: "schematic-b.spice",
                topCell: "inv",
                backendID: "clean-stub",
                expectedPassed: true
            ),
        ]), to: specURL)

        do {
            _ = try await LVSCorpusRunner(engine: DefaultLVSEngine(
                backends: [
                    CleanStubLVSBackend(),
                ],
                layoutNetlistExtractor: nil
            )).run(
                specURL: specURL,
                outputDirectory: outputDirectory
            )
            Issue.record("Expected colliding LVS corpus case output directories to be rejected.")
        } catch let error as LVSError {
            guard case .invalidInput(let message) = error else {
                Issue.record("Expected invalidInput, got \(error).")
                return
            }
            #expect(message.contains("same/path"))
            #expect(message.contains("same_path"))
            #expect(message.contains("same output directory"))
        } catch {
            Issue.record("Expected LVS error, got \(error).")
        }
    }

    @Test func corpusRunnerReportsOracleBackendUnavailable() async throws {
        let directory = try makeTemporaryDirectory()
        let layoutNetlistURL = directory.appending(path: "layout.spice")
        let schematicNetlistURL = directory.appending(path: "schematic.spice")
        let specURL = directory.appending(path: "lvs-corpus.json")
        let outputDirectory = directory.appending(path: "corpus-output")
        try ".subckt inv in out vdd vss\n.ends inv\n".write(
            to: layoutNetlistURL,
            atomically: true,
            encoding: .utf8
        )
        try ".subckt inv in out vdd vss\n.ends inv\n".write(
            to: schematicNetlistURL,
            atomically: true,
            encoding: .utf8
        )
        try writeJSON(LVSCorpusSpec(cases: [
            LVSCorpusCase(
                caseID: "missing-oracle",
                layoutNetlistPath: layoutNetlistURL.lastPathComponent,
                schematicNetlistPath: schematicNetlistURL.lastPathComponent,
                topCell: "inv",
                backendID: "clean-stub",
                oracleBackendID: "missing-oracle",
                expectedPassed: true
            ),
        ]), to: specURL)

        let report = try await LVSCorpusRunner(engine: DefaultLVSEngine(
            backends: [
                CleanStubLVSBackend(),
            ],
            layoutNetlistExtractor: nil
        )).run(
            specURL: specURL,
            outputDirectory: outputDirectory
        )

        #expect(!report.passed)
        #expect(report.summary.oracleCaseCount == 1)
        #expect(report.summary.oracleAgreementPassedCaseCount == 0)
        #expect(report.summary.oracleExecutionFailedCaseCount == 1)
        #expect(report.summary.oracleReadinessBlockedCaseCount == 1)
        #expect(report.summary.failureCategoryCounts["oracle_agreement_mismatch"] == 1)
        #expect(report.summary.failureCategoryCounts["oracle_execution_failed"] == 1)
        let result = try #require(report.caseResults.first)
        #expect(result.expectationMatched)
        #expect(result.oracleResult?.backendID == "missing-oracle")
        #expect(result.oracleResult?.agreementPassed == false)
        #expect(result.oracleResult?.readinessStatus == .blocked)
        #expect(result.oracleResult?.readinessDiagnostics.contains {
            $0.contains("Unsupported LVS backend: missing-oracle")
        } == true)
        #expect(result.oracleResult?.executionError?.contains("Unsupported LVS backend: missing-oracle") == true)
        #expect(result.failureReasons.contains("oracle_agreement_mismatch"))
        #expect(result.failureReasons.contains {
            $0.hasPrefix("oracle_execution_failed:")
        })
        #expect(result.oracleComparison?.passedMatched == false)
        #expect(result.oracleComparison?.activeErrorRuleIDsMatched == true)
        #expect(result.oracleComparison?.mismatchReasons.contains("passed_mismatch") == true)
        #expect(result.oracleComparison?.mismatchReasons.contains {
            $0.hasPrefix("oracle_execution_failed:")
        } == true)
        let classification = try #require(result.oracleComparison?.disagreementClassifications.first)
        #expect(classification.kind == .toolReadiness)
        #expect(classification.reasonCodes.contains("tool-readiness-blocked"))
        #expect(report.summary.disagreementClassCounts["toolReadiness"] == 1)
    }

    private func makeTemporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "DefaultLVSEngineTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func removeTemporaryDirectory(_ directory: URL) {
        do {
            try FileManager.default.removeItem(at: directory)
        } catch {
            Issue.record("Failed to remove temporary directory: \(error.localizedDescription)")
        }
    }

    private func artifact(_ id: String, in records: [LVSArtifactRecord]) throws -> LVSArtifactRecord {
        try #require(records.first { $0.id == id })
    }

    private func sha256(_ url: URL) throws -> String {
        let data = try Data(contentsOf: url)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func writeWaivers(_ waivers: LVSWaiverFile, to url: URL) throws {
        try writeJSON(waivers, to: url)
    }

    private func writeJSON<T: Encodable>(_ value: T, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(value)
        try data.write(to: url, options: [.atomic])
    }

    private struct StubLVSBackend: TestLVSCancellableBackend {
        let backendID = "stub"

        func run(_ request: LVSRequest) async throws -> LVSExecutionResult {
            guard request.layoutNetlistURL != nil else {
                throw LVSError.invalidInput("Stub LVS backend requires a layout netlist")
            }
            return try LVSExecutionResult.inProcess(
                request: request,
                result: LVSResult(
                    backendID: backendID,
                    toolName: "stub-lvs",
                    executionStatus: .completed,
                    verdict: .match,
                    readiness: .ready,
                    logPath: "/tmp/stub-lvs.log",
                    provenance: LVSToolProvenance(
                        executablePath: "/bin/stub-lvs",
                        pdkRoot: "/tmp/pdk",
                        setupFilePath: "/tmp/sky130A_setup.tcl",
                        driverScriptPath: "/tmp/lvs.tcl",
                        timeoutSeconds: request.options.timeoutSeconds
                    )
                )
            )
        }
    }

    private struct CleanStubLVSBackend: TestLVSCancellableBackend {
        let backendID = "clean-stub"

        func run(_ request: LVSRequest) async throws -> LVSExecutionResult {
            try LVSExecutionResult.inProcess(
                request: request,
                result: LVSResult(
                    backendID: backendID,
                    toolName: "clean-stub-lvs",
                    executionStatus: .completed,
                    verdict: .match,
                    readiness: .ready,
                    logPath: ""
                )
            )
        }
    }

    private struct WarningStubLVSBackend: TestLVSCancellableBackend {
        let backendID = "warning-stub"

        func run(_ request: LVSRequest) async throws -> LVSExecutionResult {
            try LVSExecutionResult.inProcess(
                request: request,
                result: LVSResult(
                    backendID: backendID,
                    toolName: "warning-stub-lvs",
                    executionStatus: .completed,
                    verdict: .match,
                    readiness: .ready,
                    logPath: "",
                    diagnostics: [
                        LVSDiagnostic(
                            severity: .warning,
                            message: "Primary backend reported a non-fatal normalization warning",
                            ruleID: "primary.warning",
                            category: "normalization",
                            rawLine: "PRIMARY_WARNING"
                        ),
                    ]
                )
            )
        }
    }

    private struct ViolationStubLVSBackend: TestLVSCancellableBackend {
        let blocked: Bool
        let backendID: String

        init(blocked: Bool = false) {
            self.blocked = blocked
            backendID = blocked ? "blocked-stub" : "violation-stub"
        }

        func run(_ request: LVSRequest) async throws -> LVSExecutionResult {
            try LVSExecutionResult.inProcess(
                request: request,
                result: LVSResult(
                    backendID: backendID,
                    toolName: "violation-stub-lvs",
                    executionStatus: .completed,
                    verdict: blocked ? .blocked : .mismatch,
                    readiness: blocked ? .blocked : .ready,
                    blockingReasons: blocked ? [
                        LVSBlockingReason(code: "external_verdict_missing", message: "Missing verdict.")
                    ] : [],
                    logPath: "",
                    diagnostics: [
                        LVSDiagnostic(
                            severity: .error,
                            message: "Oracle reports port mismatch",
                            ruleID: "oracle.port",
                            category: "portMismatch",
                            componentSignature: "inv:ports",
                            layoutPorts: ["out"],
                            schematicPorts: ["y"],
                            rawLine: "ORACLE_PORT",
                            layoutComponentName: "XINV_LAYOUT",
                            schematicComponentName: "XINV_SCHEMATIC"
                        ),
                    ]
                )
            )
        }
    }

    private struct StubNativeGDSLVSBackend: TestLVSCancellableBackend {
        let backendID = "native-gds"

        func run(_ request: LVSRequest) async throws -> LVSExecutionResult {
            guard request.layoutGDSURL != nil else {
                throw LVSError.invalidInput("Stub GDS LVS backend requires a layout")
            }
            guard request.layoutNetlistURL == nil else {
                throw LVSError.invalidInput("Stub GDS LVS backend should not receive extracted netlist")
            }
            guard request.technologyURL != nil else {
                throw LVSError.invalidInput("Stub GDS LVS backend requires technology")
            }
            return try LVSExecutionResult.inProcess(
                request: request,
                result: LVSResult(
                    backendID: backendID,
                    toolName: "stub-gds-lvs",
                    executionStatus: .completed,
                    verdict: .match,
                    readiness: .ready,
                    logPath: "",
                    provenance: LVSToolProvenance(
                        executablePath: "in-process",
                        pdkRoot: request.technologyURL?.path(percentEncoded: false) ?? "",
                        setupFilePath: "not-applicable",
                        driverScriptPath: "not-applicable",
                        timeoutSeconds: request.options.timeoutSeconds
                    )
                )
            )
        }
    }

    private struct WaiverStubLVSBackend: TestLVSCancellableBackend {
        let backendID = "waiver-stub"

        func run(_ request: LVSRequest) async throws -> LVSExecutionResult {
            guard request.layoutNetlistURL != nil else {
                throw LVSError.invalidInput("Waiver stub LVS backend requires a layout netlist")
            }
            return try LVSExecutionResult.inProcess(
                request: request,
                result: LVSResult(
                    backendID: backendID,
                    toolName: "waiver-stub-lvs",
                    executionStatus: .completed,
                    verdict: .mismatch,
                    readiness: .ready,
                    logPath: "",
                    diagnostics: [
                        LVSDiagnostic(
                            severity: .error,
                            message: "Component signature count differs",
                            ruleID: "LVS_COMPONENT_MISMATCH",
                            category: "componentCountMismatch",
                            componentSignature: "mos|nmos|out,in,vss,vss|",
                            layoutCount: 1,
                            schematicCount: 0,
                            rawLine: "signature=mos|nmos|out,in,vss,vss| layout=1 schematic=0"
                        ),
                    ]
                )
            )
        }
    }

    private struct SlowCancellableLVSBackend: LVSCancellableBackend {
        let backendID = "slow-cancellable"
        let cancellationProbe: CancellationProbe

        func run(_ request: LVSRequest) async throws -> LVSExecutionResult {
            try await run(request, cancellationCheck: nil)
        }

        func run(
            _ request: LVSRequest,
            cancellationCheck: LVSExecutionCancellationCheck?
        ) async throws -> LVSExecutionResult {
            await cancellationProbe.recordStart()
            do {
                try await Task.sleep(for: .seconds(1))
            } catch is CancellationError {
                await cancellationProbe.recordCancellation()
                throw LVSError.cancelled("Slow backend cancellation requested.")
            }
            if try await cancellationCheck?() == true {
                throw LVSError.cancelled("Slow backend cancellation requested.")
            }
            return try LVSExecutionResult.inProcess(
                request: request,
                result: LVSResult(
                    backendID: backendID,
                    toolName: "slow-cancellable",
                    executionStatus: .completed,
                    verdict: .match,
                    readiness: .ready,
                    logPath: ""
                )
            )
        }
    }

    private struct StubLayoutNetlistExtractor: LVSLayoutNetlistExtracting {
        func extractLayoutNetlist(
            gds: URL,
            topCell: String,
            into directory: URL,
            timeoutSeconds: Double
        ) async throws -> LVSLayoutNetlistExtractionResult {
            let outputURL = directory.appending(path: "\(topCell).extracted.spice")
            try Data().write(to: outputURL)
            let build = try LVSExecutionProvenance.currentExecutableDigest()
            let producer = try ProducerIdentity(
                kind: .tool,
                identifier: "stub-layout-netlist-extractor",
                version: "1.0.0",
                build: build
            )
            let input = try LocalArtifactReferencer().reference(
                ArtifactLocator(
                    location: try ArtifactLocation(fileURL: gds),
                    role: .input,
                    kind: .layout,
                    format: .gdsii
                )
            )
            let output = try LocalArtifactReferencer().reference(
                ArtifactLocator(
                    location: try ArtifactLocation(fileURL: outputURL),
                    role: .output,
                    kind: .netlist,
                    format: .spice
                )
            )
            let provenance = try ExecutionProvenance(
                    producer: producer,
                    inputs: [input],
                    invocation: ExecutionInvocation.inProcess(
                        entryPoint: "LVSRuntimeTests.StubLayoutNetlistExtractor.extractLayoutNetlist"
                    ),
                    environment: try ExecutionEnvironmentFingerprint(
                        platform: "test",
                        architecture: "test",
                        toolchain: "stub-layout-netlist-extractor-1.0.0",
                        environmentDigest: SHA256ContentDigester().digest(data: Data("test".utf8))
                    ),
                    startedAt: Date(timeIntervalSince1970: 1),
                    completedAt: Date(timeIntervalSince1970: 2)
                )
            let binding = try LVSArtifactBinding.local(
                logicalID: "layout-netlist",
                reference: output,
                fileURL: outputURL,
                producer: producer
            )
            return try LVSLayoutNetlistExtractionResult(
                netlist: binding,
                provenance: provenance
            )
        }
    }

    private struct FailingLayoutNetlistExtractor: LVSLayoutNetlistExtracting {
        func extractLayoutNetlist(
            gds: URL,
            topCell: String,
            into directory: URL,
            timeoutSeconds: Double
        ) async throws -> LVSLayoutNetlistExtractionResult {
            throw LVSError.backendFailed("Extractor should not be called")
        }
    }
}
