extension LiveRepository {
    /// Whether this repository can complete a repeating task, which only the server does. An
    /// encrypted session without a way to ask it refuses every such completion.
    public nonisolated var completesOccurrences: Bool { occurrences != nil }
}
