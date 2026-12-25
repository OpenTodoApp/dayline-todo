import Foundation

/// The names ``QuickAddCompletion`` searches, each in the forms it compares: worked out when a search first
/// needs them, not again with every character typed.
///
/// A form depends on the characters of its name alone, on no locale, so it never goes out of date. Which
/// labels and projects there are, their order, IDs, parents and restore marks come with every search and
/// are never kept here. Each Quick Add has its own names, so no account sees another's.
struct QuickAddSearchNames {
    var labels = NameForms()
    var projects = NameForms()

    /// One name in every form a search compares it in.
    final class Name {
        /// The characters of the name, exactly.
        let text: String
        private(set) lazy var folded = ProjectMatcher.folded(text)
        private(set) lazy var normalized = folded.filter { $0.isLetter || $0.isNumber }
        private(set) lazy var words = folded.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        /// With the `/` of a path.
        private(set) lazy var path = folded.filter { $0.isLetter || $0.isNumber || $0 == "/" }
        /// As one word of a path: "PaperWork" for "Paper Work".
        private(set) lazy var pathWord = text.filter { $0.isLetter || $0.isNumber }

        init(_ text: String) {
            self.text = text
        }
    }

    /// The names of one kind.
    struct NameForms {
        private var names: [ExactText: Name] = [:]
        private var lookups = 0

        /// For tests: how many names are kept.
        var count: Int { names.count }

        mutating func callAsFunction(_ text: String) -> Name {
            lookups += 1
            if let name = names[ExactText(text: text)] { return name }
            let name = Name(text)
            names[ExactText(text: text)] = name
            return name
        }

        /// Ends a search: once most of the names were not looked up in it, all are forgotten.
        mutating func endSearch() {
            if names.count > 2 * lookups { names = [:] }
            lookups = 0
        }
    }

    /// Equal only with the same Unicode scalars: "é" as one and as two of them are the same `String`.
    private struct ExactText: Hashable {
        let text: String

        static func == (a: Self, b: Self) -> Bool { a.text.utf8.elementsEqual(b.text.utf8) }
        func hash(into hasher: inout Hasher) { hasher.combine(text) }
    }
}
