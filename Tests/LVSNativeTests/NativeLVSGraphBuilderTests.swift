import Foundation
import LVSGraph
import LVSMatching
import LVSCore
import LVSNetlistParsing
@testable import LVSNative
import Testing

struct NativeLVSGraphBuilderTests {
    @Test
    func derivesCanonicalOccurrenceTreeFromFlattenedComponentNames() throws {
        let netlist = NativeLVSNetlist(
            topCell: "top",
            ports: ["in", "out"],
            components: [
                NativeLVSNetlistComponent(
                    name: "X0/X1/M0",
                    kind: "mos",
                    pins: ["out", "in", "vss", "vss"],
                    model: "nmos"
                ),
                NativeLVSNetlistComponent(
                    name: "X0/X2/R0",
                    kind: "resistor",
                    pins: ["out", "vss"],
                    model: "1k"
                ),
            ]
        )

        let graph = try NativeLVSGraphBuilder().build(
            netlist: netlist,
            modelEquivalence: [:],
            terminalEquivalence: LVSTerminalEquivalenceResolver.defaultSPICEPrimitive(),
            parameterPolicy: .empty,
            maximumObjectCount: 100,
            sharedGlobalNetNames: []
        )

        #expect(graph.occurrences.map(\.instancePath) == ["X0", "X0/X1", "X0/X2"])
        #expect(graph.occurrences.map(\.depth) == [1, 2, 2])
        #expect(graph.occurrences[0].parentOccurrenceID == nil)
        #expect(graph.occurrences[1].parentOccurrenceID == "spice-occurrence:X0")
        #expect(graph.occurrences[2].parentOccurrenceID == "spice-occurrence:X0")
    }
}

extension NativeLVSGraphBuilderTests {
    private func boundNetlist(_ bindings: [String: String]) -> NativeLVSNetlist {
        NativeLVSNetlist(topCell: "TOP", ports: ["d", "alias_d", "s"], portNetBindings: bindings,
            components: [.init(name: "R1", kind: "resistor", pins: ["d", "s"], model: "1k")])
    }

    private func boundGraph(_ netlist: NativeLVSNetlist, limit: Int = 100) throws -> LVSGraph {
        try NativeLVSGraphBuilder().build(netlist: netlist, modelEquivalence: [:],
            terminalEquivalence: LVSTerminalEquivalenceResolver.defaultSPICEPrimitive(),
            parameterPolicy: .empty, maximumObjectCount: limit, sharedGlobalNetNames: [])
    }

    @Test func nativeGatePortBindingsRoundtripAndLegacyDecode() throws {
        let value = boundNetlist(["alias_d": "d"])
        let encoded = try JSONEncoder().encode(value)
        #expect(try JSONDecoder().decode(NativeLVSNetlist.self, from: encoded) == value)
        var legacy = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        legacy.removeValue(forKey: "portNetBindings")
        let decoded = try JSONDecoder().decode(NativeLVSNetlist.self,
            from: JSONSerialization.data(withJSONObject: legacy))
        #expect(decoded.portNetBindings.isEmpty)
        #expect(try boundGraph(decoded).ports[0].netID != boundGraph(decoded).ports[1].netID)
    }

    @Test func nativeGatePortBindingsPreserveAliasesAndDetectTamperedConnectivity() throws {
        let alias = try boundGraph(boundNetlist(["alias_d": "d"]))
        #expect(alias.ports[0].netID == alias.ports[1].netID)
        #expect(try LVSGraphMatcher().match(layout: alias, schematic: alias, budget: LVSMatchBudget()).status == .matched)
        let altered = try boundGraph(boundNetlist(["alias_d": "s"]))
        let comparison = try LVSGraphMatcher().match(layout: alias, schematic: altered, budget: LVSMatchBudget())
        #expect(comparison.status == .mismatched)
        #expect(comparison.reasonCodes.contains("port_connectivity_mismatch"))
    }

    @Test func nativeGateInvalidPortBindingsAndObjectBudgetRefuse() throws {
        for bindings in [["unknown": "d"], ["alias_d": ""], ["alias_d": "bad net"],
            ["alias_d": "d", "ALIAS_D": "s"]] {
            #expect(throws: LVSError.self) { try boundGraph(boundNetlist(bindings)) }
        }
        #expect(throws: LVSError.self) { try boundGraph(boundNetlist(["alias_d": "d"]), limit: 1) }
    }
}
