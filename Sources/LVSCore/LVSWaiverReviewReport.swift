/// The deterministic match between active LVS errors and a supplied waiver file.
///
/// The report records no approval and does not change the source result.
public struct LVSWaiverReviewReport: Sendable, Hashable, Codable {
    /// The schema version that this package writes.
    public static let currentSchemaVersion = 2

    /// How the supplied waivers cover the active errors.
    public enum Status: String, Sendable, Hashable, Codable {
        /// The report has no active error.
        case noActiveErrors
        /// Every active error matches a supplied waiver.
        case fullyMatched
        /// At least one active error matches no supplied waiver.
        case unmatched
    }

    public let schemaVersion: Int
    public let status: Status
    public let sourceReportPath: String?
    public let waiverPolicyPath: String?
    public let diagnosticCount: Int
    public let activeErrorCount: Int
    public let matchedDiagnosticCount: Int
    public let unmatchedDiagnosticCount: Int
    public let unusedWaiverIDs: [String]
    public let matches: [Match]
    public let unmatchedDiagnostics: [UnmatchedDiagnostic]
    public let applicationReport: LVSWaiverApplicationReport

    public init(
        schemaVersion: Int = LVSWaiverReviewReport.currentSchemaVersion,
        status: Status,
        sourceReportPath: String? = nil,
        waiverPolicyPath: String? = nil,
        diagnosticCount: Int,
        activeErrorCount: Int,
        matchedDiagnosticCount: Int,
        unmatchedDiagnosticCount: Int,
        unusedWaiverIDs: [String],
        matches: [Match],
        unmatchedDiagnostics: [UnmatchedDiagnostic],
        applicationReport: LVSWaiverApplicationReport
    ) {
        self.schemaVersion = schemaVersion
        self.status = status
        self.sourceReportPath = sourceReportPath
        self.waiverPolicyPath = waiverPolicyPath
        self.diagnosticCount = diagnosticCount
        self.activeErrorCount = activeErrorCount
        self.matchedDiagnosticCount = matchedDiagnosticCount
        self.unmatchedDiagnosticCount = unmatchedDiagnosticCount
        self.unusedWaiverIDs = unusedWaiverIDs
        self.matches = matches
        self.unmatchedDiagnostics = unmatchedDiagnostics
        self.applicationReport = applicationReport
    }

    public struct Match: Sendable, Hashable, Codable {
        public let diagnosticIndex: Int
        public let waiverID: String
        public let ruleID: String?
        public let category: String?
        public let componentSignature: String?
        public let diagnosticMessage: String
        public let waiverReason: String

        public init(
            diagnosticIndex: Int,
            waiverID: String,
            ruleID: String?,
            category: String?,
            componentSignature: String?,
            diagnosticMessage: String,
            waiverReason: String
        ) {
            self.diagnosticIndex = diagnosticIndex
            self.waiverID = waiverID
            self.ruleID = ruleID
            self.category = category
            self.componentSignature = componentSignature
            self.diagnosticMessage = diagnosticMessage
            self.waiverReason = waiverReason
        }
    }

    public struct UnmatchedDiagnostic: Sendable, Hashable, Codable {
        public let diagnosticIndex: Int
        public let ruleID: String?
        public let category: String?
        public let componentSignature: String?
        public let diagnosticMessage: String

        public init(
            diagnosticIndex: Int,
            ruleID: String?,
            category: String?,
            componentSignature: String?,
            diagnosticMessage: String
        ) {
            self.diagnosticIndex = diagnosticIndex
            self.ruleID = ruleID
            self.category = category
            self.componentSignature = componentSignature
            self.diagnosticMessage = diagnosticMessage
        }
    }
}
