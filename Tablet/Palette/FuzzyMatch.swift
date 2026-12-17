import Foundation

/// Scores how well a typed query matches a name, Xcode Open Quickly style: a contiguous match
/// beats a scattered one, the start of the name or of a word beats the middle, and shorter names
/// beat longer ones.
nonisolated struct FuzzyMatch: Sendable {
    var score: Int
    /// Offsets of the matched characters in the candidate, for highlighting.
    var offsets: [Int]

    static func match(_ query: String, in candidate: String) -> FuzzyMatch? {
        let needle = Array(query.lowercased())
        guard !needle.isEmpty else { return FuzzyMatch(score: 0, offsets: []) }
        let characters = Array(candidate)
        let haystack = characters.map { Character($0.lowercased()) }
        guard needle.count <= haystack.count else { return nil }
        let lengthPenalty = haystack.count - needle.count

        if let start = firstOccurrence(of: needle, in: haystack) {
            var score = 1_000 - start * 4 - lengthPenalty
            if start == 0 { score += 500 }
            if isWordStart(start, in: characters) { score += 200 }
            if lengthPenalty == 0 { score += 1_000 }
            return FuzzyMatch(score: score, offsets: Array(start..<start + needle.count))
        }

        var offsets: [Int] = []
        var score = 0
        var next = 0
        for (offset, character) in haystack.enumerated() where next < needle.count && character == needle[next] {
            score += 10
            if let last = offsets.last, last == offset - 1 { score += 15 }
            if isWordStart(offset, in: characters) { score += 25 }
            offsets.append(offset)
            next += 1
        }
        guard next == needle.count else { return nil }
        return FuzzyMatch(score: score - lengthPenalty - (offsets.first ?? 0) * 2, offsets: offsets)
    }

    private static func firstOccurrence(of needle: [Character], in haystack: [Character]) -> Int? {
        guard needle.count <= haystack.count else { return nil }
        for start in 0...(haystack.count - needle.count) where haystack[start..<start + needle.count].elementsEqual(needle) {
            return start
        }
        return nil
    }

    /// The first character, one after `_`, `-`, `.` or a space, a capital after a lowercase
    /// letter (camelCase), or a digit after a letter.
    private static func isWordStart(_ offset: Int, in characters: [Character]) -> Bool {
        guard offset > 0 else { return true }
        let previous = characters[offset - 1]
        let current = characters[offset]
        if "_-. ".contains(previous) { return true }
        if current.isUppercase, previous.isLowercase { return true }
        return current.isNumber && previous.isLetter
    }
}
