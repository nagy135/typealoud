import CoreML
import Foundation

/// Rescore complete terms against the alternatives at each nonblank RNN-T emission.
/// The prediction network stays on its original path. A failed prefix therefore
/// cannot affect later words, and no new tokens can be emitted during silence.
struct VocabularyBoost {
    struct Alternative: Sendable, Equatable {
        let id: Int
        let cost: Float
    }

    // Experimental score limits. Reject isolated long shots and cap the total
    // cost across the term, with a tighter budget for short names.
    private static let maxTokenCost: Float = 8.5
    private static let maxTermCost: Float = 11
    private static let costPerCharacter: Float = 1.4

    // Logit differences are negative log probability ratios against the winner.
    // Keep only plausible runners-up. The pinned Unified model sorts its top 64.
    static func alternatives(ids: MLMultiArray, logits: MLMultiArray, winner: Int, blank: Int) -> [Alternative] {
        guard ids.dataType == .int32, logits.dataType == .float32, ids.count == logits.count,
              ids.count > 1, ids.strides.last == 1, logits.strides.last == 1 else { return [] }
        return ids.withUnsafeBufferPointer(ofType: Int32.self) { ids in
            logits.withUnsafeBufferPointer(ofType: Float.self) { scores in
                guard ids[0] == winner else { return [] }
                var result: [Alternative] = []
                for i in 1..<ids.count {
                    let cost = scores[0] - scores[i]
                    guard (0...maxTokenCost).contains(cost) else { break }
                    let id = Int(ids[i])
                    if (0..<blank).contains(id) { result.append(Alternative(id: id, cost: cost)) }
                }
                return result
            }
        }
    }

    typealias Word = ParakeetVocabulary.Word

    private struct Node {
        var next: [Character: Int] = [:]
        var term: String?
    }
    private var nodes = [Node()]
    private let pieces: [String]
    private let originals: [String]

    init?(hints: [String], vocabulary: ParakeetVocabulary) {
        guard !hints.isEmpty else { return nil }
        originals = vocabulary.pieces.map { ParakeetVocabulary.text(pieces: [$0]) }
        pieces = originals.map { $0.lowercased() }
        for term in hints {
            let key = term.lowercased().filter { !$0.isWhitespace }
            guard key.count >= 3, key.first?.isLetter == true else { continue }
            insert(key, term: term)
            // Separators inside identifiers are often spoken as spaces.
            let joined = key.filter { $0 != "-" && $0 != "_" }
            if joined != key, joined.count >= 3 { insert(joined, term: term) }
        }
        if nodes.count == 1 { return nil }
    }

    private mutating func insert(_ key: String, term: String) {
        var node = 0
        for letter in key {
            if let child = nodes[node].next[letter] {
                node = child
            } else {
                nodes[node].next[letter] = nodes.count
                node = nodes.count
                nodes.append(Node())
            }
        }
        // The most recently added spelling comes first in the dictionary.
        if nodes[node].term == nil { nodes[node].term = term }
    }

    private struct Path {
        var cost: Float = 0
        var changes = 0
        var caseEvidence = false
    }

    // Follow every compatible segmentation, keeping the cheapest path to each prefix.
    private func advance(_ paths: [Int: Path], token: ParakeetToken) -> [Int: Path] {
        var next: [Int: Path] = [:]
        let winner = pieces[token.id]
        let hasCaseAlternative = token.alternatives.contains {
            pieces[$0.id] == winner && originals[$0.id] != originals[token.id]
        }
        func extend(_ id: Int, cost: Float) {
            let piece = pieces[id]
            guard !piece.isEmpty else { return }
            pathLoop: for (start, path) in paths {
                var node = start
                for c in piece {
                    guard let child = nodes[node].next[c] else { continue pathLoop }
                    node = child
                }
                var candidate = path
                candidate.cost += cost
                if id != token.id { candidate.changes += 1 }
                guard candidate.cost <= Self.maxTermCost, candidate.cost < (next[node]?.cost ?? .infinity) else { continue }
                candidate.caseEvidence = path.caseEvidence || hasCaseAlternative
                next[node] = candidate
            }
        }
        extend(token.id, cost: 0)
        for option in token.alternatives where pieces[option.id] != winner {
            extend(option.id, cost: option.cost)
        }
        return next
    }

    private func match(_ words: ArraySlice<Word>, tokens: [ParakeetToken]) -> Word? {
        guard let start = words.first?.tokens.lowerBound else { return nil }
        var paths = [0: Path()]
        var best: Word?
        var bestCost = Float.infinity
        for word in words {
            var punctuation = ""
            for i in word.tokens {
                let piece = originals[tokens[i].id]
                if i == word.tokens.upperBound - 1, [".", ",", "?", "!"].contains(piece) {
                    punctuation = piece
                    break
                }
                paths = advance(paths, token: tokens[i])
                if paths.isEmpty { return best }
            }
            let span = start..<word.tokens.upperBound
            let emitted = span.count - (punctuation.isEmpty ? 0 : 1)
            for (node, path) in paths {
                guard let term = nodes[node].term, path.cost <= bestCost,
                      path.changes * 2 < emitted,
                      path.cost <= Float(term.count) * Self.costPerCharacter else { continue }
                if path.cost == bestCost, let best, best.tokens == span, best.text <= term + punctuation { continue }
                // Require additional evidence before joining ordinary lowercase words.
                if word.tokens.lowerBound > start, !term.contains(where: { " -_".contains($0) }),
                   !path.caseEvidence,
                   path.changes == 0, tokens[span].allSatisfy({ $0.piece == $0.piece.lowercased() }) { continue }
                best = Word(text: term + punctuation, tokens: span)
                bestCost = path.cost
            }
            if !punctuation.isEmpty { break }
        }
        return best
    }

    func resolve(_ words: ArraySlice<Word>, tokens: [ParakeetToken]) -> ArraySlice<Word> {
        var remaining = words
        var result: [Word] = []
        while let first = remaining.first {
            let word = match(remaining, tokens: tokens) ?? first
            result.append(word)
            remaining = remaining.drop { $0.tokens.lowerBound < word.tokens.upperBound }
        }
        return result[...]
    }
}
