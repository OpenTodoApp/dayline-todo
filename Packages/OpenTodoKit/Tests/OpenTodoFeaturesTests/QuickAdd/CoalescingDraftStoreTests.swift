import Foundation
import Synchronization
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import Testing

/// Quick Add's draft is written at most once per delay, not on every keystroke (WP-61,
/// issue #32), and still survives the app being terminated.
@Suite("Quick Add draft: coalesced writes")
@MainActor
struct CoalescingDraftStoreTests {
    private func draft(_ title: String) -> QuickAddDraft {
        QuickAddDraft(context: .inbox, title: title)
    }

    @Test("Typing a word writes the draft once, after the delay, with the last text")
    func coalescesKeystrokes() async {
        let base = InMemoryQuickAddDraftStore()
        let store = CoalescingQuickAddDraftStore(base, delay: .milliseconds(20))
        for end in "Buy milk".indices {
            store.save(draft(String("Buy milk"[...end])))
        }
        #expect(base.saveCount == 0, "Nothing is written while typing")
        #expect(store.hasUnwrittenDraft)
        #expect(store.load()?.title == "Buy milk", "The unwritten draft is what the store reads")

        #expect(await eventually { base.saveCount == 1 })
        #expect(base.draft?.title == "Buy milk")
        #expect(!store.hasUnwrittenDraft)
        #expect(await staysTrue(for: .milliseconds(60)) { base.saveCount == 1 }, "No second write without an edit")
    }

    @Test("Continuous typing is written every delay, not only when it pauses")
    func continuousTypingIsNotStarved() async {
        let base = InMemoryQuickAddDraftStore()
        let sleeper = DraftWriteSleeper()
        let store = CoalescingQuickAddDraftStore(base, delay: .milliseconds(500), sleep: sleeper.sleep)
        store.save(draft("B"))
        #expect(await eventually { sleeper.waiting == 1 }, "The first edit schedules a write")

        // More keys while the write waits: a debounce would start its wait again with each
        // one and, with continuous typing, never write.
        for title in ["Bu", "Buy", "Buy ", "Buy m"] {
            store.save(draft(title))
        }
        #expect(await staysTrue { sleeper.waiting == 1 }, "No new wait per keystroke")
        #expect(base.saveCount == 0)

        sleeper.wakeAll()
        #expect(await eventually { base.saveCount == 1 }, "Written when the delay is up, while typing goes on")
        #expect(base.draft?.title == "Buy m")

        store.save(draft("Buy milk"))
        #expect(await eventually { sleeper.waiting == 1 }, "The next edit schedules the next write")
        sleeper.wakeAll()
        #expect(await eventually { base.saveCount == 2 })
        #expect(base.draft?.title == "Buy milk")
    }

    @Test("Flush writes the unwritten draft at once, as when the app leaves the foreground")
    func flushWritesNow() async {
        let base = InMemoryQuickAddDraftStore()
        let store = CoalescingQuickAddDraftStore(base, delay: .seconds(60))
        store.save(draft("Call the plumber"))
        #expect(base.saveCount == 0)

        store.flush()
        #expect(base.saveCount == 1)
        #expect(base.draft?.title == "Call the plumber")
        #expect(!store.hasUnwrittenDraft)

        store.flush()
        #expect(base.saveCount == 1, "Nothing to write twice")
    }

    @Test("Saving or discarding removes the stored draft at once and drops the scheduled write")
    func removalIsImmediate() async {
        let base = InMemoryQuickAddDraftStore(draft: draft("From an earlier launch"))
        let store = CoalescingQuickAddDraftStore(base, delay: .milliseconds(20))
        store.save(draft("Buy milk"))
        store.save(nil)
        #expect(base.draft == nil, "Removed without waiting")
        #expect(store.load() == nil)
        #expect(!store.hasUnwrittenDraft)
        #expect(await staysTrue(for: .milliseconds(80)) { base.draft == nil }, "The dropped edit is never written")
    }

    @Test("A relaunch reads the flushed draft from the file")
    func survivesRelaunchThroughFile() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("quick-add-coalescing-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = CoalescingQuickAddDraftStore(FileQuickAddDraftStore(url: url), delay: .seconds(60))
        store.save(draft("Water the tomatoes"))
        #expect(FileQuickAddDraftStore(url: url).load() == nil, "Not written yet")

        store.flush()
        #expect(FileQuickAddDraftStore(url: url).load()?.title == "Water the tomatoes")
    }

    @Test("An account's closed store drops what the coalescing store writes later")
    func closedAccountStoreWritesNothing() {
        let file = InMemoryQuickAddDraftStore()
        let account = AccountQuickAddDraftStore(file)
        let store = CoalescingQuickAddDraftStore(account, delay: .seconds(60))
        store.save(draft("Typed on the first account"))
        account.close()
        store.flush()
        #expect(file.draft == nil)
        #expect(file.saveCount == 0)
    }

    @Test("Quick Add on a coalescing store writes no draft per keystroke and reads the unwritten one")
    func modelOnCoalescingStore() async {
        let repository = makeRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let base = InMemoryQuickAddDraftStore()
        let store = CoalescingQuickAddDraftStore(base, delay: .seconds(60))
        let first = QuickAddModel(
            repository: repository, projects: lists.projects, store: store,
            calendar: Fixtures.referenceCalendar, now: { Fixtures.referenceDate })
        first.present(in: .inbox)
        for title in ["B", "Bu", "Buy", "Buy ", "Buy m", "Buy mi", "Buy mil", "Buy milk"] {
            first.title = title
        }
        #expect(base.saveCount == 0, "No write per keystroke")

        // Read before anything was written.
        #expect(store.load()?.title == "Buy milk")
        // Another window on the same store keeps a draft of its own (audit E-8).
        let second = QuickAddModel(
            repository: repository, projects: lists.projects, store: store,
            calendar: Fixtures.referenceCalendar, now: { Fixtures.referenceDate })
        #expect(second.title.isEmpty)

        #expect(await first.save())
        #expect(base.draft == nil, "A saved task leaves no draft behind")
        #expect(base.saveCount == 2, "The draft as it was saved, in case the app ends then, and its removal")
    }
}

/// The app's two drafts, the windows' and the Mac's Quick Entry panel's, follow the account
/// through a ``QuickAddDraftSlot`` each (issue #253).
@Suite("Quick Add draft: the slot that follows the account")
@MainActor
struct QuickAddDraftSlotTests {
    private func draft(_ title: String) -> QuickAddDraft {
        QuickAddDraft(context: .inbox, title: title)
    }

    @Test("Typing into the slot's store is coalesced, and flush writes it at once")
    func coalescesAndFlushes() {
        let base = InMemoryQuickAddDraftStore()
        let slot = QuickAddDraftSlot(base, delay: .seconds(60))
        #expect(slot.store.base === base)
        for title in ["C", "Ca", "Cal", "Call"] {
            slot.store.save(draft(title))
        }
        #expect(base.saveCount == 0, "No write per keystroke")

        slot.flush()
        #expect(base.saveCount == 1)
        #expect(base.draft?.title == "Call")
        #expect(!slot.store.hasUnwrittenDraft)
    }

    @Test("The same store again keeps the slot's store and its unwritten draft")
    func sameBaseKeepsStore() {
        let base = InMemoryQuickAddDraftStore()
        let slot = QuickAddDraftSlot(base, delay: .seconds(60))
        let store = slot.store
        store.save(draft("Still typing"))

        slot.use(base)
        #expect(slot.store === store, "Models built on the store stay current")
        #expect(base.saveCount == 0, "Nothing written early")
        #expect(slot.store.load()?.title == "Still typing")
    }

    @Test("Another store: the previous draft is written into its own store first, the new one starts from its own")
    func anotherBaseFlushesPrevious() {
        let first = InMemoryQuickAddDraftStore()
        let second = InMemoryQuickAddDraftStore(draft: draft("Kept in the second store"))
        let slot = QuickAddDraftSlot(first, delay: .seconds(60))
        let previous = slot.store
        previous.save(draft("Typed for the first store"))

        slot.use(second)
        #expect(first.draft?.title == "Typed for the first store")
        #expect(!previous.hasUnwrittenDraft)
        #expect(slot.store !== previous)
        #expect(slot.store.base === second)
        #expect(slot.store.load()?.title == "Kept in the second store", "Never the first store's text")
        #expect(second.saveCount == 0)
    }

    @Test("A closed account's store drops the previous draft and what a model still open on it types")
    func closedAccountDropsDraft() {
        let file = InMemoryQuickAddDraftStore()
        let account = AccountQuickAddDraftStore(file)
        let slot = QuickAddDraftSlot(account, delay: .seconds(60))
        let previous = slot.store
        previous.save(draft("Typed before signing out"))

        // Sign-out closes the account's store before the app points the slot elsewhere.
        account.close()
        slot.use(InMemoryQuickAddDraftStore())
        previous.save(draft("Typed into a panel still open on the old account"))
        previous.flush()
        #expect(file.saveCount == 0)
        #expect(file.draft == nil)
        #expect(slot.store.load() == nil)
    }
}

/// A sleep that returns only when the test says so.
private final class DraftWriteSleeper: Sendable {
    private let continuations = Mutex<[CheckedContinuation<Void, Never>]>([])

    /// How many sleeps are waiting.
    var waiting: Int { continuations.withLock { $0.count } }

    @Sendable func sleep(_ duration: Duration) async throws {
        await withCheckedContinuation { continuation in
            continuations.withLock { $0.append(continuation) }
        }
    }

    /// Ends every waiting sleep.
    func wakeAll() {
        let waiting = continuations.withLock { continuations in
            defer { continuations.removeAll() }
            return continuations
        }
        for continuation in waiting { continuation.resume() }
    }
}
