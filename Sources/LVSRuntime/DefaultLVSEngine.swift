import CircuiteFoundation
import CircuiteFoundationFileSystem
import CircuiteFoundationFoundation
import Foundation
import LVSCore
import LVSNative
import LVSAdapters
import LVSExtractionAdapters
import LVSPersistence

public struct DefaultLVSEngine: LVSExecuting {
    private let backends: [String: any LVSCancellableBackend]
    private let layoutNetlistExtractor: (any LVSLayoutNetlistExtracting)?
    private let store: any LVSArtifactPersisting

    public init(
        backend: (any LVSCancellableBackend)? = NetgenLVSAdapter.locate(),
        layoutNetlistExtractor: (any LVSLayoutNetlistExtracting)? = MagicLayoutNetlistExtractor.locate(),
        store: any LVSArtifactPersisting = LVSArtifactStore()
    ) {
        var backends: [any LVSCancellableBackend] = [NativeLVSBackend(), LayoutGDSLVSBackend()]
        if let backend {
            backends.append(backend)
        }
        self.init(backends: backends, layoutNetlistExtractor: layoutNetlistExtractor, store: store)
    }

    public init(
        backends: [any LVSCancellableBackend],
        layoutNetlistExtractor: (any LVSLayoutNetlistExtracting)? = MagicLayoutNetlistExtractor.locate(),
        store: any LVSArtifactPersisting = LVSArtifactStore()
    ) {
        var backendsByID: [String: any LVSCancellableBackend] = [:]
        for backend in backends {
            backendsByID[backend.backendID] = backend
        }
        self.backends = backendsByID
        self.layoutNetlistExtractor = layoutNetlistExtractor
        self.store = store
    }

    public func run(_ request: LVSRequest) async throws -> LVSExecutionResult {
        try await run(request, cancellationCheck: nil)
    }

    public func run(
        _ request: LVSRequest,
        cancellationCheck: LVSExecutionCancellationCheck?
    ) async throws -> LVSExecutionResult {
        var executionRequest = request
        do {
            if backends[request.backendSelection.backendID] != nil {
                executionRequest = try requestWithBoundInputArtifacts(request)
            }
            return try await runAttempt(request, executionRequest: executionRequest, cancellationCheck: cancellationCheck)
        } catch {
            if let directory = request.workingDirectory,
               shouldPersistFailure(error) {
                do {
                    try persistFailedAttempt(error, request: executionRequest, directory: directory)
                } catch let persistenceError {
                    throw LVSError.executionAndEvidencePersistenceFailed(
                        execution: error.localizedDescription,
                        evidencePersistence: persistenceError.localizedDescription
                    )
                }
            }
            throw error
        }
    }

    private func shouldPersistFailure(_ error: any Error) -> Bool {
        if error is CancellationError {
            return true
        }
        guard let lvsError = error as? LVSError else {
            return true
        }
        switch lvsError {
        case .cancelled, .timedOut, .resourceLimitExceeded, .backendUnavailable, .backendFailed:
            return true
        case .invalidInput, .artifactWriteFailed, .waiverApplicationFailed, .unscopedWaiver,
             .invalidWaiver, .executionAndEvidencePersistenceFailed:
            return false
        }
    }

    private func persistFailedAttempt(
        _ error: any Error,
        request: LVSRequest,
        directory: URL
    ) throws {
        // Keep the original evidence on cancellation. Recapturing can fail in
        // a cancelled task or record inputs changed after the attempt.
        let request = if request.executionInputBindings.isEmpty {
            try requestWithBoundInputArtifacts(request)
        } else {
            request
        }
        let startedAt = Date()
        let failure = failureContract(for: error)
        let diagnostic = LVSDiagnostic(
            severity: .error,
            message: error.localizedDescription,
            ruleID: failure.reason.code,
            category: "executionReadiness",
            suggestedFix: "Inspect the retained request, execution provenance, and blocking reason before resuming.",
            rawLine: error.localizedDescription,
            waiverDisposition: .nonWaivable
        )
        let result = LVSResult(
            backendID: request.backendSelection.backendID,
            toolName: "LVSRuntime",
            executionStatus: failure.status,
            verdict: .blocked,
            readiness: .blocked,
            blockingReasons: [failure.reason],
            logPath: "",
            diagnostics: [diagnostic]
        )
        let inputs = request.executionInputArtifacts
        let provenance = try LVSExecutionProvenance.make(
            request: request,
            result: result,
            implementationID: "lvsengine-runtime",
            implementationVersion: LVSExecutionProvenance.nativeImplementationVersion,
            implementationBuild: LVSExecutionProvenance.currentExecutableDigest(),
            captureInputFiles: false,
            inputArtifacts: inputs,
            invocation: ExecutionInvocation.inProcess(
                entryPoint: "LVSRuntime.DefaultLVSEngine.run"
            ),
            startedAt: startedAt,
            completedAt: Date()
        )
        _ = try store.save(
            LVSExecutionResult(
                request: request,
                result: result,
                provenance: provenance
            ),
            to: directory
        )
    }

    private func failureContract(
        for error: any Error
    ) -> (status: LVSExecutionStatus, reason: LVSBlockingReason) {
        let code: String
        let status: LVSExecutionStatus
        if let lvsError = error as? LVSError {
            switch lvsError {
            case .cancelled:
                code = "execution_cancelled"
                status = .cancelled
            case .timedOut:
                code = "execution_timed_out"
                status = .timedOut
            case .resourceLimitExceeded:
                code = "execution_resource_limit_exceeded"
                status = .failed
            case .invalidInput:
                code = "execution_invalid_input"
                status = .failed
            case .backendUnavailable:
                code = "execution_backend_unavailable"
                status = .failed
            case .backendFailed:
                code = "execution_backend_failed"
                status = .failed
            case .artifactWriteFailed:
                code = "execution_artifact_write_failed"
                status = .failed
            case .waiverApplicationFailed, .unscopedWaiver, .invalidWaiver:
                code = "execution_waiver_failed"
                status = .failed
            case .executionAndEvidencePersistenceFailed:
                code = "execution_evidence_persistence_failed"
                status = .failed
            }
        } else if error is CancellationError {
            code = "execution_cancelled"
            status = .cancelled
        } else {
            code = "execution_failed"
            status = .failed
        }
        return (
            status,
            LVSBlockingReason(code: code, message: error.localizedDescription)
        )
    }

    private func runAttempt(
        _ request: LVSRequest,
        executionRequest: LVSRequest,
        cancellationCheck: LVSExecutionCancellationCheck?
    ) async throws -> LVSExecutionResult {
        let backendID = request.backendSelection.backendID
        guard let backend = backends[backendID] else {
            throw LVSError.backendUnavailable("Unsupported LVS backend: \(request.backendSelection.backendID)")
        }

        let artifactDirectory = request.workingDirectory ?? FileManager.default.temporaryDirectory
        if backendID == "native-gds" {
            guard request.layoutGDSURL != nil else {
                throw LVSError.invalidInput("native-gds LVS requires layoutGDSURL")
            }
            var directResult = try await runBackend(
                backend,
                request: executionRequest,
                cancellationCheck: cancellationCheck
            )
            directResult = LVSExecutionResult(
                request: request,
                comparisonRequest: directResult.comparisonRequest,
                result: directResult.result,
                extractedLayoutNetlistURL: directResult.extractedLayoutNetlistURL,
                waiverReport: directResult.waiverReport,
                devicePolicyReport: directResult.devicePolicyReport,
                reportURL: directResult.reportURL,
                artifactManifestURL: directResult.artifactManifestURL,
                correspondence: directResult.correspondence,
                correspondenceURL: directResult.correspondenceURL,
                extractionReportURL: directResult.extractionReportURL,
                transformLedgerURL: directResult.transformLedgerURL,
                extractionEvidence: directResult.extractionEvidence,
                layoutNetlistExtraction: directResult.layoutNetlistExtraction,
                provenance: directResult.provenance
            )
            directResult = try applyWaivers(to: directResult)
            if let directory = request.workingDirectory {
                let artifacts = try store.save(directResult, to: directory)
                directResult = LVSExecutionResult(
                    request: directResult.request,
                    comparisonRequest: directResult.comparisonRequest,
                    result: directResult.result,
                    extractedLayoutNetlistURL: directResult.extractedLayoutNetlistURL,
                    waiverReport: directResult.waiverReport,
                    devicePolicyReport: directResult.devicePolicyReport,
                    reportURL: artifacts.reportURL,
                    artifactManifestURL: artifacts.manifestURL,
                    correspondence: directResult.correspondence,
                    correspondenceURL: artifacts.correspondenceURL,
                    extractionReportURL: directResult.extractionReportURL,
                    transformLedgerURL: directResult.transformLedgerURL,
                    extractionEvidence: directResult.extractionEvidence,
                    layoutNetlistExtraction: directResult.layoutNetlistExtraction,
                    provenance: directResult.provenance
                )
            }
            return directResult
        }

        let executionInputBindings = executionRequest.executionInputBindings
        let (layoutNetlistURL, layoutNetlistExtraction) = try await resolveLayoutNetlist(
            request: request,
            artifactDirectory: artifactDirectory,
            sourceInputBindings: executionInputBindings,
            cancellationCheck: cancellationCheck
        )
        let comparisonInputBindings = executionInputBindings
            + [layoutNetlistExtraction?.netlist].compactMap { $0 }
        let comparisonInputs = LVSRequest(
            layoutNetlistURL: layoutNetlistURL,
            layoutGDSURL: request.layoutGDSURL,
            layoutFormat: request.layoutFormat,
            schematicNetlistURL: request.schematicNetlistURL,
            topCell: request.topCell,
            technologyURL: request.technologyURL,
            extractionProfileURL: request.extractionProfileURL,
            extractionDeckURL: request.extractionDeckURL,
            processProfileID: request.processProfileID,
            waiverURL: request.waiverURL,
            modelEquivalenceURL: request.modelEquivalenceURL,
            terminalEquivalenceURL: request.terminalEquivalenceURL,
            devicePolicyURL: request.devicePolicyURL,
            workingDirectory: request.workingDirectory,
            backendSelection: request.backendSelection,
            options: request.options,
            executionInputBindings: comparisonInputBindings
        )
        let comparisonRequest = if layoutNetlistExtraction != nil {
            try requestWithBoundInputArtifacts(comparisonInputs)
        } else {
            comparisonInputs
        }
        var result = try await runBackend(
            backend,
            request: comparisonRequest,
            cancellationCheck: cancellationCheck
        )
        result = try applyWaivers(to: result)
        if !LVSExecutionProvenance.verifyInputBindings(executionInputBindings, for: request) {
            throw LVSError.backendFailed(
                "An LVS input artifact changed during layout extraction or comparison."
            )
        }
        result = LVSExecutionResult(
            request: request,
            comparisonRequest: comparisonRequest,
            result: result.result,
            extractedLayoutNetlistURL: layoutNetlistExtraction == nil ? nil : layoutNetlistURL,
            waiverReport: result.waiverReport,
            devicePolicyReport: result.devicePolicyReport,
            reportURL: result.reportURL,
            artifactManifestURL: result.artifactManifestURL,
            correspondence: result.correspondence,
            correspondenceURL: result.correspondenceURL,
            extractionReportURL: result.extractionReportURL,
            transformLedgerURL: result.transformLedgerURL,
            extractionEvidence: result.extractionEvidence,
            layoutNetlistExtraction: layoutNetlistExtraction,
            provenance: result.provenance
        )
        if let directory = request.workingDirectory {
            let artifacts = try store.save(result, to: directory)
            result = LVSExecutionResult(
                request: result.request,
                comparisonRequest: result.comparisonRequest,
                result: result.result,
                extractedLayoutNetlistURL: result.extractedLayoutNetlistURL,
                waiverReport: result.waiverReport,
                devicePolicyReport: result.devicePolicyReport,
                reportURL: artifacts.reportURL,
                artifactManifestURL: artifacts.manifestURL,
                correspondence: result.correspondence,
                correspondenceURL: artifacts.correspondenceURL,
                extractionReportURL: result.extractionReportURL,
                transformLedgerURL: result.transformLedgerURL,
                extractionEvidence: result.extractionEvidence,
                layoutNetlistExtraction: result.layoutNetlistExtraction,
                provenance: result.provenance
            )
        }
        return result
    }

    private func requestWithBoundInputArtifacts(_ request: LVSRequest) throws -> LVSRequest {
        let bindings = try LVSExecutionProvenance.captureInputBindings(for: request)
        guard bindings != request.executionInputBindings else {
            return request
        }
        return LVSRequest(
            layoutNetlistURL: request.layoutNetlistURL,
            layoutGDSURL: request.layoutGDSURL,
            layoutFormat: request.layoutFormat,
            schematicNetlistURL: request.schematicNetlistURL,
            topCell: request.topCell,
            technologyURL: request.technologyURL,
            extractionProfileURL: request.extractionProfileURL,
            extractionDeckURL: request.extractionDeckURL,
            processProfileID: request.processProfileID,
            waiverURL: request.waiverURL,
            modelEquivalenceURL: request.modelEquivalenceURL,
            terminalEquivalenceURL: request.terminalEquivalenceURL,
            devicePolicyURL: request.devicePolicyURL,
            workingDirectory: request.workingDirectory,
            backendSelection: request.backendSelection,
            options: request.options,
            executionInputBindings: bindings
        )
    }

    private func runBackend(
        _ backend: any LVSCancellableBackend,
        request: LVSRequest,
        cancellationCheck: LVSExecutionCancellationCheck?
    ) async throws -> LVSExecutionResult {
        guard request.options.timeoutSeconds.isFinite,
              request.options.timeoutSeconds > 0 else {
            throw LVSError.invalidInput("LVS timeoutSeconds must be positive finite seconds.")
        }
        let result = try await LVSBackendDeadlineRace().run(
            timeoutSeconds: request.options.timeoutSeconds,
            timeoutError: LVSError.timedOut(
                "Backend \(backend.backendID) exceeded \(request.options.timeoutSeconds) seconds."
            )
        ) {
            try await backend.run(
                request,
                cancellationCheck: cancellationCheck
            )
        }
        guard result.result.backendID == backend.backendID else {
            throw LVSError.backendFailed(
                "Backend '\(backend.backendID)' returned result backend ID '\(result.result.backendID)'."
            )
        }
        let expectedImplementationID = LVSExecutionProvenance.implementationID(for: backend.backendID)
        let producer = result.provenance.producer
        let expectedImplementationVersion: String
        let expectedImplementationBuild: String
        if let netgen = backend as? NetgenLVSAdapter {
            expectedImplementationVersion = netgen.toolchain.toolVersion
            expectedImplementationBuild = try netgen.currentExecutableDigest()
        } else {
            expectedImplementationVersion = LVSExecutionProvenance.implementationVersion(
                for: backend.backendID
            )
            expectedImplementationBuild = try LVSExecutionProvenance.currentExecutableDigest()
        }
        guard producer.kind == .engine,
              producer.identifier == expectedImplementationID,
              producer.version == expectedImplementationVersion,
              producer.build == expectedImplementationBuild else {
            throw LVSError.backendFailed(
                "Backend '\(backend.backendID)' returned an execution producer that does not match its implementation identity and executable digest."
            )
        }
        guard result.provenance.invocation != nil,
              result.provenance.environment != nil else {
            throw LVSError.backendFailed(
                "Backend '\(backend.backendID)' returned incomplete execution provenance."
            )
        }
        if !request.executionInputArtifacts.isEmpty,
           result.provenance.inputs != request.executionInputArtifacts {
            throw LVSError.backendFailed(
                "Backend '\(backend.backendID)' returned execution provenance for different input artifacts."
            )
        }
        return result
    }

    private func resolveLayoutNetlist(
        request: LVSRequest,
        artifactDirectory: URL,
        sourceInputBindings: [LVSArtifactBinding],
        cancellationCheck: LVSExecutionCancellationCheck?
    ) async throws -> (
        layoutNetlistURL: URL,
        extraction: LVSLayoutNetlistExtractionResult?
    ) {
        if let existing = request.layoutNetlistURL {
            return (existing, nil)
        }
        if let layoutGDSURL = request.layoutGDSURL {
            guard let layoutNetlistExtractor else {
                throw LVSError.backendUnavailable("LVS layout netlist extractor was not located")
            }
            let extraction = try await layoutNetlistExtractor.extractLayoutNetlist(
                gds: layoutGDSURL,
                topCell: request.topCell,
                into: artifactDirectory,
                timeoutSeconds: request.options.timeoutSeconds,
                cancellationCheck: cancellationCheck
            )
            try validateLayoutNetlistExtraction(
                extraction,
                sourceInputBindings: sourceInputBindings,
                request: request
            )
            return (try extraction.netlistFileURL(), extraction)
        }
        throw LVSError.invalidInput("LVS requires layoutNetlistURL or layoutGDSURL")
    }

    private func validateLayoutNetlistExtraction(
        _ extraction: LVSLayoutNetlistExtractionResult,
        sourceInputBindings: [LVSArtifactBinding],
        request: LVSRequest
    ) throws {
        let producer = extraction.provenance.producer
        let sourceInputArtifacts = sourceInputBindings.map(\.reference)
        guard extraction.netlist.reference.descriptor.role == .output,
              extraction.netlist.reference.kind == .netlist,
              extraction.netlist.reference.format == .spice,
              extraction.netlist.producer == producer,
              producer.kind == .tool,
              producer.build?.count == 64,
              extraction.provenance.invocation != nil,
              extraction.provenance.environment != nil,
              LVSExecutionProvenance.verifyInputBindings(sourceInputBindings, for: request),
              extraction.provenance.inputs.contains(where: {
                  sourceInputArtifacts.contains($0) && $0.kind == .layout
              }),
              extraction.netlist.verifyLocalContent() else {
            throw LVSError.backendFailed(
                "Layout netlist extraction returned incomplete or unverifiable producer lineage."
            )
        }
    }

    private func applyWaivers(to executionResult: LVSExecutionResult) throws -> LVSExecutionResult {
        guard let waiverURL = executionResult.request.waiverURL else {
            return executionResult
        }
        let waiverFile = try loadWaiverFile(from: waiverURL)
        let reviewer = LVSWaiverReviewer()
        let review = try reviewer.review(
            diagnostics: executionResult.result.diagnostics,
            waiverFile: waiverFile,
            waiverPolicyPath: waiverURL.path(percentEncoded: false)
        )
        let diagnostics = try reviewer.reviewedDiagnostics(
            diagnostics: executionResult.result.diagnostics,
            waiverFile: waiverFile
        )
        let result = LVSResult(
            backendID: executionResult.result.backendID,
            toolName: executionResult.result.toolName,
            executionStatus: executionResult.result.executionStatus,
            verdict: executionResult.result.verdict,
            readiness: executionResult.result.readiness,
            blockingReasons: executionResult.result.blockingReasons,
            logPath: executionResult.result.logPath,
            diagnostics: diagnostics,
            provenance: executionResult.result.provenance
        )
        return LVSExecutionResult(
            request: executionResult.request,
            comparisonRequest: executionResult.comparisonRequest,
            result: result,
            extractedLayoutNetlistURL: executionResult.extractedLayoutNetlistURL,
            waiverReport: review.applicationReport,
            devicePolicyReport: executionResult.devicePolicyReport,
            reportURL: executionResult.reportURL,
            artifactManifestURL: executionResult.artifactManifestURL,
            correspondence: executionResult.correspondence,
            correspondenceURL: executionResult.correspondenceURL,
            extractionReportURL: executionResult.extractionReportURL,
            transformLedgerURL: executionResult.transformLedgerURL,
            extractionEvidence: executionResult.extractionEvidence,
            layoutNetlistExtraction: executionResult.layoutNetlistExtraction,
            provenance: executionResult.provenance
        )
    }

    private func loadWaiverFile(from url: URL) throws -> LVSWaiverFile {
        do {
            let data = try Data(contentsOf: url)
            let file = try JSONDecoder().decode(LVSWaiverFile.self, from: data)
            let ids = file.waivers.map(\.id)
            guard Set(ids).count == ids.count else {
                throw LVSError.waiverApplicationFailed("Waiver IDs must be unique.")
            }
            return file
        } catch let error as LVSError {
            throw error
        } catch {
            throw LVSError.waiverApplicationFailed(error.localizedDescription)
        }
    }
}
