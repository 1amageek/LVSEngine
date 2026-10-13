import CircuiteFoundation
import CircuiteFoundationCrypto
import CircuiteFoundationFileSystem
import CircuiteFoundationFoundation
import Foundation

public enum LVSExecutionProvenance {
    public static let nativeImplementationVersion = "1.0.0"
    public static let nativeAlgorithmVersion = "lvs-graph-v2"
    private static let processExecutableDigest: String? = {
        let executableURL = Bundle.main.executableURL
            ?? URL(filePath: CommandLine.arguments[0])
        do {
            return try SHA256ContentDigester().digest(
                fileAt: executableURL,
                using: .sha256
            ).hexadecimalValue
        } catch {
            return nil
        }
    }()

    public static func make(
        request: LVSRequest,
        result: LVSResult,
        implementationID: String? = nil,
        implementationVersion: String? = nil,
        implementationBuild: String? = nil,
        captureInputFiles: Bool = true,
        inputArtifacts: [ArtifactReference]? = nil,
        invocation: ExecutionInvocation,
        startedAt: Date,
        completedAt: Date
    ) throws -> ExecutionProvenance {
        let build: String
        if let implementationBuild {
            build = implementationBuild
        } else {
            build = try currentExecutableDigest()
        }
        let producer = try ProducerIdentity(
            kind: .engine,
            identifier: implementationID ?? self.implementationID(for: result.backendID),
            version: implementationVersion ?? self.implementationVersion(for: result.backendID),
            build: build
        )
        let inputs: [ArtifactReference]
        if captureInputFiles {
            let bindings = try captureInputBindings(for: request)
            let expectedInputs = bindings.map(\.reference)
            inputs = inputArtifacts ?? expectedInputs
            guard inputs == expectedInputs,
                  verifyInputBindings(bindings, for: request) else {
                throw LVSError.backendFailed(
                    "An LVS input artifact changed during execution."
                )
            }
        } else {
            inputs = inputArtifacts ?? request.executionInputArtifacts
        }
        return try ExecutionProvenance(
            producer: producer,
            inputs: inputs,
            invocation: invocation,
            environment: try environmentFingerprint(
                request: request,
                toolchain: "\(producer.identifier)-\(producer.version)"
            ),
            startedAt: startedAt,
            completedAt: completedAt
        )
    }

    public static func implementationID(for backendID: String) -> String {
        switch backendID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "native", "native-gds":
            "lvsengine-native"
        case "netgen":
            "netgen-external"
        default:
            backendID
        }
    }

    public static func implementationVersion(for backendID: String) -> String {
        nativeImplementationVersion
    }

    public static func currentExecutableDigest() throws -> String {
        guard let processExecutableDigest else {
            throw LVSError.backendUnavailable(
                "The executable carrying the native LVS implementation could not be attested."
            )
        }
        return processExecutableDigest
    }

    public static func captureInputArtifacts(for request: LVSRequest) throws -> [ArtifactReference] {
        try captureInputBindings(for: request).map(\.reference)
    }

    public static func captureInputBindings(for request: LVSRequest) throws -> [LVSArtifactBinding] {
        let inputURLs = [
            request.layoutNetlistURL,
            request.layoutGDSURL,
            Optional(request.schematicNetlistURL),
            request.technologyURL,
            request.extractionProfileURL,
            request.extractionDeckURL,
            request.waiverURL,
            request.modelEquivalenceURL,
            request.terminalEquivalenceURL,
            request.devicePolicyURL,
        ].compactMap { $0 }
        if let nonFileURL = inputURLs.first(where: { !$0.isFileURL }) {
            throw LVSError.invalidInput(
                "LVS input contains non-file artifact URL: \(nonFileURL.absoluteString)"
            )
        }
        do {
            let specifications = try inputSpecifications(for: request)
            if !request.executionInputBindings.isEmpty {
                guard verifyInputBindings(request.executionInputBindings, for: request) else {
                    throw LVSError.invalidInput(
                        "LVS execution input bindings do not match the request materializations."
                    )
                }
                let bindingsByLogicalID = Dictionary(
                    uniqueKeysWithValues: request.executionInputBindings.map { ($0.logicalID, $0) }
                )
                return try specifications.map { specification in
                    guard let binding = bindingsByLogicalID[specification.logicalID] else {
                        throw LVSError.invalidInput(
                            "LVS execution input binding is missing for \(specification.logicalID)."
                        )
                    }
                    return binding
                }
            }
            return try specifications.map { specification in
                let reference = try LocalArtifactReferencer().reference(
                    specification.locator,
                    relativeTo: nil
                )
                return try LVSArtifactBinding.local(
                    logicalID: specification.logicalID,
                    reference: reference,
                    fileURL: specification.url
                )
            }
        } catch let error as LVSError {
            throw error
        } catch {
            throw LVSError.invalidInput(
                "LVS input artifact could not be captured immutably: \(error.localizedDescription)"
            )
        }
    }

    private static func inputSpecifications(
        for request: LVSRequest
    ) throws -> [(logicalID: String, url: URL, locator: ArtifactLocator)] {
        var specifications: [(String, URL, ArtifactLocator)] = []
        if let layoutNetlistURL = request.layoutNetlistURL {
            specifications.append((
                "layout-netlist",
                layoutNetlistURL,
                try locator(url: layoutNetlistURL, kind: .netlist, format: .spice)
            ))
        }
        if let layoutGDSURL = request.layoutGDSURL {
            specifications.append((
                "layout",
                layoutGDSURL,
                try locator(
                    url: layoutGDSURL,
                    kind: .layout,
                    format: try layoutFormat(request.layoutFormat, url: layoutGDSURL)
                )
            ))
        }
        specifications.append((
            "schematic-netlist",
            request.schematicNetlistURL,
            try locator(
                url: request.schematicNetlistURL,
                kind: .netlist,
                format: .spice
            )
        ))
        let roots = [request.layoutNetlistURL, Optional(request.schematicNetlistURL)].compactMap { $0 }
        let rootPaths = Set(roots.map { $0.standardizedFileURL.resolvingSymlinksInPath().path })
        var sourceURLs: Set<URL> = []
        let loader = LVSSPICEDocumentLoader(maximumByteCount: request.options.effectiveMaximumWorkingSetBytes,
            maximumDepth: request.options.effectiveMaximumSearchDepth)
        for root in roots { sourceURLs.formUnion(try loader.load(url: root).sourceURLs) }
        for (index, source) in sourceURLs.filter({ !rootPaths.contains($0.path) }).sorted(by: { $0.path < $1.path }).enumerated() {
            specifications.append(("source-dependency-\(index)", source,
                try locator(url: source, kind: .netlist, format: .spice)))
        }
        for input in optionalInputs(request) {
            specifications.append((
                input.logicalID,
                input.url,
                try locator(url: input.url, kind: input.kind, format: input.format)
            ))
        }
        return specifications
    }

    private static func optionalInputs(
        _ request: LVSRequest
    ) -> [(logicalID: String, url: URL, kind: ArtifactKind, format: ArtifactFormat)] {
        [
            request.technologyURL.map { ("technology", $0, .technology, .json) },
            request.extractionProfileURL.map { ("extraction-profile", $0, .technology, .json) },
            request.extractionDeckURL.map { ("extraction-deck", $0, .ruleDeck, .unknown) },
            request.waiverURL.map { ("waiver", $0, .constraint, .json) },
            request.modelEquivalenceURL.map { ("model-equivalence", $0, .constraint, .json) },
            request.terminalEquivalenceURL.map { ("terminal-equivalence", $0, .constraint, .json) },
            request.devicePolicyURL.map { ("device-policy", $0, .constraint, .json) },
        ].compactMap { $0 }
    }

    private static func locator(
        url: URL,
        kind: ArtifactKind,
        format: ArtifactFormat
    ) throws -> ArtifactLocator {
        ArtifactLocator(
            location: try ArtifactLocation(fileURL: url),
            role: .input,
            kind: kind,
            format: format
        )
    }

    public static func verifyInputArtifacts(
        _ references: [ArtifactReference],
        for request: LVSRequest
    ) -> Bool {
        let bindings: [LVSArtifactBinding]
        do {
            let specifications = try inputSpecifications(for: request)
            guard references.count == specifications.count else { return false }
            bindings = try zip(references, specifications).map { reference, specification in
                try LVSArtifactBinding.local(
                    logicalID: specification.logicalID,
                    reference: reference,
                    fileURL: specification.url,
                    producer: reference.descriptor.role == .output
                        ? request.executionInputBindings.first(where: {
                            $0.logicalID == specification.logicalID
                        })?.producer
                        : nil
                )
            }
        } catch {
            return false
        }
        return verifyInputBindings(bindings, for: request)
    }

    public static func verifyInputBindings(
        _ bindings: [LVSArtifactBinding],
        for request: LVSRequest
    ) -> Bool {
        let specifications: [(logicalID: String, url: URL, locator: ArtifactLocator)]
        do {
            specifications = try inputSpecifications(for: request)
        } catch {
            return false
        }
        guard bindings.count == specifications.count,
              Set(bindings.map(\.logicalID)).count == bindings.count else {
            return false
        }
        let bindingsByLogicalID = Dictionary(
            uniqueKeysWithValues: bindings.map { ($0.logicalID, $0) }
        )
        return specifications.allSatisfy { specification in
            guard let binding = bindingsByLogicalID[specification.logicalID] else {
                return false
            }
            return binding.reference.descriptor.kind == specification.locator.descriptor.kind
                && binding.reference.descriptor.format == specification.locator.descriptor.format
                && binding.matchesLocalFileURL(specification.url)
                && binding.verifyLocalContent()
        }
    }

    private static func layoutFormat(
        _ format: LVSLayoutFormat?,
        url: URL
    ) throws -> ArtifactFormat {
        switch format {
        case .gds: .gdsii
        case .oasis: .oasis
        case .cif: try ArtifactFormat(rawValue: "cif")
        case .dxf: try ArtifactFormat(rawValue: "dxf")
        case .auto, nil:
            switch url.pathExtension.lowercased() {
            case "gds", "gdsii": .gdsii
            case "oas", "oasis": .oasis
            case "cif": try ArtifactFormat(rawValue: "cif")
            case "dxf": try ArtifactFormat(rawValue: "dxf")
            default: .unknown
            }
        }
    }

    private static func environmentFingerprint(
        request: LVSRequest,
        toolchain: String
    ) throws -> ExecutionEnvironmentFingerprint {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let environmentDigest = try SHA256ContentDigester().digest(
            data: encoder.encode(request.options.additionalEnvironment),
            using: .sha256
        )
        return try ExecutionEnvironmentFingerprint(
            platform: platform,
            architecture: architecture,
            toolchain: toolchain,
            environmentDigest: environmentDigest
        )
    }

    private static var platform: String {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        #if os(macOS)
        let name = "macOS"
        #elseif os(Linux)
        let name = "Linux"
        #elseif os(Windows)
        let name = "Windows"
        #else
        let name = "unknown-platform"
        #endif
        return "\(name)-\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
    }

    private static var architecture: String {
        #if arch(arm64)
        "arm64"
        #elseif arch(x86_64)
        "x86_64"
        #elseif arch(arm)
        "arm"
        #elseif arch(i386)
        "i386"
        #else
        "unknown-architecture"
        #endif
    }
}
