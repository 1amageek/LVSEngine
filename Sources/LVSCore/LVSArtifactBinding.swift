import CircuiteFoundation
import CircuiteFoundationFileSystem
import CircuiteFoundationFoundation
import Foundation

public enum LVSArtifactBindingError: Error, Sendable, Equatable {
    case emptyLogicalID
    case availabilityIdentityMismatch
    case localFileRequired(String)
    case unsupportedLocalRoot(String)
    case producerMissing(String)
}

/// Binds location-independent content identity to one execution-scoped materialization.
public struct LVSArtifactBinding: Sendable, Hashable, Codable {
    public static let localFileSystemRootIdentifier = "lvs-local-file-system"

    public let logicalID: String
    public let reference: ArtifactReference
    public let availability: ArtifactAvailability
    public let producer: ProducerIdentity?

    public init(
        logicalID: String,
        reference: ArtifactReference,
        availability: ArtifactAvailability,
        producer: ProducerIdentity? = nil
    ) throws {
        guard !logicalID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw LVSArtifactBindingError.emptyLogicalID
        }
        guard reference.id == availability.artifactID else {
            throw LVSArtifactBindingError.availabilityIdentityMismatch
        }
        if reference.descriptor.role == .output, producer == nil {
            throw LVSArtifactBindingError.producerMissing(logicalID)
        }
        self.logicalID = logicalID
        self.reference = reference
        self.availability = availability
        self.producer = producer
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            logicalID: container.decode(String.self, forKey: .logicalID),
            reference: container.decode(ArtifactReference.self, forKey: .reference),
            availability: container.decode(ArtifactAvailability.self, forKey: .availability),
            producer: container.decodeIfPresent(ProducerIdentity.self, forKey: .producer)
        )
    }

    public static func local(
        logicalID: String,
        reference: ArtifactReference,
        fileURL: URL,
        producer: ProducerIdentity? = nil
    ) throws -> Self {
        guard fileURL.isFileURL else {
            throw LVSArtifactBindingError.localFileRequired(logicalID)
        }
        return try Self(
            logicalID: logicalID,
            reference: reference,
            availability: .local(
                artifactID: reference.id,
                rootID: ArtifactRootID(rawValue: localFileSystemRootIdentifier),
                relativePath: relativePath(for: fileURL)
            ),
            producer: producer
        )
    }

    public func localFileURL() throws -> URL {
        guard case .local(_, let rootID, let relativePath) = availability else {
            throw LVSArtifactBindingError.localFileRequired(logicalID)
        }
        guard rootID.rawValue == Self.localFileSystemRootIdentifier else {
            throw LVSArtifactBindingError.unsupportedLocalRoot(rootID.rawValue)
        }
        return URL(filePath: "/" + relativePath.stringValue)
    }

    public func matchesLocalFileURL(_ fileURL: URL) -> Bool {
        let boundURL: URL
        do {
            boundURL = try localFileURL()
        } catch {
            return false
        }
        return boundURL.standardizedFileURL.path(percentEncoded: false)
            == fileURL.standardizedFileURL.path(percentEncoded: false)
    }

    public func verifyLocalContent() -> Bool {
        let fileURL: URL
        do {
            fileURL = try localFileURL()
        } catch {
            return false
        }
        let locator: ArtifactLocator
        do {
            locator = ArtifactLocator(
                location: try ArtifactLocation(fileURL: fileURL),
                role: reference.descriptor.role,
                kind: reference.descriptor.kind,
                format: reference.descriptor.format
            )
        } catch {
            return false
        }
        return LocalArtifactVerifier().verify(
            reference,
            at: locator,
            relativeTo: nil
        ).isVerified
    }

    private static func relativePath(for fileURL: URL) throws -> ArtifactRelativePath {
        let segments = fileURL.standardizedFileURL.path(percentEncoded: false)
            .split(separator: "/", omittingEmptySubsequences: true)
            .map(String.init)
        return try ArtifactRelativePath(segments: segments)
    }
}
