import Foundation

/// Pure Elo ranking calculator for head-to-head "Battle Mode" curation.
/// Helps narrow a large Keep pool into Shortlist / Hero layers via fast A-vs-B choices.
struct EloRanker: Sendable {
    static let defaultRating: Double = 1200.0
    static let defaultKFactor: Double = 32.0

    enum Outcome: Sendable {
        case leftWins
        case rightWins
        case tie
    }

    var ratings: [String: Double]
    var comparisons: [String: Int]
    var totalBattles: Int

    init(
        ratings: [String: Double] = [:],
        comparisons: [String: Int] = [:],
        totalBattles: Int = 0
    ) {
        self.ratings = ratings
        self.comparisons = comparisons
        self.totalBattles = totalBattles
    }

    func rating(for id: String) -> Double {
        ratings[id] ?? Self.defaultRating
    }

    func comparisonCount(for id: String) -> Int {
        comparisons[id] ?? 0
    }

    /// Adaptive K-factor: newer photos move faster to settle quickly, veterans stabilize.
    private func kFactor(for id: String) -> Double {
        let count = comparisonCount(for: id)
        if count < 4 { return 48.0 }
        if count < 10 { return 32.0 }
        return 20.0
    }

    mutating func record(leftID: String, rightID: String, outcome: Outcome) -> (prevLeft: Double, prevRight: Double) {
        let rA = rating(for: leftID)
        let rB = rating(for: rightID)

        let expectedA = 1.0 / (1.0 + pow(10.0, (rB - rA) / 400.0))
        let expectedB = 1.0 - expectedA

        let scoreA: Double
        let scoreB: Double
        switch outcome {
        case .leftWins:
            scoreA = 1.0; scoreB = 0.0
        case .rightWins:
            scoreA = 0.0; scoreB = 1.0
        case .tie:
            scoreA = 0.5; scoreB = 0.5
        }

        let newA = rA + kFactor(for: leftID) * (scoreA - expectedA)
        let newB = rB + kFactor(for: rightID) * (scoreB - expectedB)

        ratings[leftID] = newA
        ratings[rightID] = newB
        comparisons[leftID] = comparisonCount(for: leftID) + 1
        comparisons[rightID] = comparisonCount(for: rightID) + 1
        totalBattles += 1
        return (rA, rB)
    }

    mutating func undo(leftID: String, rightID: String, prevLeft: Double, prevRight: Double) {
        ratings[leftID] = prevLeft
        ratings[rightID] = prevRight
        comparisons[leftID] = max(0, comparisonCount(for: leftID) - 1)
        comparisons[rightID] = max(0, comparisonCount(for: rightID) - 1)
        totalBattles = max(0, totalBattles - 1)
    }

    /// Selects a smart pair from candidate IDs:
    /// 1) Prioritizes photos with the fewest comparisons so every photo gets evaluated.
    /// 2) Matches against a neighbor with a close Elo rating for maximally informative battles.
    func nextPair(from candidateIDs: [String], excluding lastPair: (String, String)? = nil) -> (String, String)? {
        guard candidateIDs.count >= 2 else { return nil }

        let byFewest = candidateIDs.sorted { a, b in
            let ca = comparisonCount(for: a)
            let cb = comparisonCount(for: b)
            if ca != cb { return ca < cb }
            return rating(for: a) > rating(for: b)
        }

        let minPoolSize = min(byFewest.count, max(4, byFewest.count / 4))
        let anchorPool = Array(byFewest.prefix(minPoolSize))
        let anchor = anchorPool.randomElement() ?? byFewest[0]
        let anchorRating = rating(for: anchor)

        let rivals = candidateIDs.filter { id in
            guard id != anchor else { return false }
            if let last = lastPair {
                let sameUnordered = (anchor == last.0 && id == last.1) || (anchor == last.1 && id == last.0)
                if sameUnordered && candidateIDs.count > 2 { return false }
            }
            return true
        }

        guard !rivals.isEmpty else { return nil }

        // Prefer rivals within close Elo range, then fewest comparisons.
        let closeRivals = rivals.sorted { a, b in
            let diffA = abs(rating(for: a) - anchorRating)
            let diffB = abs(rating(for: b) - anchorRating)
            if abs(diffA - diffB) > 25 { return diffA < diffB }
            return comparisonCount(for: a) < comparisonCount(for: b)
        }

        let topSlice = Array(closeRivals.prefix(min(6, closeRivals.count)))
        let rival = topSlice.randomElement() ?? closeRivals[0]
        return Bool.random() ? (anchor, rival) : (rival, anchor)
    }

    /// Returns candidate IDs sorted highest Elo first (tie-breaking by comparison count).
    func ranked(candidateIDs: [String]) -> [String] {
        candidateIDs.sorted { a, b in
            let ra = rating(for: a)
            let rb = rating(for: b)
            if abs(ra - rb) > 0.01 { return ra > rb }
            let ca = comparisonCount(for: a)
            let cb = comparisonCount(for: b)
            if ca != cb { return ca > cb }
            return a < b
        }
    }
}
