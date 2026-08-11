import CircuiteFoundation
import Foundation

public struct LVSLayoutNetlistExtractionResult: Sendable, Hashable, Codable {
    public let netlist: LVSArtifactBinding
    public let provenance: ExecutionProvenance

    public init(
        netlist: LVSArtifactBinding,
        provenance: ExecutionProvenance
    ) throws {
        guard netlist.reference.descriptor.role == .output,
              netlist.reference.descriptor.kind == .netlist,
              netlist.reference.descriptor.format == .spice,
              netlist.producer == provenance.producer else {
            throw LVSError.backendFailed(
                "Layout netlist extraction requires one producer-bound SPICE output binding."
            )
        }
        self.netlist = netlist
        self.provenance = provenance
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            netlist: container.decode(LVSArtifactBinding.self, forKey: .netlist),
            provenance: container.decode(ExecutionProvenance.self, forKey: .provenance)
        )
    }

    public func netlistFileURL() throws -> URL {
        try netlist.localFileURL()
    }
}
