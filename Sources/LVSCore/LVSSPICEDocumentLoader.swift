import Foundation

/// Resolves exactly the source closure consumed by native SPICE parsing.
public struct LVSSPICEDocumentLoader: Sendable {
    public let maximumByteCount: Int
    public let maximumDepth: Int
    public let sourceMaterializations: [URL: URL]

    public init(maximumByteCount: Int = 512 * 1_024 * 1_024, maximumDepth: Int = 100_000,
        sourceMaterializations: [URL: URL] = [:]) {
        self.maximumByteCount = maximumByteCount
        self.maximumDepth = maximumDepth
        self.sourceMaterializations = sourceMaterializations
    }

    public func load(url: URL) throws -> LVSSPICESourceDocument {
        guard maximumByteCount > 0, maximumByteCount < Int.max, maximumDepth > 0 else {
            throw LVSError.resourceLimitExceeded("SPICE source budgets must be positive and bounded.")
        }
        var sources: [URL] = []
        var remainingBytes = maximumByteCount
        let text = try loadNetlistText(url: url, includeStack: [], sourceURLs: &sources, remainingBytes: &remainingBytes)
        return LVSSPICESourceDocument(text: text, sourceURLs: sources)
    }

    private func readSource(_ url: URL, includeDepth: Int, sourceURLs: inout [URL],
        remainingBytes: inout Int) throws -> String {
        try Task.checkCancellation()
        guard includeDepth < maximumDepth else {
            throw LVSError.resourceLimitExceeded("SPICE source include depth exceeds its bounded budget.")
        }
        guard sourceMaterializations.isEmpty || sourceMaterializations[url] != nil else {
            throw LVSError.invalidInput("Retained SPICE dependency has no bound materialization: \(url.path)")
        }
        let materializedURL = sourceMaterializations[url] ?? url
        let attributes = try FileManager.default.attributesOfItem(atPath: materializedURL.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular else {
            throw LVSError.invalidInput("SPICE source must be a regular file: \(url.path)")
        }
        let handle = try FileHandle(forReadingFrom: materializedURL)
        var needsClose = true
        do {
            var data = Data()
            while true {
                try Task.checkCancellation()
                let chunk = try handle.read(upToCount: min(65_536, remainingBytes + 1)) ?? Data()
                guard chunk.count <= remainingBytes else {
                    throw LVSError.resourceLimitExceeded("SPICE source closure exceeds its byte budget.")
                }
                guard !chunk.isEmpty else { break }
                remainingBytes -= chunk.count
                data.append(chunk)
            }
            guard let text = String(data: data, encoding: .utf8) else {
                throw LVSError.invalidInput("SPICE source is not UTF-8: \(url.path)")
            }
            needsClose = false
            try handle.close()
            if !sourceURLs.contains(url) { sourceURLs.append(url) }
            return text
        } catch {
            if needsClose {
                do { try handle.close() }
                catch let closeError {
                    throw LVSError.backendFailed("SPICE read failed: \(error); close failed: \(closeError)")
                }
            }
            throw error
        }
    }

    private func loadNetlistText(url: URL, includeStack: [URL], sourceURLs: inout [URL], remainingBytes: inout Int) throws -> String {
        let canonicalURL = url.standardizedFileURL.resolvingSymlinksInPath()
        if includeStack.contains(canonicalURL) {
            let chain = (includeStack + [canonicalURL])
                .map { $0.path(percentEncoded: false) }
                .joined(separator: " -> ")
            throw LVSError.invalidInput("Recursive .include detected: \(chain)")
        }
        let text: String
        do {
            text = try readSource(canonicalURL, includeDepth: includeStack.count, sourceURLs: &sourceURLs, remainingBytes: &remainingBytes)
        } catch let error as LVSError {
            throw error
        } catch let error as CancellationError {
            throw error
        } catch {
            throw LVSError.invalidInput("Native LVS could not read netlist: \(error.localizedDescription)")
        }
        return try resolveExternalReferences(
            in: text,
            baseURL: canonicalURL.deletingLastPathComponent(),
            includeStack: includeStack + [canonicalURL], sourceURLs: &sourceURLs, remainingBytes: &remainingBytes
        )
    }

    private func resolveExternalReferences(
        in text: String,
        baseURL: URL,
        includeStack: [URL],
        sourceURLs: inout [URL],
        remainingBytes: inout Int
    ) throws -> String {
        var resolvedLines: [String] = []
        for rawLine in text.split(whereSeparator: \.isNewline) {
            try Task.checkCancellation()
            let line = String(rawLine)
            let directiveLine = stripInlineComment(from: line)
            if let includePath = try includePath(from: directiveLine) {
                let includeURL = URL(filePath: includePath, relativeTo: baseURL)
                    .standardizedFileURL
                    .resolvingSymlinksInPath()
                let includedText = try loadNetlistText(url: includeURL, includeStack: includeStack, sourceURLs: &sourceURLs, remainingBytes: &remainingBytes)
                resolvedLines.append(includedText)
                continue
            }
            if let libraryReference = try libraryReference(from: directiveLine) {
                let libraryURL = URL(filePath: libraryReference.path, relativeTo: baseURL)
                    .standardizedFileURL
                    .resolvingSymlinksInPath()
                let libraryText = try loadLibrarySection(
                    url: libraryURL,
                    sectionName: libraryReference.sectionName,
                    includeStack: includeStack, sourceURLs: &sourceURLs, remainingBytes: &remainingBytes
                )
                resolvedLines.append(libraryText)
                continue
            }
            resolvedLines.append(line)
        }
        return resolvedLines.joined(separator: "\n")
    }

    private func includePath(from line: String) throws -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.hasPrefix("*"),
              !trimmed.hasPrefix("//") else {
            return nil
        }
        let tokens = directiveTokens(from: trimmed)
        guard tokens.first?.lowercased() == ".include" else {
            return nil
        }
        guard tokens.count >= 2 else {
            throw LVSError.invalidInput("Invalid .include line: \(line)")
        }
        return tokens[1]
    }

    private func libraryReference(from line: String) throws -> (path: String, sectionName: String)? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.hasPrefix("*"),
              !trimmed.hasPrefix("//") else {
            return nil
        }
        let tokens = directiveTokens(from: trimmed)
        guard tokens.first?.lowercased() == ".lib" else {
            return nil
        }
        guard tokens.count >= 3 else {
            throw LVSError.invalidInput("Invalid .lib line: \(line)")
        }
        return (path: tokens[1], sectionName: tokens[2].lowercased())
    }

    private func loadLibrarySection(
        url: URL,
        sectionName: String,
        includeStack: [URL],
        sourceURLs: inout [URL],
        remainingBytes: inout Int
    ) throws -> String {
        let canonicalURL = url.standardizedFileURL.resolvingSymlinksInPath()
        if includeStack.contains(canonicalURL) {
            let chain = (includeStack + [canonicalURL])
                .map { $0.path(percentEncoded: false) }
                .joined(separator: " -> ")
            throw LVSError.invalidInput("Recursive .lib detected: \(chain)")
        }
        let text: String
        do {
            text = try readSource(canonicalURL, includeDepth: includeStack.count, sourceURLs: &sourceURLs, remainingBytes: &remainingBytes)
        } catch let error as LVSError {
            throw error
        } catch let error as CancellationError {
            throw error
        } catch {
            throw LVSError.invalidInput("Native LVS could not read library: \(error.localizedDescription)")
        }
        let section = try extractLibrarySection(
            named: sectionName,
            from: text,
            sourceURL: canonicalURL
        )
        return try resolveExternalReferences(
            in: section,
            baseURL: canonicalURL.deletingLastPathComponent(),
            includeStack: includeStack + [canonicalURL], sourceURLs: &sourceURLs, remainingBytes: &remainingBytes
        )
    }

    private func extractLibrarySection(
        named sectionName: String,
        from text: String,
        sourceURL: URL
    ) throws -> String {
        let normalizedSectionName = sectionName.lowercased()
        var activeSectionName: String?
        var activeLines: [String] = []
        for rawLine in text.split(whereSeparator: \.isNewline) {
            try Task.checkCancellation()
            let line = String(rawLine)
            let tokens = directiveTokens(from: stripInlineComment(from: line))
            if tokens.first?.lowercased() == ".lib", tokens.count == 2 {
                if let activeSectionName {
                    throw LVSError.invalidInput(
                        "Nested .lib section \(tokens[1]) is not supported inside \(activeSectionName)"
                    )
                }
                activeSectionName = tokens[1].lowercased()
                activeLines = []
                continue
            }
            if tokens.first?.lowercased() == ".endl" {
                guard let currentSectionName = activeSectionName else {
                    continue
                }
                let closingSectionName = tokens.dropFirst().first?.lowercased()
                guard closingSectionName == nil || closingSectionName == currentSectionName else {
                    throw LVSError.invalidInput(
                        "Mismatched .endl \(closingSectionName ?? "") for .lib section \(currentSectionName)"
                    )
                }
                if currentSectionName == normalizedSectionName {
                    return activeLines.joined(separator: "\n")
                }
                activeSectionName = nil
                activeLines = []
                continue
            }
            if activeSectionName != nil {
                activeLines.append(line)
            }
        }
        if activeSectionName == normalizedSectionName {
            throw LVSError.invalidInput(
                "Unterminated .lib section \(sectionName) in \(sourceURL.path(percentEncoded: false))"
            )
        }
        throw LVSError.invalidInput(
            ".lib section \(sectionName) was not found in \(sourceURL.path(percentEncoded: false))"
        )
    }

    private func directiveTokens(from line: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var quote: Character?
        for character in line {
            if let activeQuote = quote {
                if character == activeQuote {
                    quote = nil
                } else {
                    current.append(character)
                }
                continue
            }
            if character == "\"" || character == "'" {
                quote = character
                continue
            }
            if character.isWhitespace {
                if !current.isEmpty {
                    tokens.append(current)
                    current = ""
                }
                continue
            }
            current.append(character)
        }
        if !current.isEmpty {
            tokens.append(current)
        }
        return tokens
    }

    private func stripInlineComment(from line: String) -> String {
        var inSingleQuote = false
        var inDoubleQuote = false
        var previousWasBoundary = true
        var index = line.startIndex

        while index < line.endIndex {
            let character = line[index]
            if character == "\"", !inSingleQuote {
                inDoubleQuote.toggle()
                previousWasBoundary = false
                index = line.index(after: index)
                continue
            }
            if character == "'", !inDoubleQuote {
                inSingleQuote.toggle()
                previousWasBoundary = false
                index = line.index(after: index)
                continue
            }

            if !inSingleQuote, !inDoubleQuote {
                if character == "$", previousWasBoundary {
                    return String(line[..<index])
                }
                if character == "/", previousWasBoundary {
                    let nextIndex = line.index(after: index)
                    if nextIndex < line.endIndex, line[nextIndex] == "/" {
                        return String(line[..<index])
                    }
                }
            }

            previousWasBoundary = character.isWhitespace
            index = line.index(after: index)
        }

        return line
    }

}
