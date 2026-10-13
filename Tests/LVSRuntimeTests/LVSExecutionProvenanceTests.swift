import CircuiteFoundation
import Foundation
import LVSCore
import LVSRuntime
import LVSPersistence
import Testing

@Suite("LVS execution provenance")
struct LVSExecutionProvenanceTests {
    @Test func rejectsInputChangedAfterExecutionSnapshot() throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let layoutURL = directory.appending(path: "layout.spice")
        let schematicURL = directory.appending(path: "schematic.spice")
        try Data("layout".utf8).write(to: layoutURL)
        try Data("schematic".utf8).write(to: schematicURL)
        let request = LVSRequest(
            layoutNetlistURL: layoutURL,
            schematicNetlistURL: schematicURL,
            topCell: "top",
            backendSelection: LVSBackendSelection(backendID: "native")
        )
        let inputs = try LVSExecutionProvenance.captureInputArtifacts(for: request)
        try Data("changed-schematic".utf8).write(to: schematicURL, options: .atomic)
        let result = LVSResult(
            backendID: "native",
            toolName: "NativeLVS",
            executionStatus: .completed,
            verdict: .match,
            readiness: .ready,
            logPath: ""
        )

        #expect(throws: LVSError.backendFailed(
            "An LVS input artifact changed during execution."
        )) {
            _ = try LVSExecutionProvenance.make(
                request: request,
                result: result,
                inputArtifacts: inputs,
                invocation: ExecutionInvocation.inProcess(entryPoint: "test"),
                startedAt: Date(timeIntervalSince1970: 1),
                completedAt: Date(timeIntervalSince1970: 2)
            )
        }
    }

    @Test func suppliedBindingsCannotBypassContentVerification() throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let layoutURL = directory.appending(path: "layout.spice")
        let schematicURL = directory.appending(path: "schematic.spice")
        try Data("layout".utf8).write(to: layoutURL)
        try Data("schematic".utf8).write(to: schematicURL)
        let unboundRequest = LVSRequest(
            layoutNetlistURL: layoutURL,
            schematicNetlistURL: schematicURL,
            topCell: "top",
            backendSelection: LVSBackendSelection(backendID: "native")
        )
        let bindings = try LVSExecutionProvenance.captureInputBindings(for: unboundRequest)
        let boundRequest = LVSRequest(
            layoutNetlistURL: layoutURL,
            schematicNetlistURL: schematicURL,
            topCell: "top",
            backendSelection: LVSBackendSelection(backendID: "native"),
            executionInputBindings: bindings
        )
        try Data("changed-schematic".utf8).write(to: schematicURL, options: .atomic)

        #expect(throws: LVSError.self) {
            _ = try LVSExecutionProvenance.captureInputBindings(for: boundRequest)
        }
    }

    @Test func relocationKeepsIdentityAndChangesAvailability() throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let firstURL = directory.appending(path: "first.spice")
        let secondURL = directory.appending(path: "second.spice")
        let content = Data("same-content".utf8)
        try content.write(to: firstURL)
        try content.write(to: secondURL)
        let firstRequest = LVSRequest(
            layoutNetlistURL: firstURL,
            schematicNetlistURL: firstURL,
            topCell: "top",
            backendSelection: LVSBackendSelection(backendID: "native")
        )
        let secondRequest = LVSRequest(
            layoutNetlistURL: secondURL,
            schematicNetlistURL: secondURL,
            topCell: "top",
            backendSelection: LVSBackendSelection(backendID: "native")
        )
        let first = try LVSExecutionProvenance.captureInputBindings(for: firstRequest)
        let second = try LVSExecutionProvenance.captureInputBindings(for: secondRequest)

        #expect(first.map(\.reference) == second.map(\.reference))
        #expect(first.map(\.availability) != second.map(\.availability))
    }
}


extension LVSExecutionProvenanceTests {
    @Test func nativeGateBindsIncludedSourceAndRejectsItsDrift() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "lvs-source-gate-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { do { try FileManager.default.removeItem(at: root) } catch { Issue.record(error) } }
        let source = root.appending(path: "top.spice")
        let included = root.appending(path: "included.spice")
        try Data(".include \"included.spice\"\n".utf8).write(to: source)
        try Data(".subckt TOP a b\nR1 a b 1k\n.ends\n".utf8).write(to: included)
        let request = LVSRequest(layoutNetlistURL: source, schematicNetlistURL: source,
            topCell: "TOP", backendSelection: .init(backendID: "native"))
        let bindings = try LVSExecutionProvenance.captureInputBindings(for: request)
        #expect(bindings.contains { $0.matchesLocalFileURL(included) })
        try Data(".subckt TOP a b\nR1 a b 2k\n.ends\n".utf8).write(to: included)
        #expect(!LVSExecutionProvenance.verifyInputBindings(bindings, for: request))
    }
}


extension LVSExecutionProvenanceTests {
    @Test func nativeGateRetainedClosureReplaysWithoutOriginalsAndRejectsTamper() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "lvs-replay-gate-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { do { try FileManager.default.removeItem(at: root) } catch { Issue.record(error) } }
        let source = root.appending(path: "top.spice")
        let included = root.appending(path: "included.spice")
        try Data(".include \"included.spice\"\n".utf8).write(to: source)
        try Data(".subckt TOP a b\nR1 a b 1k\n.ends\n".utf8).write(to: included)
        let execution = try await DefaultLVSEngine(backend: nil, layoutNetlistExtractor: nil).run(
            LVSRequest(layoutNetlistURL: source, schematicNetlistURL: source, topCell: "TOP",
                workingDirectory: root, backendSelection: .init(backendID: "native")))
        #expect(execution.result.passed)
        let manifestURL = try #require(execution.artifactManifestURL)
        let retainedRoot = root.appending(path: "retained-root.spice")
        try Data(contentsOf: source).write(to: retainedRoot)
        #expect(throws: LVSError.self) {
            try LVSSPICEDocumentLoader(sourceMaterializations: [source.resolvingSymlinksInPath(): retainedRoot])
                .load(url: source)
        }
        try FileManager.default.removeItem(at: source)
        try FileManager.default.removeItem(at: included)
        let store = LVSArtifactStore()
        let replay = try store.loadRetainedSPICESource(manifestURL: manifestURL, inputID: "input-schematic-netlist")
        #expect(replay.text.contains("R1 a b 1k"))
        #expect(replay.sourceURLs.count == 2)
        let manifest = try JSONDecoder().decode(LVSArtifactManifest.self, from: Data(contentsOf: manifestURL))
        let dependency = try #require(manifest.inputs.first { $0.kind == .sourceDependency })
        let retained = root.appending(path: dependency.path)
        try Data("tampered".utf8).write(to: retained)
        #expect(throws: LVSError.self) {
            try store.loadRetainedSPICESource(manifestURL: manifestURL, inputID: "input-schematic-netlist")
        }
    }

    @Test func nativeGateFailedPublicationLeavesNoPublishedReport() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "lvs-publication-gate-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { do { try FileManager.default.removeItem(at: root) } catch { Issue.record(error) } }
        let source = root.appending(path: "top.spice")
        try Data(".subckt TOP a b\nR1 a b 1k\n.ends\n".utf8).write(to: source)
        let execution = try await DefaultLVSEngine(backend: nil, layoutNetlistExtractor: nil).run(
            LVSRequest(layoutNetlistURL: source, schematicNetlistURL: source, topCell: "TOP",
                workingDirectory: root, backendSelection: .init(backendID: "native")))
        let failedDirectory = root.appending(path: "failed-publication")
        try Data("modified-source".utf8).write(to: source)
        #expect(throws: LVSError.self) { try LVSArtifactStore().save(execution, to: failedDirectory) }
        let files = try FileManager.default.contentsOfDirectory(atPath: failedDirectory.path)
        #expect(!files.contains { $0.hasPrefix("lvs-report-") || $0.hasPrefix("lvs-artifact-manifest-") })
    }
}
