import Foundation

/// Finds encoded keys that would carry a proposal instead of an observed fact.
enum ProposalKeyScanner {
    /// Returns every proposal key at any depth in the encoded value.
    static func proposalKeys<Value: Encodable>(in value: Value) throws -> [String] {
        var keys: [String] = []
        func visit(_ node: Any) {
            if let object = node as? [String: Any] {
                keys.append(contentsOf: object.keys)
                object.values.forEach(visit)
            } else if let array = node as? [Any] {
                array.forEach(visit)
            }
        }
        visit(try JSONSerialization.jsonObject(with: JSONEncoder().encode(value)))
        let forbidden = ["suggest", "hint", "repair", "priority", "recommend", "nextaction"]
        return keys.filter { key in forbidden.contains { key.lowercased().contains($0) } }
    }
}
