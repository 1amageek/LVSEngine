import Foundation
import LVSCore

public struct NetgenLVSReportParser: Sendable {
    public init() {}

    public func parse(
        backendID: String = "netgen",
        toolName: String = "netgen",
        logPath: String,
        rawOutput: String,
        success: Bool,
        provenance: LVSToolProvenance? = nil
    ) -> LVSResult {
        let lines = rawOutput.split(whereSeparator: \.isNewline)
        var diagnostics = lines.compactMap { parseDiagnostic(line: String($0)) }
        let markers = lines.compactMap { line -> String? in
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed == "LVS_DONE" || trimmed.uppercased().hasPrefix("LVS_RESULT") else {
                return nil
            }
            return trimmed
        }
        let completed = markers.contains("LVS_DONE")
        let resultLine = markers.first ?? ""
        let status = resultLine.wholeMatch(
            of: #/(?i)LVS_RESULT[ \t]+status=(match|mismatch)(?:[ \t]+message="(?:[^"\\]|\\.)*")?/#
        )?.1.lowercased()
        let hasDriverError = diagnostics.contains { $0.rawLine.uppercased().hasPrefix("ERROR") }
        let valid = markers.count == 2 && markers.last == "LVS_DONE"
            && status != nil && !hasDriverError && (status == "mismatch" || diagnostics.isEmpty)
        let missing = markers == ["LVS_DONE"]
        if completed && diagnostics.isEmpty {
            if !valid {
                diagnostics.append(LVSDiagnostic(
                    severity: .error,
                    message: missing ? "LVS completed without an LVS_RESULT line" : "Invalid Netgen verdict",
                    ruleID: missing ? "LVS_RESULT_MISSING" : "LVS_RESULT_INVALID",
                    rawLine: resultLine
                ))
            } else if status == "mismatch" {
                let fields = keyValueFields(in: resultLine)
                diagnostics.append(LVSDiagnostic(
                    severity: .error,
                    message: fields["message"] ?? strippedMessage(from: resultLine),
                    ruleID: "LVS_RESULT",
                    rawLine: resultLine
                ))
            }
        }

        let blockingReasons: [LVSBlockingReason]
        if !success {
            blockingReasons = [LVSBlockingReason(
                code: "external_tool_failed",
                message: "Netgen exited unsuccessfully."
            )]
        } else if !completed {
            blockingReasons = [LVSBlockingReason(
                code: "external_report_incomplete",
                message: "Netgen did not emit the required LVS_DONE marker."
            )]
        } else if !valid {
            blockingReasons = [LVSBlockingReason(
                code: missing ? "external_verdict_missing" : "external_verdict_invalid",
                message: "Netgen completed without a unique valid LVS_RESULT verdict."
            )]
        } else {
            blockingReasons = []
        }
        return LVSResult(
            backendID: backendID,
            toolName: toolName,
            executionStatus: success && completed ? .completed : .failed,
            verdict: blockingReasons.isEmpty ? (status == "mismatch" ? .mismatch : .match) : .blocked,
            readiness: blockingReasons.isEmpty ? .ready : .blocked,
            blockingReasons: blockingReasons,
            logPath: logPath,
            diagnostics: diagnostics,
            provenance: provenance
        )
    }

    private func parseDiagnostic(line: String) -> LVSDiagnostic? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let fields = keyValueFields(in: trimmed)
        let uppercased = trimmed.uppercased()

        if uppercased.hasPrefix("MISMATCH") {
            return LVSDiagnostic(
                severity: .error,
                message: fields["message"] ?? strippedMessage(from: trimmed),
                ruleID: fields["rule"] ?? "LVS_MISMATCH",
                rawLine: trimmed
            )
        }

        if uppercased.hasPrefix("ERROR") {
            return LVSDiagnostic(
                severity: .error,
                message: fields["message"] ?? strippedMessage(from: trimmed),
                ruleID: fields["rule"],
                rawLine: trimmed
            )
        }

        return nil
    }

    private func keyValueFields(in line: String) -> [String: String] {
        var result: [String: String] = [:]
        var index = line.startIndex
        while index < line.endIndex {
            while index < line.endIndex, isFieldSeparator(line[index]) {
                index = line.index(after: index)
            }
            let keyStart = index
            while index < line.endIndex, line[index] != "=", !isFieldSeparator(line[index]) {
                index = line.index(after: index)
            }
            guard index < line.endIndex, line[index] == "=" else {
                while index < line.endIndex, !isFieldSeparator(line[index]) {
                    index = line.index(after: index)
                }
                continue
            }
            let key = String(line[keyStart..<index]).trimmingCharacters(in: .whitespacesAndNewlines)
            index = line.index(after: index)

            let value: String
            if index < line.endIndex && (line[index] == "\"" || line[index] == "'") {
                let quote = line[index]
                index = line.index(after: index)
                var characters: [Character] = []
                while index < line.endIndex, line[index] != quote {
                    if line[index] == "\\" {
                        let escapeIndex = line.index(after: index)
                        guard escapeIndex < line.endIndex else { break }
                        characters.append(unescapedCharacter(line[escapeIndex]))
                        index = line.index(after: escapeIndex)
                    } else {
                        characters.append(line[index])
                        index = line.index(after: index)
                    }
                }
                value = String(characters)
                if index < line.endIndex {
                    index = line.index(after: index)
                }
            } else {
                let valueStart = index
                while index < line.endIndex, !isFieldSeparator(line[index]) {
                    index = line.index(after: index)
                }
                value = String(line[valueStart..<index])
            }

            if !key.isEmpty {
                result[key] = value
            }
        }
        return result
    }

    private func isFieldSeparator(_ character: Character) -> Bool {
        character == " " || character == "\t" || character == ","
    }

    private func unescapedCharacter(_ character: Character) -> Character {
        switch character {
        case "n":
            return "\n"
        case "r":
            return "\r"
        case "t":
            return "\t"
        default:
            return character
        }
    }

    private func strippedMessage(from line: String) -> String {
        line.replacingOccurrences(of: "MISMATCH", with: "")
            .replacingOccurrences(of: "ERROR", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
