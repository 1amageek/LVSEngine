import Foundation

/// Resolved text and the complete set of source files that gave it meaning.
public struct LVSSPICESourceDocument: Sendable {
    public let text: String
    public let sourceURLs: [URL]

    public init(text: String, sourceURLs: [URL]) {
        self.text = text
        self.sourceURLs = sourceURLs
    }
}
