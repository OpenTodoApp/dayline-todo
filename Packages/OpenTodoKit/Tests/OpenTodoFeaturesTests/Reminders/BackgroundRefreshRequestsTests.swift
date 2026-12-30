import Foundation
import Synchronization
import Testing
@testable import OpenTodoFeatures

/// The requests for the next background refresh (issue #303): iOS ends the app for a
/// request whose task was never registered, so nothing is submitted before a registration
/// the system took, and the task is registered only once.
@Suite("Background refresh requests")
struct BackgroundRefreshRequestsTests {
    /// Records the submitted requests' earliest start; can fail like the simulator does.
    final class System: Sendable {
        private let state = Mutex<(submitted: [Date], fails: Bool)>(([], false))

        var submitted: [Date] { state.withLock { $0.submitted } }

        func failSubmissions() { state.withLock { $0.fails = true } }

        func requests(interval: TimeInterval = 3_600) -> BackgroundRefreshRequests {
            BackgroundRefreshRequests(interval: interval) { [self] earliestBeginDate in
                try state.withLock { state in
                    if state.fails { throw CocoaError(.featureUnsupported) }
                    state.submitted.append(earliestBeginDate)
                }
            }
        }
    }

    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    @Test("Nothing is submitted before the task is registered (fixture data going to the background)")
    func notRegistered() {
        let system = System()
        let requests = system.requests()
        #expect(!requests.scheduleNext(now: now))
        #expect(!requests.isRegistered)
        #expect(system.submitted.isEmpty)
    }

    @Test("Nothing is submitted when the system refused the registration")
    func refused() {
        let system = System()
        let requests = system.requests()
        #expect(!requests.register { false })
        #expect(!requests.isRegistered)
        #expect(!requests.scheduleNext(now: now))
        #expect(system.submitted.isEmpty)
    }

    @Test("After the registration, a request starts at the earliest one interval later")
    func registered() {
        let system = System()
        let requests = system.requests(interval: 3_600)
        #expect(requests.register { true })
        #expect(requests.isRegistered)
        #expect(requests.scheduleNext(now: now))
        #expect(requests.scheduleNext(now: now.addingTimeInterval(60)))
        #expect(system.submitted == [now.addingTimeInterval(3_600), now.addingTimeInterval(3_660)])
    }

    @Test("Only the first call registers; a later one keeps the first answer")
    func registersOnce() {
        let calls = Mutex(0)
        let refusing = System().requests()
        let refuse = {
            calls.withLock { $0 += 1 }
            return false
        }
        let accept = {
            calls.withLock { $0 += 1 }
            return true
        }
        #expect(!refusing.register(refuse))
        #expect(!refusing.register(accept))
        #expect(calls.withLock { $0 } == 1)
        #expect(!refusing.isRegistered)

        let accepting = System().requests()
        #expect(accepting.register(accept))
        #expect(accepting.register(refuse))
        #expect(calls.withLock { $0 } == 2)
        #expect(accepting.isRegistered)
    }

    @Test("A submission the system refuses is ignored")
    func failedSubmission() {
        let system = System()
        let requests = system.requests()
        requests.register { true }
        system.failSubmissions()
        #expect(!requests.scheduleNext(now: now))
        #expect(system.submitted.isEmpty)
    }

    @Test("The identifier is the one the Info.plist permits")
    func identifierMatchesInfoPlist() throws {
        #expect(
            BackgroundRefreshRequests.identifier(bundleIdentifier: "com.example.opentodo")
                == "com.example.opentodo.refresh")
        // Tests/OpenTodoFeaturesTests/Reminders/ → the repository root, five levels up.
        var root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        for _ in 0..<5 { root.deleteLastPathComponent() }
        let data = try Data(contentsOf: root.appendingPathComponent("Config/OpenTodo-Info.plist"))
        let plist = try #require(
            try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        let permitted = try #require(plist["BGTaskSchedulerPermittedIdentifiers"] as? [String])
        // Xcode puts the app's bundle identifier in for the build setting. Both tasks
        // (issue #377): the refresh and the longer run that needs a network.
        #expect(
            BackgroundRefreshRequests.processingIdentifier(bundleIdentifier: "com.example.opentodo")
                == "com.example.opentodo.sync")
        #expect(
            permitted == [
                BackgroundRefreshRequests.identifier(bundleIdentifier: "$(PRODUCT_BUNDLE_IDENTIFIER)"),
                BackgroundRefreshRequests.processingIdentifier(bundleIdentifier: "$(PRODUCT_BUNDLE_IDENTIFIER)"),
            ])
        #expect(Set(permitted).count == permitted.count)
        // BGAppRefreshTask needs the "fetch" background mode, BGProcessingTask "processing".
        let modes = try #require(plist["UIBackgroundModes"] as? [String])
        #expect(Set(modes) == ["fetch", "processing", "remote-notification"])
    }
}
