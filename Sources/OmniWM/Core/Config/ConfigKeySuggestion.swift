// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

// Finds the known settings key that an unknown key most likely misspells.
enum ConfigKeySuggestion {
    // A key of four characters or fewer tolerates one edit. A longer key tolerates two.
    static func maximumDistance(forKeyLength length: Int) -> Int {
        length < 5 ? 1 : 2
    }

    // Returns the nearest candidate, ignoring case. Ties go to the first candidate in sorted order.
    static func nearest(to key: String, in candidates: some Sequence<String>) -> String? {
        let needle = key.lowercased()
        let limit = maximumDistance(forKeyLength: key.count)
        var best: (candidate: String, distance: Int)?
        for candidate in candidates.sorted() {
            let edits = distance(needle, candidate.lowercased())
            guard edits <= limit else { continue }
            if let current = best, current.distance <= edits { continue }
            best = (candidate, edits)
        }
        return best?.candidate
    }

    // Damerau-Levenshtein distance with adjacent transpositions (optimal string alignment).
    static func distance(_ lhs: String, _ rhs: String) -> Int {
        let left = Array(lhs)
        let right = Array(rhs)
        if left.isEmpty { return right.count }
        if right.isEmpty { return left.count }

        var beforePrevious = [Int](repeating: 0, count: right.count + 1)
        var previous = Array(0 ... right.count)
        var current = [Int](repeating: 0, count: right.count + 1)
        for row in 1 ... left.count {
            current[0] = row
            for column in 1 ... right.count {
                let cost = left[row - 1] == right[column - 1] ? 0 : 1
                var value = min(previous[column] + 1, current[column - 1] + 1, previous[column - 1] + cost)
                if row > 1, column > 1,
                   left[row - 1] == right[column - 2],
                   left[row - 2] == right[column - 1]
                {
                    value = min(value, beforePrevious[column - 2] + 1)
                }
                current[column] = value
            }
            (beforePrevious, previous, current) = (previous, current, beforePrevious)
        }
        return previous[right.count]
    }
}
