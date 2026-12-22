import EventKit
import Foundation
import OpenTodoFeatures
import Testing
@testable import OpenTodo

@Suite("Calendar and avatar isolation")
struct CalendarAndAvatarIsolationTests {
    @Test("Cancelled loads and empty calendar filters never create an event store")
    func lazyStore() async {
        let source = EventKitCalendarSource()
        let interval = Date.distantPast..<Date.distantFuture
        await withTaskGroup(of: Bool.self) { group in
            for _ in 0..<32 {
                group.addTask { await source.events(in: interval, calendarIDs: []).isEmpty }
                group.addTask {
                    withUnsafeCurrentTask { $0?.cancel() }
                    let calendars = await source.calendars()
                    let events = await source.events(in: interval, calendarIDs: ["fixture"])
                    return calendars.isEmpty && events.isEmpty
                }
            }
            for await empty in group { #expect(empty) }
        }
        #expect(await !source.hasCreatedStore)
    }

    @Test(
        "A change on the device right after the source is asked for changes is reported, without an event store",
        .timeLimit(.minutes(1)))
    func earlyChange() async {
        for _ in 0..<20 {
            // Its own center: the running app's calendar events hear nothing of it.
            let notifications = NotificationCenter()
            let source = EventKitCalendarSource(notifications: notifications)
            let changes = source.changes()
            notifications.post(name: .EKEventStoreChanged, object: nil)
            var isReported = false
            for await _ in changes {
                isReported = true
                break
            }
            #expect(isReported)
            #expect(await !source.hasCreatedStore)
        }
    }

    @Test("Concurrent avatar decodes share no image state and respect cancellation")
    func avatarCancellation() async throws {
        // A synthetic 1 x 1 PNG. Successful decodes prove the cancelled requests had valid input.
        let png = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAA"
            + "C0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
        let bytes = try #require(Data(base64Encoded: png))
        await withTaskGroup(of: Bool.self) { group in
            for i in 0..<32 {
                group.addTask {
                    let cancelled = i.isMultiple(of: 2)
                    if cancelled { withUnsafeCurrentTask { $0?.cancel() } }
                    let picture = await AvatarDecoder.picture(from: bytes, maxPixelSize: 1)
                    if cancelled { return picture == nil }
                    return picture?.image.width == 1 && picture?.image.height == 1
                }
            }
            for await correct in group { #expect(correct) }
        }
    }
}
