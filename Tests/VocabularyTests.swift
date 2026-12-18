import CoreML
import Testing
@testable import AnySpeechRecognizer
@testable import TypeAloud

struct VocabularyTests {
    @Test func topScores() throws {
        let ids = try MLMultiArray(shape: [1, 1, 1, 5], dataType: .int32)
        let scores = try MLMultiArray(shape: [1, 1, 1, 5], dataType: .float32)
        for (index, id) in [1, 1024, 3, 5, 6].enumerated() { ids[index] = NSNumber(value: id) }
        for (index, score) in [12, 11, 10, 3, 2].enumerated() { scores[index] = NSNumber(value: score) }
        let choices = VocabularyBoost.alternatives(ids: ids, logits: scores, winner: 1, blank: 1024)
        #expect(choices == [.init(id: 3, cost: 2)])
        #expect(VocabularyBoost.alternatives(ids: ids, logits: scores, winner: 2, blank: 1024).isEmpty)
    }

    @Test func fullMatches() throws {
        let vocabulary = ParakeetVocabulary(pieces: [" U", "T", "R", "A", "C", " you", "ck", ".", "ing", " track", " today"])
        let boost = try #require(VocabularyBoost(hints: ["YouTrack"], vocabulary: vocabulary))
        #expect(VocabularyBoost(hints: [], vocabulary: vocabulary) == nil)
        func token(_ id: Int, _ alternatives: [VocabularyBoost.Alternative] = []) -> ParakeetToken {
            ParakeetToken(alternatives: alternatives, id: id, piece: vocabulary.piece(for: id),
                          startSample: 0, endSample: 100, probability: 0.9)
        }
        func resolve(_ tokens: [ParakeetToken]) -> [String] {
            let words = vocabulary.words(for: tokens.map(\.id))
            return boost.resolve(words[...], tokens: tokens).map(\.text)
        }
        // Identical winning transcript, different runners-up from the audio.
        let prefix = [token(0, [.init(id: 5, cost: 2.7)]), token(1), token(2), token(3)]
        let match = prefix + [token(4, [.init(id: 6, cost: 8)])]
        #expect(resolve(match + [token(7), token(10)]) == ["YouTrack.", "today"])
        #expect(resolve(prefix + [token(4)]) == ["UTRAC"])
        #expect(resolve(match + [token(8)]) == ["UTRACing"])
        #expect(resolve([token(5), token(9)]) == ["you", "track"])
        #expect(resolve([]).isEmpty)
    }

    @Test func phraseBoundaries() throws {
        let vocabulary = ParakeetVocabulary(pieces: [" GPT", " live", " today", " T", "3", " code", "."])
        let boost = try #require(VocabularyBoost(hints: ["gpt-live", "T3 Code"], vocabulary: vocabulary))
        let tokens = vocabulary.pieces.enumerated().map { id, piece in
            ParakeetToken(id: id, piece: piece, startSample: id, endSample: id + 1, probability: 1)
        }
        let words = vocabulary.words(for: Array(tokens.indices))
        let result = boost.resolve(words[...], tokens: tokens)
        #expect(result.map(\.text) == ["gpt-live", "today", "T3 Code."])
        #expect(result.map(\.tokens) == [0..<2, 2..<3, 3..<7])
    }

    @MainActor @Test func dictionaryChanges() throws {
        let suite = "TypeAloudTest-" + UUID().uuidString
        let store = try #require(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }
        store.set(["YouTrack"], forKey: "dictionary")
        store.set(RecognitionEngine.parakeet.rawValue, forKey: "recognition")
        let session = Session(destination: nil, store: store)
        #expect(session.speech.vocabulary == ["YouTrack"])
        session.setEditorOpen(true)
        session.addWord("TypeAloud")
        session.removeWord("YouTrack")
        #expect(session.speech.vocabulary == ["YouTrack"])
        session.setEditorOpen(false)
        #expect(session.speech.vocabulary == ["TypeAloud"])
        session.recognition = .apple
        #expect(session.speech.vocabulary.isEmpty)
        session.recognition = .parakeet
        #expect(session.speech.vocabulary == ["TypeAloud"])
        session.boostVocabulary = false
        let reopened = Session(destination: nil, store: store)
        #expect(reopened.speech.vocabulary.isEmpty)
        #expect(reopened.dictionary == ["TypeAloud"])
    }
}
