import Foundation
import Testing
@testable import OpenTodoDesignSystem

/// The row's notes preview is worked out once per notes text (issue #414).
@Suite("NotesPreview: remembered per notes text")
struct NotesPreviewCacheTests {
    /// Notes of every length around the limits, made of pieces with and without markup.
    static let samples: [String] = {
        let pieces = [
            "Oat milk", "**2 litres**", "- [ ] call Ada,", "# Heading", "> quoted;",
            "[the offers](https://example.com/a_b)",
            "Grüße aus Köln:", "~~gone~~", "`code`", "1. first", "---", "a", "word, word; word:", "\n", "\n\n", "   ",
            "👩‍👩‍👧 family", "<br>", "snake_case",
        ]
        var samples: [String] = []
        // A fixed sequence, so every run tests the same notes.
        var seed: UInt64 = 414
        func next() -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int(seed >> 33)
        }
        for count in [1, 2, 5, 10, 14, 15, 16, 17, 18, 20, 30, 60, 110, 120, 130, 200] {
            for _ in 0..<12 {
                var notes = ""
                for _ in 0..<count {
                    notes += pieces[next() % pieces.count]
                    notes += next() % 4 == 0 ? "\n" : " "
                }
                samples.append(notes)
            }
        }
        // Exactly at and around the preview's length, with and without more behind it.
        for length in 135...146 {
            samples.append(String(repeating: "a", count: length))
            samples.append(String(repeating: "ab ", count: length / 3) + String(repeating: "c", count: length % 3))
            samples.append(String(repeating: "a", count: length) + "\n" + String(repeating: "b ", count: 600))
        }
        return samples
    }()

    @Test("The remembered preview is the worked-out one")
    func sameText() {
        let cache = NotesPreviewCache()
        for notes in Self.samples where !notes.isEmpty {
            #expect(cache.text(for: notes) == NotesPreview.text(for: notes))
            #expect(cache.text(for: notes) == NotesPreview.text(for: notes), "The second answer is the same")
        }
        #expect(NotesPreview.cachedText(for: nil) == nil)
        #expect(NotesPreview.cachedText(for: "") == nil)
        #expect(NotesPreview.cachedText(for: "# Buy **milk**") == "Buy milk")
        #expect(NotesPreview.cachedText(for: "# Buy **milk**") == "Buy milk")
    }

    @Test("Worked out once per notes text, also for notes without a preview")
    func workedOutOnce() {
        let cache = NotesPreviewCache()
        for _ in 0..<50 {
            #expect(cache.text(for: "Oat milk, **2 litres**") == "Oat milk, 2 litres")
            #expect(cache.text(for: "---") == nil)
        }
        #expect(cache.computedCount == 2)
        #expect(cache.count == 2)
        // An edited note is another text.
        #expect(cache.text(for: "Oat milk, **3 litres**") == "Oat milk, 3 litres")
        #expect(cache.computedCount == 3)
    }

    @Test("More previews than the limit empty the cache instead of growing it")
    func bounded() {
        let cache = NotesPreviewCache(limit: 4)
        for index in 0..<4 { _ = cache.text(for: "note \(index)") }
        #expect(cache.count == 4)
        #expect(cache.text(for: "note 4") == "note 4")
        #expect(cache.count == 1)
        #expect(cache.text(for: "note 0") == "note 0", "Worked out again after the cache was emptied")
        #expect(cache.count == 2)
    }

    @Test("Long notes are not kept, and still have their preview")
    func longNotesNotKept() {
        let cache = NotesPreviewCache(limit: 4, longestCachedNotes: 32)
        let long = String(repeating: "word ", count: 20)
        #expect(cache.text(for: long) == NotesPreview.text(for: long))
        #expect(cache.count == 0)
        #expect(cache.computedCount == 0)
        // Bytes, not characters: 20 two-byte letters are over the 32-byte limit.
        _ = cache.text(for: String(repeating: "ü", count: 20))
        #expect(cache.count == 0)
        _ = cache.text(for: String(repeating: "u", count: 20))
        #expect(cache.count == 1)
    }

    @Test("Notes shown in rows are kept in memory until the account changes, then forgotten (issue #81)")
    func forgotten() {
        // The app's one cache, so the text is this test's own.
        let notes = "# Sentinel **\(UUID().uuidString)**"
        let preview = NotesPreview.cachedText(for: notes)
        #expect(NotesPreviewCache.shared.remembers(notes))
        NotesPreview.forgetCached()
        #expect(!NotesPreviewCache.shared.remembers(notes))
        #expect(NotesPreview.cachedText(for: notes) == preview, "Worked out again when a row asks")
    }

    @Test("Asked from several threads at once: every answer is right")
    func concurrent() async {
        let cache = NotesPreviewCache(limit: 8)
        let notes = (0..<40).map { "- [ ] **task \($0)** with `code`" }
        await withTaskGroup(of: Bool.self) { group in
            for round in 0..<8 {
                group.addTask {
                    notes.indices.allSatisfy { index in
                        let text = notes[(index + round) % notes.count]
                        return cache.text(for: text) == NotesPreview.text(for: text)
                    }
                }
            }
            for await isRight in group { #expect(isRight) }
        }
        #expect(cache.count <= 8)
    }
}
