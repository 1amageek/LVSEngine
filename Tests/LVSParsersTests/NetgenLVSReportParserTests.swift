import Testing
import LVSCore
import LVSParsers

@Suite("Netgen LVS report parser")
struct NetgenLVSReportParserTests {
    @Test func matchingCompletedReportPasses() {
        let report = NetgenLVSReportParser().parse(
            logPath: "/tmp/lvs.log",
            rawOutput: """
            LVS_RESULT status=match message="Netlists match uniquely"
            LVS_DONE
            """,
            success: true
        )

        #expect(report.passed)
        #expect(report.executionStatus == .completed)
        #expect(report.diagnostics.isEmpty)
    }

    @Test func escapedResultMessageFieldsAreDecoded() {
        let report = NetgenLVSReportParser().parse(
            logPath: "/tmp/lvs.log",
            rawOutput: #"""
            LVS_RESULT status=match message="Netlists \"match\", uniquely\nwith warning text"
            LVS_DONE
            """#,
            success: true
        )

        #expect(report.passed)
        #expect(report.diagnostics.isEmpty)
    }

    @Test func mismatchReportFails() {
        let report = NetgenLVSReportParser().parse(
            logPath: "/tmp/lvs.log",
            rawOutput: """
            MISMATCH rule=LVS_MISMATCH message="Top level cell failed pin matching"
            LVS_DONE
            """,
            success: true
        )

        #expect(!report.passed)
        #expect(report.executionStatus == .completed)
        #expect(report.diagnostics.count == 1)
        #expect(report.diagnostics[0].ruleID == "LVS_MISMATCH")
        #expect(report.verdict == .blocked)
    }

    @Test(arguments: [
        "LVS_RESULT status=unknown",
        "LVS_RESULT_EXTRA status=mismatch",
        "LVS_RESULT status=match status=mismatch",
        "LVS_RESULT status=mismatch\nLVS_RESULT status=match",
        "MISMATCH rule=LVS_MISMATCH\nLVS_RESULT status=match",
        "ERROR rule=DRIVER\nLVS_RESULT status=mismatch",
        "LVS_DONE\nLVS_RESULT status=match",
    ])
    func ambiguousResultCannotEstablishVerdict(_ output: String) {
        let report = NetgenLVSReportParser().parse(
            logPath: "/tmp/lvs.log", rawOutput: output + "\nLVS_DONE", success: true
        )
        #expect(report.readiness == .blocked)
        #expect(report.verdict == .blocked)
        #expect(!report.blockingReasons.isEmpty)
    }

    @Test func explicitNegativeVerdictKeepsTheDriverDiagnostic() {
        let report = NetgenLVSReportParser().parse(
            logPath: "/tmp/lvs.log",
            rawOutput: "MISMATCH rule=LVS_MISMATCH\nLVS_RESULT status=mismatch\nLVS_DONE",
            success: true
        )
        #expect(report.verdict == .mismatch)
        #expect(report.readiness == .ready)
        #expect(report.diagnostics.map(\.ruleID) == ["LVS_MISMATCH"])
    }

    @Test func nonMatchingResultStatusFailsWithoutMismatchLine() {
        let report = NetgenLVSReportParser().parse(
            logPath: "/tmp/lvs.log",
            rawOutput: """
            LVS_RESULT status=mismatch message="Netlists do not match"
            LVS_DONE
            """,
            success: true
        )

        #expect(!report.passed)
        #expect(report.executionStatus == .completed)
        #expect(report.diagnostics.count == 1)
        #expect(report.diagnostics[0].ruleID == "LVS_RESULT")
    }

    @Test func completedReportWithoutResultCannotPass() {
        let report = NetgenLVSReportParser().parse(
            logPath: "/tmp/lvs.log",
            rawOutput: "LVS_DONE",
            success: true
        )

        #expect(!report.passed)
        #expect(report.executionStatus == .completed)
        #expect(report.diagnostics.count == 1)
        #expect(report.diagnostics[0].ruleID == "LVS_RESULT_MISSING")
    }

    @Test func missingCompletionMarkerCannotPass() {
        let report = NetgenLVSReportParser().parse(
            logPath: "/tmp/lvs.log",
            rawOutput: #"LVS_RESULT status=match message="Netlists match uniquely""#,
            success: true
        )

        #expect(!report.passed)
        #expect(report.executionStatus != .completed)
    }

    @Test func completionMarkerMustBeExactLine() {
        let report = NetgenLVSReportParser().parse(
            logPath: "/tmp/lvs.log",
            rawOutput: #"LVS_RESULT status=match message="LVS_DONE""#,
            success: true
        )

        #expect(!report.passed)
        #expect(report.executionStatus != .completed)
    }
}
