import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import Testing
@testable import OpenTodoFeatures
@testable import OpenTodoRepository

/// Issue #81: "#Plans #Hobby" names two projects of this device, and Plans goes. That only Hobby is left is nothing the
/// user did, and others can see what is in it. `LiveTwoNamesTests` has the line that the server read as Plans. Here are
/// the readings of this device alone, which takes neither of two names, and every other way to get there.
/// Synthetic data only.
@Suite("A project named in Quick Add goes, and another #word stays", .serialized, .timeLimit(.minutes(5)))
@MainActor
struct LiveLostNameTests {
    typealias Names = LiveTwoNamesTests
    typealias Device = LiveTwoNamesTests.Device
    typealias Loss = LiveTwoNamesTests.Loss
    typealias Reader = LiveTwoNamesTests.Reader

    private nonisolated static let title = Names.title
    private let names = Names()

    /// Plans is Alex's, or the account's own if another device deletes it. Hobby and Garden are Alex's.
    private static func device(_ loss: Loss = .revoked, readBy reader: Reader = .device) async throws -> Device {
        try await Device(
            ["Plans": "plans", "Hobby": "hobby", "Garden": "garden"],
            shared: loss == .deleted ? ["hobby", "garden"] : ["plans", "hobby", "garden"], readBy: reader)
    }

    // MARK: - What the form showed, and what comes then

    /// What the form shows of "#Plans #Hobby" when Plans goes.
    enum Shown: String, CaseIterable, Sendable {
        /// The device read "#Plans" alone, the server both.
        case plans = "Plans"
        /// Typing paused, and the device took neither name.
        case neither = "neither name"
        /// The user hasn't paused.
        case unread = "nothing read"

        @MainActor
        func type(on device: Device, readBy reader: Reader = .device, among other: String = "") async throws {
            let opened = device.add.projectID
            device.type(LiveLostNameTests.title + " #Plans")
            if self == .plans, reader == .device { try await device.pause() }
            device.type(" #Hobby" + other)
            if self == .neither || (self == .plans && reader == .server) { try await device.pause() }
            try #require(device.add.projectID == (self == .plans ? "plans" : opened))
        }
    }

    /// What comes then. Nothing of it names Hobby again.
    enum Then: String, CaseIterable, Sendable {
        case added = "Add at once"
        case typedOn = "typed on, Add at once"
        case typedOnAndRead = "typed on, read"
        case typedOnOffline = "typed on offline"
        case typedOnUnheard = "typed on before the window lists it"
        case letter = "the last letter typed again"
        case plansTyped = "#Plans typed again"
        case relaunched = "relaunched, typed on"
        case goneAfterRelaunch = "relaunched, then gone, typed on"
        case goneMeanwhile = "gone while the app was closed, typed on"
        case letterAfterRelaunch = "relaunched, the last letter typed again"
        case plansTypedAfterRelaunch = "refused, relaunched, #Plans typed again"
        case relaunchedAfterPlansTyped = "#Plans typed again, relaunched, typed on"

        @MainActor
        func perform(on device: Device, _ loss: Loss) async throws {
            if self == .goneAfterRelaunch { try await device.relaunch() }
            if self == .goneMeanwhile { device.quit() }
            try await device.lose(loss, isListed: self != .typedOnUnheard)
            switch self {
            case .added: break
            case .typedOn, .typedOnUnheard, .goneAfterRelaunch: device.type(" today")
            case .typedOnAndRead:
                device.type(" today")
                try await device.pause()
            case .typedOnOffline:
                device.set(offline: true)
                device.type(" today")
            case .letter, .letterAfterRelaunch:
                if self == .letterAfterRelaunch { try await device.relaunch() }
                LiveRestoreTypedProjectTests.delete(1, in: device.add)
                device.type("y")
            case .plansTyped: try device.retype("#Plans")
            case .relaunched, .goneMeanwhile:
                try await device.relaunch()
                device.type(" today")
            case .plansTypedAfterRelaunch:
                device.type(" today")
                #expect(try await device.press() == false)
                try await device.relaunch()
                try device.retype("#Plans")
            case .relaunchedAfterPlansTyped:
                try device.retype("#Plans")
                try await device.relaunch()
                device.type(" today")
            }
        }
    }

    struct Way: Sendable, CustomTestStringConvertible {
        var reader = Reader.device
        var shown: Shown
        var then: Then
        var testDescription: String { "\(reader) shows \(shown.rawValue), \(then.rawValue)" }

        /// Not typed on, a form that shows the Inbox means the Inbox: ``LiveLostNameTests/shownTarget(_:_:)``.
        static let onDevice = Shown.allCases.flatMap { shown in Then.allCases.map { Way(shown: shown, then: $0) } }
            .filter { $0.shown != .neither || $0.then != .added }
        static let withServer = [Shown.plans, .unread].flatMap { shown in
            Then.allCases.map { Way(reader: .server, shown: shown, then: $0) }
        }
    }

    @Test("The name that is left doesn't get the text", arguments: Loss.allCases, Way.onDevice + Way.withServer)
    func waits(_ loss: Loss, _ way: Way) async throws {
        let device = try await Self.device(loss, readBy: way.reader)
        defer { device.close() }
        try await way.shown.type(on: device, readBy: way.reader)
        try await way.then.perform(on: device, loss)
        try await names.expectWaiting(device)
        #expect(device.add.projectID != "hobby")
        device.set(offline: false)
        #expect(try await device.places() == .nowhere, "Nor later")
    }

    @Test(
        "Not typed on, the text goes where the form showed it all the time", arguments: Loss.allCases,
        [nil, "garden", "hobby"] as [ProjectID?])
    func shownTarget(_ loss: Loss, _ opened: ProjectID?) async throws {
        let device = try await Self.device(loss)
        defer { device.close() }
        if let opened { device.add.present(in: .project(opened)) }
        try await Shown.neither.type(on: device)
        try await device.lose(loss)
        #expect(device.add.projectID == opened)
        try await names.expectSaved(device, in: opened, titled: Self.title + " #Plans #Hobby")
    }

    @Test(
        "Nor does the shared project the form was opened in get it, once the line is read again",
        arguments: Shown.allCases,
        ["garden", "hobby"] as [ProjectID])
    func openedElsewhere(_ shown: Shown, _ opened: ProjectID) async throws {
        for reader in shown == .neither ? [Reader.device] : [.device, .server] {
            let note: Comment = "\(reader)"
            let device = try await Self.device(readBy: reader)
            defer { device.close() }
            device.add.present(in: .project(opened))
            try await shown.type(on: device, readBy: reader)
            try await device.lose(.revoked)
            device.type(" today")
            try await names.expectWaiting(device, note)
            try device.choose("garden")
            try await names.expectSaved(device, in: "garden", titled: Self.title + " #Plans #Hobby", note)
        }
    }

    // MARK: - The user names a project again

    /// How the user says where the text goes.
    enum Named: String, CaseIterable, Sendable {
        case typed = "#Hobby typed again"
        case picked = "Hobby picked from the suggestions"
        case chosen = "Hobby in the menu"
        case inbox = "the Inbox in the menu"
        case plansDeleted = "#Plans deleted"
        case plansQuoted = "#Plans in quotes"

        var project: ProjectID? { self == .inbox ? nil : "hobby" }
        var title: String {
            switch self {
            case .typed, .picked: LiveLostNameTests.title + " #Plans"
            case .chosen, .inbox: LiveLostNameTests.title + " #Plans #Hobby"
            case .plansDeleted: LiveLostNameTests.title
            case .plansQuoted: LiveLostNameTests.title + " \"#Plans\""
            }
        }

        @MainActor
        func perform(on device: Device) throws {
            let add = device.add
            switch self {
            case .typed: try device.retype("#Hobby")
            case .picked:
                let name = try #require(add.title.range(of: "#Hobby"))
                add.title = add.title.replacingCharacters(in: name, with: "#Ho")
                let line = add.title
                let end = line.distance(from: line.startIndex, to: try #require(line.range(of: "#Ho")).upperBound)
                let suggestions = try #require(add.completion(caret: end))
                _ = add.accept(try #require(suggestions.items.first { $0.name == "Hobby" }), of: suggestions)
            case .chosen: try device.choose("hobby")
            case .inbox: try device.choose(nil)
            case .plansDeleted: add.title = add.title.replacingOccurrences(of: "#Plans ", with: "")
            case .plansQuoted: add.title = add.title.replacingOccurrences(of: "#Plans", with: "\"#Plans\"")
            }
        }
    }

    /// Whether the app is started again in between.
    enum Opened: String, CaseIterable, Sendable {
        case once = "Add for the first time"
        case refused = "after Add was refused"
        case againBefore = "opened again before the loss"
        case againAfter = "opened again after Add was refused"
    }

    @Test(
        "Once the user names a project again, the text goes there, once", arguments: Named.allCases, Shown.allCases)
    func namedAgain(_ named: Named, _ shown: Shown) async throws {
        let ways = Opened.allCases.flatMap { opened in
            (shown == .neither ? [Reader.device] : [.device, .server]).map { (reader: $0, opened: opened) }
        }
        for way in ways {
            let note: Comment = "\(way.reader), \(way.opened.rawValue)"
            let device = try await Self.device(readBy: way.reader)
            defer { device.close() }
            try await shown.type(on: device, readBy: way.reader)
            if way.opened == .againBefore { try await device.relaunch() }
            try await device.lose(.revoked)
            device.type(" today")
            if way.opened != .once { try await names.expectWaiting(device, note) }
            if way.opened == .againAfter { try await device.relaunch() }
            try named.perform(on: device)
            if way.opened == .againAfter, named == .plansDeleted || named == .plansQuoted {
                // The stored line says that the projects changed since, not which. So "#Hobby" has to be typed again.
                try await names.expectWaiting(device, note)
                try device.retype("#Hobby")
            }
            #expect(try await device.places() == .nowhere, "The choice alone saves nothing")
            try await names.expectSaved(device, in: named.project, titled: named.title, note)
        }
    }

    @Test("A name typed after the loss is a new one, beside the one that is gone", arguments: [Reader.device, .server])
    func newName(_ reader: Reader) async throws {
        let device = try await Self.device(readBy: reader)
        defer { device.close() }
        device.type(Self.title + " #Plans")
        try await device.pause()
        #expect(device.add.projectID == "plans")
        try await device.lose(.revoked)
        try await names.expectWaiting(device)
        device.type(" #Garden")
        try await names.expectSaved(device, in: "garden", titled: Self.title + " #Plans")
    }

    /// The device shows it, and so does the server: the first name counts.
    @Test("A project that the form shows keeps the text when one behind it goes", arguments: [Reader.device, .server])
    func behind(_ reader: Reader) async throws {
        let device = try await Self.device(readBy: reader)
        defer { device.close() }
        device.type(Self.title + " #Hobby")
        try await device.pause()
        device.type(" #Plans")
        #expect(device.add.projectID == "hobby")
        try await device.lose(.revoked)
        device.type(" today")
        try await names.expectSaved(device, in: "hobby", titled: Self.title + " #Plans")
    }

    /// The server takes the first name, whatever stands behind it.
    @Test("Of a line that nobody read, the server's first name still counts when one behind it goes")
    func behindUnread() async throws {
        let device = try await Self.device(readBy: .server)
        defer { device.close() }
        device.type(Self.title + " #Hobby #Plans")
        try await device.lose(.revoked)
        try await names.expectSaved(device, in: "hobby", titled: Self.title + " #Plans")
    }

    @Test(
        "A name picked from the suggestions before the loss is chosen, unless the form took neither since",
        arguments: [false, true])
    func pickedBefore(isRead: Bool) async throws {
        let device = try await Self.device()
        defer { device.close() }
        device.type(Self.title + " #Plans")
        try await device.pause()
        device.type(" #Ho")
        let suggestions = try #require(device.add.completion(caret: device.add.title.count))
        _ = device.add.accept(try #require(suggestions.items.first { $0.name == "Hobby" }), of: suggestions)
        #expect(device.add.projectName == "Hobby")
        if isRead {
            try await device.pause()
            #expect(device.add.projectID == nil)
            try await device.lose(.revoked)
            device.type("today")
            return try await names.expectWaiting(device)
        }
        try await device.lose(.revoked)
        try await names.expectSaved(device, in: "hobby", titled: Self.title + " #Plans")
    }

    /// "#Hobby" was typed before this device had Plans at all.
    @Test("A project that came after the first name was typed, and goes again, doesn't leave it the text")
    func cameBetween() async throws {
        let device = try await Device(
            ["Hobby": "hobby", "Garden": "garden"], shared: ["hobby", "garden"], readBy: .device)
        defer { device.close() }
        device.type(Self.title + " #Hobby")
        try await device.share("plans", named: "Plans")
        device.type(" #Plans")
        try await device.pause()
        #expect(device.add.projectID == nil)
        try await device.lose(.revoked)
        device.type(" today")
        try await names.expectWaiting(device)
        try device.retype("#Hobby")
        try await names.expectSaved(device, in: "hobby", titled: Self.title + " #Plans")
    }

    // MARK: - Three names

    @Test("Of three names, the last one doesn't get the text when both others go", arguments: Shown.allCases)
    func three(_ shown: Shown) async throws {
        for reader in shown == .neither ? [Reader.device] : [.device, .server] {
            let note: Comment = "\(reader)"
            let device = try await Self.device(readBy: reader)
            defer { device.close() }
            try await shown.type(on: device, readBy: reader, among: " #Garden")
            try await device.lose(.revoked)
            device.type(" today")
            // This device goes on to read two names, and takes neither.
            if shown == .plans || reader == .server { try await names.expectWaiting(device, note) }
            try await device.revoke("hobby", named: "Hobby")
            device.type(" 9am")
            try await names.expectWaiting(device, note)
            try device.retype("#Garden")
            try await names.expectSaved(device, in: "garden", titled: Self.title + " #Plans #Hobby", note)
        }
    }

    // MARK: - Chosen by hand before

    enum Chosen: String, CaseIterable, Sendable {
        case inbox = "the Inbox in the menu"
        case cleared = "the × of the chip"
        case hobby = "Hobby in the menu"
        case garden = "Garden in the menu"

        var project: ProjectID? {
            switch self {
            case .inbox, .cleared: nil
            case .hobby: "hobby"
            case .garden: "garden"
            }
        }
    }

    @Test("What the user chose by hand stands, also after a relaunch", arguments: Chosen.allCases, [false, true])
    func chosen(_ chosen: Chosen, isRelaunched: Bool) async throws {
        for (reader, shown) in [
            (Reader.device, Shown.plans), (.device, .neither), (.device, .unread), (.server, .plans),
        ] {
            let note: Comment = "\(reader) shows \(shown.rawValue)"
            let device = try await Self.device(readBy: reader)
            defer { device.close() }
            try await shown.type(on: device, readBy: reader)
            if chosen == .cleared { device.add.clear(.project) } else { try device.choose(chosen.project) }
            if isRelaunched { try await device.relaunch() }
            try await device.lose(.revoked)
            device.type(" today")
            try await device.pause()
            #expect(device.add.projectID == chosen.project, note)
            try await names.expectSaved(
                device, in: chosen.project, titled: Self.title + " #Plans #Hobby", note)
        }
    }

    @Test("Without recognition the names are text of an Inbox task", arguments: [false, true])
    func withoutRecognition(isSwitchedOffLater: Bool) async throws {
        let device = try await Self.device()
        defer { device.close() }
        device.recognition.isOn = isSwitchedOffLater
        device.type(Self.title + " #Plans #Hobby")
        try await device.lose(.revoked)
        if isSwitchedOffLater {
            try await names.expectWaiting(device)
            device.recognition.isOn = false
        }
        device.type(" today")
        try await names.expectSaved(device, in: nil, titled: Self.title + " #Plans #Hobby today")
    }

    // MARK: - The project is still there, but not for these words

    enum Change: String, CaseIterable, Sendable {
        case archived, renamed
        case readOnly = "the user may only read it"
    }

    @Test(
        "A project that is archived, renamed or read-only doesn't leave the text to the other one",
        arguments: Change.allCases, [Reader.device, .server])
    func changed(_ change: Change, readBy reader: Reader) async throws {
        for shown in reader == .server ? [Shown.plans] : [.plans, .neither] {
            let note: Comment = "\(shown.rawValue)"
            let device = try await Self.device(readBy: reader)
            defer { device.close() }
            try await shown.type(on: device, readBy: reader)
            try await device.change(change)
            device.type(" today")
            if change == .renamed, shown == .plans {
                // The project of the words is the same one under its new name.
                try await names.expectSaved(device, in: "plans", titled: Self.title + " #Hobby", note)
            } else if change == .readOnly, shown == .neither {
                // The line names it as before.
                try await names.expectSaved(device, in: nil, titled: Self.title + " #Plans #Hobby", note)
            } else {
                try await names.expectWaiting(device, note)
            }
        }
    }

    // MARK: - A server restore

    /// What the restored server has of Plans. Hobby is Alex's as before.
    enum Restored: String, CaseIterable, Sendable {
        case nothing
        case same = "the same project"
        case otherOwner = "another owner's project with its ID"
        case namesake = "another project with its name"
    }

    @Test(
        "After a server restore only the same project gets the text", arguments: Restored.allCases,
        [Reader.device, .server])
    func restored(_ restored: Restored, readBy reader: Reader) async throws {
        for isRelaunched in [false, true] {
            let note: Comment = "relaunched: \(isRelaunched)"
            let device = try await Self.device(readBy: reader)
            defer { device.close() }
            try await Shown.plans.type(on: device, readBy: reader)
            try await device.restore(restored)
            if isRelaunched { try await device.relaunch() }
            device.type(" today")
            guard restored != .same else {
                try await names.expectSaved(device, in: "plans", titled: Self.title + " #Hobby", note)
                continue
            }
            try await names.expectWaiting(device, note)
            try device.choose("hobby")
            try await names.expectSaved(device, in: "hobby", titled: Self.title + " #Plans #Hobby", note)
        }
    }

    // MARK: - Late answers and an ended session

    @Test("An answer from before the loss gives the text to nobody", arguments: Loss.allCases, [false, true])
    func lateAnswer(_ loss: Loss, isAdding: Bool) async throws {
        let device = try await Self.device(loss, readBy: .server)
        defer { device.close() }
        device.type(Self.title + " #Plans #Hobby")
        try device.expectQuestion()
        await device.answers.arm()
        let add = device.add
        let reading = Task {
            if isAdding { return await add.save() }
            await add.parseNow()
            return false
        }
        try await device.answers.reached()
        try await device.lose(loss)
        await device.answers.release()
        #expect(await reading.value == false)
        #expect(device.add.projectID != "hobby")
        try await names.expectWaiting(device)
        device.type(" today")
        try await names.expectWaiting(device, "Typed on")
    }

    /// The server took "#Plans" before and passes over it now. This device still has the project.
    @Test(
        "The server's answer after the loss doesn't give the text away before this device has synced",
        arguments: [false, true])
    func unsynced(isAdding: Bool) async throws {
        let device = try await Self.device(readBy: .server)
        defer { device.close() }
        try await Shown.plans.type(on: device, readBy: .server)
        device.endAccess(to: "plans", named: "Plans")
        device.type(" today")
        try await device.pause()
        #expect(device.add.projectName == "Plans")
        if isAdding {
            // As for "#Plans" alone: the task is for Plans, and the server refuses it.
            #expect(try await device.press())
            #expect(device.add.lastSaved?.task.projectID == "plans")
            let places = try await device.places()
            #expect(places.queued == ["plans"])
            #expect(!(places.stored + places.sent).contains { $0 != "plans" })
        } else {
            try await device.lose(.revoked)
            try await names.expectWaiting(device)
        }
    }

    @Test("A session that ends while Add waits for the server saves nothing, and neither does the next one")
    func endedSession() async throws {
        let device = try await Self.device(readBy: .server)
        defer { device.close() }
        // The server has not said yet what "#Plans" is.
        try await Shown.unread.type(on: device, readBy: .server)
        try await device.lose(.revoked)
        try device.expectQuestion()
        await device.answers.arm()
        let add = device.add
        let saving = Task { await add.save() }
        try await device.answers.reached()
        device.quit()
        await device.answers.release()
        #expect(await saving.value == false)
        #expect(try await device.places() == .nowhere)
        try await device.relaunch()
        try await names.expectWaiting(device)
    }

    // MARK: - The server's first answer, before this device has synced

    /// Why the server passes over "#Plans", although this device has the project.
    enum Unheard: String, CaseIterable, Sendable {
        case revoked = "the access to it has ended"
        case purged = "its owner has deleted it"
        case deleted = "another device has deleted it"
        case unsent = "it was made here and isn't sent yet"

        var loss: Loss? {
            switch self {
            case .revoked: .revoked
            case .purged: .purged
            case .deleted: .deleted
            case .unsent: nil
            }
        }

        /// The server reads the lines, and has never taken Plans in this form.
        @MainActor
        func device(openedIn project: ProjectID? = nil) async throws -> Device {
            let device: Device
            if let loss {
                device = try await LiveLostNameTests.device(loss, readBy: .server)
                device.loseUnheard(loss)
            } else {
                device = try await Device(["Hobby": "hobby", "Garden": "garden"], shared: ["hobby", "garden"])
                try await device.make("plans", named: "Plans")
            }
            if let project { device.add.present(in: .project(project)) }
            return device
        }
    }

    /// What the user does with "#Plans #Hobby". Nothing of it names Hobby again.
    enum Course: String, CaseIterable, Sendable {
        case added = "Add at once"
        case read = "read"
        case readTwice = "read twice"
        case typedOn = "read, typed on"
        case typedOnAndRead = "read, typed on, read again"
        case refusedAndTypedOn = "Add, typed on"
        case relaunched = "relaunched"
        case readAndRelaunched = "read, relaunched, read"
        case refusedAndRelaunched = "Add, relaunched, typed on"
        case firstOffline = "Add offline, then online"
        case letter = "read, the last letter typed again"
        case plansTyped = "read, #Plans typed again"
        case inFront = "#Plans typed in front of the Hobby that the form shows"
        case inFrontAndRead = "#Plans typed in front of it, read"

        /// The stored line doesn't say which projects there were, so "#Plans" is typed again once the server has it.
        var isRelaunched: Bool { [.relaunched, .readAndRelaunched, .refusedAndRelaunched].contains(self) }

        @MainActor
        func perform(on device: Device) async throws {
            if self == .inFront || self == .inFrontAndRead {
                device.type(LiveLostNameTests.title + " #Hobby")
                try await device.pause()
                try #require(device.add.projectID == "hobby")
                LiveRestoreTypedProjectTests.type("#Plans ", in: device.add, at: LiveLostNameTests.title.count + 1)
                if self == .inFrontAndRead { try await device.pause() }
                return
            }
            device.type(LiveLostNameTests.title + " #Plans #Hobby")
            switch self {
            case .added, .inFront, .inFrontAndRead: break
            case .read: try await device.pause()
            case .readTwice:
                try await device.pause()
                try await device.pause()
            case .typedOn, .typedOnAndRead:
                try await device.pause()
                device.type(" today")
                if self == .typedOnAndRead { try await device.pause() }
            case .refusedAndTypedOn:
                #expect(try await device.press() == false)
                device.type(" today")
            case .relaunched: try await device.relaunch()
            case .readAndRelaunched:
                try await device.pause()
                try await device.relaunch()
                try await device.pause()
            case .refusedAndRelaunched:
                #expect(try await device.press() == false)
                try await device.relaunch()
                device.type(" today")
            case .firstOffline:
                device.set(offline: true)
                #expect(try await device.press() == false)
                device.set(offline: false)
            case .letter:
                try await device.pause()
                LiveRestoreTypedProjectTests.delete(1, in: device.add)
                device.type("y")
            case .plansTyped:
                try await device.pause()
                try device.retype("#Plans")
            }
        }
    }

    /// The device has both projects, and the server names only the shared one.
    @Test(
        "The server's first answer doesn't give the text to the other project of the line", arguments: Unheard.allCases,
        Course.allCases)
    func firstAnswer(_ unheard: Unheard, _ course: Course) async throws {
        let device = try await unheard.device()
        defer { device.close() }
        try await course.perform(on: device)
        #expect(device.add.projectID != "hobby" || course == .inFront, "The form doesn't show it either")
        try await device.expectUnheard()
        try await names.expectWaiting(device)
        #expect(device.add.projectID != "hobby")

        if let loss = unheard.loss {
            try await device.lose(loss)
            try await names.expectWaiting(device, "This device has heard of it")
            device.type(" 9am")
            try await names.expectWaiting(device, "Typed on")
            try device.retype("#Hobby")
            return try await names.expectSaved(device, in: "hobby", titled: Self.title + " #Plans")
        }
        // It is sent by now, and the server takes the first name once it is asked again.
        device.named["Plans"] = "plans"
        try await names.expectWaiting(device, "The server has said that it has no Plans")
        device.type(" 9am")
        try await device.pause()
        if course.isRelaunched {
            try await names.expectWaiting(device, "The stored line doesn't say that Plans was here")
            try device.retype("#Plans")
        }
        try await names.expectSaved(device, in: "plans", titled: Self.title + " #Hobby")
    }

    @Test(
        "Nor to the shared project that the form was opened in", arguments: Unheard.allCases,
        ["garden", "hobby"] as [ProjectID])
    func firstAnswerElsewhere(_ unheard: Unheard, _ opened: ProjectID) async throws {
        for course in [Course.added, .read, .typedOn] {
            let note: Comment = "\(course.rawValue)"
            let device = try await unheard.device(openedIn: opened)
            defer { device.close() }
            try await course.perform(on: device)
            try await device.expectUnheard()
            try await names.expectWaiting(device, note)
        }
    }

    /// "#Plans" was read alone, by this device: the server said that it has none. Of both names it takes neither.
    @Test(
        "A project that the form shows keeps the text beside the name that the server takes, until it is read",
        arguments: Unheard.allCases, [false, true])
    func firstAnswerBesideShown(_ unheard: Unheard, pauses: Bool) async throws {
        let device = try await unheard.device()
        defer { device.close() }
        device.type(Self.title + " #Plans")
        try await device.pause()
        try #require(device.add.projectName == "Plans")
        device.type(" #Hobby")
        if pauses {
            try await device.pause()
            try await device.expectUnheard()
            return try await names.expectWaiting(device)
        }
        #expect(device.add.projectName == "Plans")
        try await device.expectUnheard()
        #expect(try await device.press())
        // The server refuses it if the access has ended, as it does for "#Plans" alone.
        let places = try await device.places()
        #expect(places.queued == ["plans"])
        #expect(!(places.stored + places.sent).contains { $0 != "plans" })
    }

    /// When the user decides.
    enum Decided: String, CaseIterable, Sendable {
        case first = "before anything was read"
        case read = "after the answer"
        case refused = "after Add was refused"
        case relaunched = "after Add was refused and a relaunch"
    }

    @Test(
        "What the user names or chooses then counts before this device has synced", arguments: Named.allCases,
        Unheard.allCases)
    func namedUnheard(_ named: Named, _ unheard: Unheard) async throws {
        for decided in Decided.allCases where named != .typed || decided != .first {
            for typesOn in [false, true] {
                let note: Comment = "\(decided.rawValue), typed on: \(typesOn)"
                let device = try await unheard.device()
                defer { device.close() }
                device.type(Self.title + " #Plans #Hobby")
                if decided == .read { try await device.pause() }
                if decided == .refused || decided == .relaunched {
                    #expect(try await device.press() == false, note)
                    #expect(device.add.failure == .projectUnavailable, note)
                }
                if decided == .relaunched { try await device.relaunch() }
                try named.perform(on: device)
                if typesOn {
                    try await device.pause()
                    device.type(" today")
                    try await device.pause()
                    #expect(device.add.projectID == named.project, note)
                }
                try await device.expectUnheard()
                try await names.expectSaved(device, in: named.project, titled: named.title, note)
            }
        }
    }

    /// A line of a device whose server has everything but what was just made here.
    struct Ordinary: Sendable, CustomTestStringConvertible {
        var words: String
        var project: ProjectID
        var title: String
        var testDescription: String { words }

        static let all = [
            // Made here and not sent yet: alone, beside a word that nobody has, and behind the one that counts.
            Ordinary(words: "#Plans", project: "plans", title: ""),
            Ordinary(words: "#Plans #Nowhere", project: "plans", title: " #Nowhere"),
            Ordinary(words: "#Nowhere #Plans", project: "plans", title: " #Nowhere"),
            Ordinary(words: "#Hobby #Plans", project: "hobby", title: " #Plans"),
            // A word that no project has, and one in quotes.
            Ordinary(words: "#Nowhere #Hobby", project: "hobby", title: " #Nowhere"),
            Ordinary(words: "#4711 #Hobby", project: "hobby", title: " #4711"),
            Ordinary(words: "\"#Plans\" #Hobby", project: "hobby", title: " \"#Plans\""),
            // This device finds "Budget 2027" and "Old Garage" by these words, and the server only by "#Budget" and
            // "#Old" (docs/server-contract.md, "Quick-add parse"). That it passes over them says nothing.
            Ordinary(words: "#2027 #Hobby", project: "hobby", title: " #2027"),
            Ordinary(words: "#garage #Hobby", project: "hobby", title: " #garage"),
        ]
    }

    @Test("Other lines go where they went before", arguments: Ordinary.all, [false, true])
    func ordinary(_ line: Ordinary, pauses: Bool) async throws {
        let device = try await Device(
            ["Hobby": "hobby", "Budget 2027": "budget", "Old Garage": "garage"], shared: ["hobby"])
        defer { device.close() }
        try await device.make("plans", named: "Plans")
        device.type(Self.title + " " + line.words)
        if pauses {
            try await device.pause()
            #expect(device.add.projectID == line.project)
        }
        try await names.expectSaved(device, in: line.project, titled: Self.title + line.title)
    }

    @Test("The server is asked once about a line whose first name it passes over")
    func questionsUnheard() async throws {
        let device = try await Unheard.revoked.device()
        defer { device.close() }
        device.type(Self.title + " #Plans #Hobby")
        for _ in 1...3 { #expect(try await device.press() == false) }
        #expect(device.questions == 1)
        device.type(" today")
        for _ in 1...2 { #expect(try await device.press() == false) }
        #expect(device.questions == 1, "It has said what it takes there")
        LiveRestoreTypedProjectTests.delete(" today".count + 1, in: device.add)
        device.type("y")
        for _ in 1...2 { #expect(try await device.press() == false) }
        #expect(device.questions == 2, "A corrected name can be another one")
    }

    // MARK: - What it costs

    /// The same as without the rule: a line that names one project, or none that is gone, asks nobody more often.
    @Test("The rule asks the server nothing more, and nobody at all by the default setting")
    func questions() async throws {
        for (reader, expected) in [(Reader.device, 0), (.server, 1)] {
            let device = try await Self.device(readBy: reader)
            defer { device.close() }
            try await Shown.plans.type(on: device, readBy: reader)
            #expect(device.questions == expected)
            try await device.lose(.revoked)
            #expect(device.questions == expected, "The loss asks nobody")
            device.type(" today")
            #expect(try await device.press() == false)
            #expect(try await device.press() == false)
            #expect(device.questions == expected, "It has said what it takes there")
            try await device.pause()
            #expect(device.questions == expected * 2, "As after every pause")
            #expect(try await device.press() == false)
            #expect(device.questions == expected * 2)
        }
    }
}

extension LiveTwoNamesTests.Device {
    /// How often the server was asked about a line.
    fileprivate var questions: Int { h.server.state.withLock { $0.quickAddParses.count } }

    /// Alex takes the account out of `project`. This device hears of it with the next sync.
    fileprivate func endAccess(to project: ProjectID, named name: String) {
        named[name] = nil
        h.server.update {
            $0.memberships?.removeAll { $0 == Self.membership(project) }
            $0.refuse = { $0.value == .string(project.rawValue) ? "forbidden" : nil }
        }
    }

    /// The same for another way to lose "Plans". Only the server knows.
    fileprivate func loseUnheard(_ loss: LiveTwoNamesTests.Loss) {
        guard loss == .deleted else {
            endAccess(to: "plans", named: "Plans")
            if loss == .purged { h.server.purge("project", "plans") }
            return
        }
        named["Plans"] = nil
        h.server.write("project", "plans", "deleted_at", .number(1_773_223_100_000), ts: 3)
    }

    /// The user makes `project` on this device. It waits to be sent.
    fileprivate func make(_ project: ProjectID, named name: String) async throws {
        _ = try await h.repository.perform(
            StructureCommand(.createProject(project, name: name, color: "#22c55e", parentID: nil, workspaceID: nil)))
        try await hears()
        try #require(lists.projects.project(project) != nil && named[name] == nil)
        try #require(try await h.outbox().contains { $0.entity.id == project.rawValue })
    }

    /// This device still has "Plans", and nothing of the task is anywhere.
    fileprivate func expectUnheard(sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try #require(
            try await h.repository.currentProjects().contains { $0.id == "plans" }, sourceLocation: sourceLocation)
        try #require(lists.projects.project("plans") != nil, sourceLocation: sourceLocation)
        #expect(try await !h.outbox().contains { $0.entity.kind == .task }, sourceLocation: sourceLocation)
    }

    /// The same, and the window hears of it.
    fileprivate func revoke(_ project: ProjectID, named name: String) async throws {
        endAccess(to: project, named: name)
        try await LiveRestoreOpenDetailTests.settle(h)
        try #require(try await !h.repository.currentProjects().map(\.id).contains(project))
        try await hears()
    }

    /// Alex shares `project`, and the window hears of it.
    fileprivate func share(_ project: ProjectID, named name: String) async throws {
        named[name] = project
        h.server.update { $0.memberships?.append(Self.membership(project)) }
        h.server.write("project", project.rawValue, "name", .string(name), ts: 3)
        h.server.write("project", project.rawValue, "position", .number(9), ts: 3)
        try await LiveRestoreOpenDetailTests.settle(h)
        try #require(try await h.repository.currentProjects().map(\.id).contains(project))
        try await hears()
    }

    fileprivate func change(_ change: LiveLostNameTests.Change) async throws {
        switch change {
        case .archived:
            named["Plans"] = nil
            h.server.write("project", "plans", "archived", .bool(true), ts: 3)
        case .renamed:
            (named["Plans"], named["Trips"]) = (nil, "plans")
            h.server.write("project", "plans", "name", .string("Trips"), ts: 3)
        case .readOnly:
            h.server.update {
                $0.memberships?.removeAll { $0 == Self.membership("plans") }
                $0.memberships?.append(Self.membership("plans", owner: "u-other", role: "viewer"))
            }
        }
        // A role is heard of by the repository that syncs.
        try await LiveRestoreOpenDetailTests.settle(h, session)
        let isHeard = await LiveRestoreOpenDetailTests.eventually {
            let plans = self.lists.projects.project("plans")
            return switch change {
            case .archived: plans?.isArchived == true
            case .renamed: plans?.name == "Trips"
            case .readOnly: !self.lists.team.canWriteTasks(in: "plans")
            }
        }
        try #require(isHeard)
    }

    /// The server comes back from a backup.
    fileprivate func restore(_ restored: LiveLostNameTests.Restored) async throws {
        h.server.restoreEmptyBackup(generation: "generation-2")
        named = ["Hobby": "hobby", "Garden": "garden"]
        var shared = ["hobby", "garden"].map { Self.membership(ProjectID($0)) }
        switch restored {
        case .nothing: break
        case .same: (named["Plans"], shared) = ("plans", shared + [Self.membership("plans")])
        case .otherOwner: (named["Plans"], shared) = ("plans", shared + [Self.membership("plans", owner: "u-third")])
        case .namesake: (named["Plans"], shared) = ("new", shared + [Self.membership("new")])
        }
        h.server.update { [shared] in $0.memberships = shared }
        for (index, project) in named.sorted(by: { $0.key < $1.key }).enumerated() {
            h.server.write("project", project.value.rawValue, "name", .string(project.key), ts: 2)
            h.server.write("project", project.value.rawValue, "position", .number(Double(index + 1)), ts: 2)
        }
        try await LiveRestoreOpenDetailTests.settle(h)
        try #require(Set(try await h.repository.currentProjects().map(\.id)) == Set(named.values))
        try await hears()
    }
}
