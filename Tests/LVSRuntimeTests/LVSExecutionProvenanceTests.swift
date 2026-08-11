import CircuiteFoundation
import Foundation
import LVSCore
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
