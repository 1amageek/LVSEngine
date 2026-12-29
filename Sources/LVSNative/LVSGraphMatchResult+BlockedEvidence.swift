import LVSMatching

extension LVSGraphMatchResult {
    /// Describes a blocked search by its reasons, explored states and applied limits.
    ///
    /// - Parameter budget: The budget that bounded this search.
    func blockedEvidence(appliedBudget budget: LVSMatchBudget) -> String {
        [
            "reasons=\(reasonCodes.joined(separator: ","))",
            "states=\(exploredSearchStates)",
            "maximumSearchStates=\(budget.maximumSearchStates)",
            "maximumSearchDepth=\(budget.maximumSearchDepth)",
            "maximumWorkingSetBytes=\(budget.maximumWorkingSetBytes)",
            "timeoutSeconds=\(budget.maximumDurationSeconds)",
        ].joined(separator: " ")
    }
}
