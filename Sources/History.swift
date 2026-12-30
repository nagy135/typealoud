import AppKit

@MainActor
final class History: ObservableObject {
    struct Entry: Identifiable, Codable {
        let id: UUID
        let date: Date
        let text: String

        @MainActor
        func copy(to board: NSPasteboard = .general) -> Bool {
            board.clearContents()
            return board.setString(text, forType: .string)
        }
    }

    static let limit = 50
    private let store: UserDefaults
    @Published private(set) var entries: [Entry]

    init(store: UserDefaults) {
        self.store = store
        if let data = store.data(forKey: "history"),
           let saved = try? JSONDecoder().decode([Entry].self, from: data) {
            entries = saved
        } else {
            entries = []
        }
    }

    func record(_ text: String) {
        guard text.contains(where: { !$0.isWhitespace }) else { return }
        entries.insert(Entry(id: UUID(), date: Date(), text: text), at: 0)
        if entries.count > Self.limit { entries.removeLast(entries.count - Self.limit) }
        store.set(try? JSONEncoder().encode(entries), forKey: "history")
    }

    func clear() {
        entries = []
        store.removeObject(forKey: "history")
    }
}
