import Foundation
import Testing
import LVSCore
import LVSNative

/// Proves that native comparison reports facts and applied limits, never a change to make.
@Suite("Native LVS tool and agent responsibility")
struct NativeLVSResponsibilityTests {
    @Test func mismatchReportsContainFactsWithoutProposals() async throws {
        let devices = """
        M1 out in vdd vdd pmos W=1u L=0.15u
        M2 out in vss vss nmos W=1u L=0.15u
        """
        let layout = netlist(ports: "in out vdd vss", devices: devices)
        let port = try await compare(layout, netlist(ports: "in out vss vdd", devices: devices))
        let portFact = try #require(port.diagnostics.first { $0.ruleID == "LVS_PORT_MISMATCH" })
        #expect(portFact.layoutPorts == ["in", "out", "vdd", "vss"])
        #expect(portFact.schematicPorts == ["in", "out", "vss", "vdd"])

        let model = try await compare(
            layout, netlist(ports: "in out vdd vss", devices: devices.replacingOccurrences(of: "nmos", with: "other"))
        )
        #expect(model.diagnostics.contains { $0.ruleID == "LVS_MODEL_MISMATCH" && !$0.rawLine.isEmpty })

        let parameter = try await compare(
            layout, netlist(ports: "in out vdd vss", devices: devices.replacingOccurrences(of: "nmos W=1u", with: "nmos W=2u"))
        )
        #expect(parameter.diagnostics.contains { $0.ruleID == "LVS_PARAMETER_MISMATCH" && !$0.rawLine.isEmpty })

        let count = try await compare(
            layout, netlist(ports: "in out vdd vss", devices: devices + "\nM3 out in vss vss nmos W=1u L=0.15u")
        )
        #expect(!count.diagnostics.isEmpty)

        for result in [port, model, parameter, count] {
            #expect(result.verdict == .mismatch)
            #expect(result.diagnostics.contains { $0.severity == .error && !$0.message.isEmpty })
            #expect(try ProposalKeyScanner.proposalKeys(in: result).isEmpty)
        }
    }

    @Test func blockedSearchReportsAppliedLimits() async throws {
        let inverter = netlist(
            ports: "in out vdd vss",
            devices: "M1 out in vdd vdd pmos W=1u L=0.15u\nM2 out in vss vss nmos W=1u L=0.15u"
        )
        let result = try await compare(
            inverter, inverter,
            options: LVSOptions(timeoutSeconds: 7, maximumSearchStates: 11, maximumSearchDepth: 1, maximumWorkingSetBytes: 1_048_576)
        )

        #expect(result.verdict == .blocked)
        #expect(result.blockingReasons.map(\.code) == ["match_depth_budget_exceeded"])
        let diagnostic = try #require(result.diagnostics.first { $0.ruleID == "LVS_GRAPH_MATCH_BLOCKED" })
        #expect(diagnostic.rawLine == "reasons=match_depth_budget_exceeded states=0 maximumSearchStates=11 "
            + "maximumSearchDepth=1 maximumWorkingSetBytes=1048576 timeoutSeconds=7.0")
        #expect(try ProposalKeyScanner.proposalKeys(in: result).isEmpty)
    }

    private func netlist(ports: String, devices: String) -> String {
        ".subckt inv \(ports)\n\(devices)\n.ends inv\n"
    }

    private func compare(
        _ layout: String,
        _ schematic: String,
        options: LVSOptions = LVSOptions()
    ) async throws -> LVSResult {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "lvs-responsibility-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer {
            do {
                try FileManager.default.removeItem(at: root)
            } catch {
                Issue.record("Could not remove \(root.path()): \(error)")
            }
        }
        let layoutURL = root.appending(path: "layout.spice")
        let schematicURL = root.appending(path: "schematic.spice")
        try layout.write(to: layoutURL, atomically: true, encoding: .utf8)
        try schematic.write(to: schematicURL, atomically: true, encoding: .utf8)
        return try await NativeLVSBackend().run(LVSRequest(
            layoutNetlistURL: layoutURL,
            schematicNetlistURL: schematicURL,
            topCell: "inv",
            backendSelection: LVSBackendSelection(backendID: "native"),
            options: options
        )).result
    }
}
