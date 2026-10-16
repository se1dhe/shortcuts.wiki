import Foundation

/// Накопленные пары правок распознавания «распознано → правильно» для коррекции транскрипта.
/// Порядок значим: при переполнении вытесняется самая старая запись (LRU), новейшие выживают.
struct CorrectionGlossary: Codable, Equatable, Sendable {

    static let maxEntries = 300

    struct Entry: Codable, Equatable, Sendable {
        var original: String
        var corrected: String
    }

    private(set) var entries: [Entry]

    var pairs: [(String, String)] {
        entries.map { ($0.original, $0.corrected) }
    }

    init(entries: [Entry] = []) {
        self.entries = Array(entries.suffix(Self.maxEntries))
    }

    init(pairs: [(String, String)]) {
        self.entries = pairs.map { Entry(original: $0.0, corrected: $0.1) }
        if self.entries.count > Self.maxEntries {
            self.entries = Array(self.entries.suffix(Self.maxEntries))
        }
    }

    mutating func append(original: String, corrected: String) {
        let key = original.trimmingCharacters(in: .whitespacesAndNewlines)
        let value = corrected.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, !value.isEmpty, key != value else { return }
        entries.removeAll { $0.original == key }
        entries.append(Entry(original: key, corrected: value))
        if entries.count > Self.maxEntries {
            entries.removeFirst(entries.count - Self.maxEntries)
        }
    }

    /// Блок строк «распознано→правильно» для промпта LLM (последние = самые актуальные, не более `limit`)
    func promptBlock(limit: Int = 60) -> String {
        let capped = max(0, min(limit, entries.count))
        guard capped > 0 else { return "" }
        return entries.suffix(capped)
            .map { "\($0.original)→\($0.corrected)" }
            .joined(separator: "\n")
    }
}
