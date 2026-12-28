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

    // MARK: - The app ends before "#Plans #Hobby" is read

    /// What the stored draft says of the names in its line.
    enum Format: String, CaseIterable, Sendable {
        case current = "of this version"
        /// It doesn't say which names were read together, or that one was picked.
        case earlier = "of an earlier version"
    }

    /// The form shows Hobby because of its "#Hobby". `word` is typed in front of it, and the app ends at once.
    private func openAgain(
        _ device: Device, _ format: Format = .current, typing word: String = "#Plans",
        meanwhile: (Device) async throws -> Void = { _ in }
    ) async throws {
        device.type(Self.title + " #Hobby")
        try await device.pause()
        LiveRestoreTypedProjectTests.type(word + " ", in: device.add, at: Self.title.count + 1)
        try #require(device.add.projectID == "hobby" && device.add.title == Self.title + " \(word) #Hobby")
        device.quit()
        if format == .earlier { try device.store(nil, in: "typedNames") }
        try await meanwhile(device)
        try await device.relaunch()
    }

    /// What the user does then. Nothing of it names Hobby again.
    enum Later: String, CaseIterable, Sendable {
        case added = "Add at once"
        case read = "read"
        case typedOn = "typed on, Add at once"
        case typedOnAndRead = "typed on, read"
        case offline = "Add offline, then online"
        case readOffline = "read offline, then online"
        case letter = "the last letter typed again"
        case plansTyped = "#Plans typed again"
        case again = "opened a third time"
        case unlistedAgain = "opened a third time, before the window lists the projects"
        case refusedAndAgain = "Add, opened a third time, typed on"
        case readAndAgain = "typed on, read, opened a third time"
        case plansTypedAndAgain = "#Plans typed again, opened a third time"
        case refusedPlansTypedAndAgain = "Add, #Plans typed again, opened a third time"

        /// One of each kind, for what the others don't depend on.
        static let few = [Later.added, .typedOnAndRead, .again, .refusedPlansTypedAndAgain]

        var isOpenedAgain: Bool {
            isRefused || [.again, .unlistedAgain, .readAndAgain, .plansTypedAndAgain].contains(self)
        }
        /// This device alone has read both names then, or the one that the form showed was changed.
        var showsInbox: Bool {
            [.read, .typedOnAndRead, .readOffline, .readAndAgain, .letter, .refusedPlansTypedAndAgain].contains(self)
        }
        /// Add was refused before the project was there, as far as the server said.
        var isRefused: Bool { [.refusedAndAgain, .refusedPlansTypedAndAgain].contains(self) }

        @MainActor
        func perform(on device: Device) async throws {
            switch self {
            case .added: break
            case .read: try await device.pause()
            case .typedOn: device.type(" today")
            case .typedOnAndRead, .readAndAgain:
                device.type(" today")
                try await device.pause()
            case .offline, .readOffline:
                device.set(offline: true)
                if self == .offline { #expect(try await device.press() == false) } else { try await device.pause() }
                #expect(try await device.places() == .nowhere)
                device.set(offline: false)
            case .letter:
                LiveRestoreTypedProjectTests.delete(1, in: device.add)
                device.type("y")
            case .plansTyped, .plansTypedAndAgain: try device.retype("#Plans")
            case .refusedPlansTypedAndAgain:
                #expect(try await device.press() == false)
                try device.retype("#Plans")
            case .refusedAndAgain: #expect(try await device.press() == false)
            case .again, .unlistedAgain: break
            }
            guard isOpenedAgain else { return }
            try await device.relaunch(isListed: self != .unlistedAgain)
            if self == .refusedAndAgain { device.type(" today") }
        }
    }

    /// This device still has Plans, and the server doesn't. The form shows Hobby as before the app ended.
    @Test(
        "Typed in front of the project that the form shows, a name holds the text back after a relaunch as well",
        arguments: Unheard.allCases, Later.allCases)
    func inFrontRelaunched(_ unheard: Unheard, _ later: Later) async throws {
        for format in Format.allCases {
            let note: Comment = "A draft \(format.rawValue)"
            let device = try await unheard.device()
            defer { device.close() }
            try await openAgain(device, format)
            try await later.perform(on: device)
            try await device.expectUnheard()
            try await names.expectWaiting(device, note)
            #expect(device.add.projectID != "hobby", note)
            if let loss = unheard.loss {
                try await device.lose(loss)
                try await names.expectWaiting(device, "This device has heard of it. \(note)")
                device.type(" 9am")
                try await names.expectWaiting(device, "Typed on. \(note)")
            }
            try device.retype("#Hobby")
            try await names.expectSaved(device, in: "hobby", titled: Self.title + " #Plans", note)
        }
    }

    /// What this device hears of Plans while the app is closed.
    enum Meanwhile: String, CaseIterable, Sendable {
        case revoked, purged, deleted, archived, renamed
        case readOnly = "the user may only read it"

        var loss: Loss? {
            switch self {
            case .revoked: .revoked
            case .purged: .purged
            case .deleted: .deleted
            case .archived, .renamed, .readOnly: nil
            }
        }
        /// This device can't tell the first three apart.
        var laters: [Later] { self == .purged || self == .deleted ? Later.few : Later.allCases }

        @MainActor
        func happen(on device: Device) async throws {
            if let loss { return try await device.lose(loss) }
            try await device.change(self == .archived ? .archived : self == .renamed ? .renamed : .readOnly)
        }
    }

    /// The new window doesn't list a project of that name any more. So this device alone reads "#Hobby", too.
    @Test(
        "Nor does it matter what the project of that name is by then", arguments: Meanwhile.allCases,
        [Reader.device, .server])
    func inFrontGoneMeanwhile(_ meanwhile: Meanwhile, readBy reader: Reader) async throws {
        for format in Format.allCases {
            for later in format == .current ? meanwhile.laters : Later.few {
                // It still reads both names then, and takes neither: the form shows the Inbox.
                let isBoth = meanwhile == .readOnly && reader == .device
                if isBoth, later.showsInbox { continue }
                let note: Comment = "\(later.rawValue), a draft \(format.rawValue)"
                let device = try await Self.device(meanwhile.loss ?? .revoked, readBy: reader)
                defer { device.close() }
                try await openAgain(device, format) { try await meanwhile.happen(on: $0) }
                // The server still finds a project that the user may only read, and the device doesn't take it.
                if meanwhile == .readOnly { device.named["Plans"] = nil }
                try await later.perform(on: device)
                try await names.expectWaiting(device, note)
                #expect(device.add.projectID != "hobby", note)
                if isBoth { try device.choose("hobby") } else { try device.retype("#Hobby") }
                try await names.expectSaved(
                    device, in: "hobby", titled: Self.title + (isBoth ? " #Plans #Hobby" : " #Plans"), note)
            }
        }
    }

    /// Added at once, a form that was not opened again sends the task to the project it shows. This one was, and the
    /// user hasn't seen the two names together since.
    @Test("This device alone takes neither name, so the text waits for the user", arguments: Format.allCases)
    func inFrontOnDevice(_ format: Format) async throws {
        for later in Later.allCases where !later.showsInbox {
            for named in [Named.chosen, .inbox, .plansDeleted, .plansQuoted] {
                let note: Comment = "\(later.rawValue), \(named.rawValue)"
                let device = try await Self.device()
                defer { device.close() }
                try await openAgain(device, format)
                try await later.perform(on: device)
                try await names.expectWaiting(device, note)
                try named.perform(on: device)
                try await names.expectSaved(device, in: named.project, titled: named.title, note)
            }
            // The other name can go as well. An earlier version doesn't say whether "#4711" named a project then.
            for number in format == .current ? ["", " #4711"] : [""] {
                let note: Comment = "\(later.rawValue), \(number)"
                let device = try await Self.device()
                defer { device.close() }
                try await openAgain(device, format, typing: (number + " #Plans").trimmingCharacters(in: .whitespaces))
                try await later.perform(on: device)
                try await names.expectWaiting(device, note)
                device.add.title = Self.title + number + " #Plans"
                try await names.expectSaved(device, in: "plans", titled: Self.title + number, note)
            }
        }
    }

    /// As in a form that stays open.
    @Test("Once it is read, or a name in it is typed again, a line that this device alone reads goes to the Inbox")
    func inFrontOnDeviceRead() async throws {
        for format in Format.allCases {
            for later in Later.allCases where later.showsInbox {
                let note: Comment = "\(later.rawValue), a draft \(format.rawValue)"
                let device = try await Self.device()
                defer { device.close() }
                try await openAgain(device, format)
                try await later.perform(on: device)
                #expect(device.add.projectID == nil || later == .letter || later.isRefused, note)
                try await names.expectSaved(device, in: nil, titled: Self.title + " #Plans #Hobby", note)
            }
        }
    }

    @Test(
        "If the server still has the project of that name, the text goes there without a question",
        arguments: Later.allCases.filter { !$0.isRefused }, Format.allCases)
    func inFrontStillThere(_ later: Later, _ format: Format) async throws {
        let device = try await Self.device(readBy: .server)
        defer { device.close() }
        try await openAgain(device, format)
        try await later.perform(on: device)
        try await names.expectSaved(device, in: "plans", titled: Self.title + " #Hobby")
    }

    @Test(
        "In a form that was opened again, what the user names or chooses counts", arguments: Named.allCases,
        [Unheard.revoked, .unsent])
    func inFrontDecided(_ named: Named, _ unheard: Unheard) async throws {
        for format in Format.allCases {
            for decided in [Decided.first, .refused, .relaunched] {
                for typesOn in [false, true] {
                    let note: Comment = "\(decided.rawValue), typed on: \(typesOn), a draft \(format.rawValue)"
                    let device = try await unheard.device()
                    defer { device.close() }
                    try await openAgain(device, format)
                    if decided != .first { #expect(try await device.press() == false, note) }
                    if decided == .relaunched { try await device.relaunch() }
                    try named.perform(on: device)
                    if typesOn, named != .typed || decided != .first {
                        try await device.pause()
                        device.type(" today")
                        try await device.pause()
                    }
                    try await device.expectUnheard()
                    try await names.expectSaved(device, in: named.project, titled: named.title, note)
                }
            }
        }
    }

    /// How far the user was with a suggestion when the app ended.
    enum PickedThen: String, CaseIterable, Sendable {
        case ended = "picked"
        case read = "picked, read"
        case typedOn = "picked, read, typed on"

        @MainActor
        func perform(on device: Device) async throws {
            device.type(LiveLostNameTests.title + " #Plans #Hobby")
            try Named.picked.perform(on: device)
            if self != .ended { try await device.pause() }
            if self == .typedOn { device.type(" today") }
            try #require(device.add.projectID == "hobby")
        }
    }

    @Test(
        "A suggestion that was picked still counts in a form that is opened again, also once the line is read",
        arguments: Unheard.allCases, PickedThen.allCases)
    func pickedRelaunched(_ unheard: Unheard, _ picked: PickedThen) async throws {
        for times in 1...2 {
            for (typesOn, pauses) in [(false, false), (true, false), (false, true), (true, true)] {
                let note: Comment = "opened again \(times) times, typed on: \(typesOn), read: \(pauses)"
                let device = try await unheard.device()
                defer { device.close() }
                try await picked.perform(on: device)
                for words in [" 9am", " p1"].prefix(times) {
                    try await device.relaunch()
                    if typesOn { device.type(words) }
                    if pauses { try await device.pause() }
                }
                #expect(device.add.projectID == "hobby", note)
                try await device.expectUnheard()
                try await names.expectSaved(device, in: "hobby", titled: Self.title + " #Plans", note)
            }
        }
    }

    /// As in the form that it was picked in: there is no other choice than the letters of the name.
    @Test(
        "A letter of it typed again, it counts only if the form has shown it beside the other name",
        arguments: Unheard.allCases, PickedThen.allCases)
    func pickedAndCorrected(_ unheard: Unheard, _ picked: PickedThen) async throws {
        for times in 0...2 {
            let note: Comment = "opened again \(times) times"
            let device = try await unheard.device()
            defer { device.close() }
            try await picked.perform(on: device)
            for _ in 0..<times { try await device.relaunch() }
            let end = try #require(device.add.title.range(of: "Hobby")).upperBound
            device.add.title.remove(at: device.add.title.index(before: end))
            device.add.title = device.add.title.replacingOccurrences(of: "#Hobb", with: "#Hobby")
            try await device.expectUnheard()
            if picked == .ended {
                try await names.expectWaiting(device, note)
            } else {
                try await names.expectSaved(device, in: "hobby", titled: Self.title + " #Plans", note)
            }
        }
    }

    /// The draft of an earlier version looks the same whether Hobby was picked or "#Plans" typed in front of it.
    @Test("A draft of an earlier version that can be either asks", arguments: PickedThen.allCases)
    func pickedEarlier(_ picked: PickedThen) async throws {
        for named in Named.allCases {
            let note: Comment = "\(named.rawValue)"
            let device = try await Unheard.revoked.device()
            defer { device.close() }
            try await picked.perform(on: device)
            device.quit()
            try device.store(nil, in: "typedNames")
            try await device.relaunch()
            try await names.expectWaiting(device, note)
            try await device.relaunch()
            try await names.expectWaiting(device, "Opened once more, \(note)")
            try named.perform(on: device)
            try await names.expectSaved(device, in: named.project, titled: named.title, note)
        }
    }

    @Test("Other lines go where they went before, also in a form that is opened again", arguments: Ordinary.all)
    func ordinaryRelaunched(_ line: Ordinary) async throws {
        for (isRead, pauses, times) in [(false, false, 1), (true, false, 1), (true, false, 2), (true, true, 1)] {
            let note: Comment = "read: \(isRead), read again: \(pauses), opened again \(times) times"
            let device = try await Self.ordinary()
            defer { device.close() }
            device.type(Self.title + " " + line.words)
            if isRead { try await device.pause() }
            for _ in 1...times { try await device.relaunch() }
            if pauses { try await device.pause() }
            try await names.expectSaved(device, in: line.project, titled: Self.title + line.title, note)
        }
    }

    /// Plans was made here, and Budget 2027 and Old Garage are the account's own. Only Hobby is shared.
    private static func ordinary() async throws -> Device {
        let device = try await Device(
            ["Hobby": "hobby", "Budget 2027": "budget", "Old Garage": "garage"], shared: ["hobby"])
        try await device.make("plans", named: "Plans")
        return device
    }

    /// The server looks only at the start of a name. So its answer says nothing of "Budget 2027" here either, as long
    /// as this device has it (``Ordinary``).
    @Test(
        "A word that names no project, or that the server can't find one by, doesn't hold the text back",
        arguments: ["#Nowhere", "#4711", "\"#Plans\"", "#2027", "#garage"], [false, true])
    func ordinaryInFront(_ word: String, typesOn: Bool) async throws {
        for pauses in [false, true] {
            let device = try await Self.ordinary()
            defer { device.close() }
            try await openAgain(device, typing: word)
            if typesOn { device.type(" today") }
            if pauses { try await device.pause() }
            try await names.expectSaved(device, in: "hobby", titled: Self.title + " " + word, "read: \(pauses)")
        }
    }

    @Test("It does if the project is gone, or if this device alone reads the line", arguments: ["#2027", "#garage"])
    func innerWordInFront(_ word: String) async throws {
        for reader in [Reader.device, .server] {
            for isGone in reader == .device ? [false, true] : [true] {
                let note: Comment = "\(reader), gone: \(isGone)"
                let device = try await Device(
                    ["Hobby": "hobby", "Budget 2027": "budget", "Old Garage": "garage"],
                    shared: ["hobby", "budget", "garage"], readBy: reader)
                defer { device.close() }
                try await openAgain(device, typing: word) { device in
                    guard isGone else { return }
                    try await device.revoke("budget", named: "Budget 2027")
                    try await device.revoke("garage", named: "Old Garage")
                }
                try await names.expectWaiting(device, note)
                try device.choose("hobby")
                try await names.expectSaved(device, in: "hobby", titled: Self.title + " \(word) #Hobby", note)
            }
        }
    }

    @Test("The stored draft says where the names are, and has no second copy of them")
    func storedNames() async throws {
        let device = try await Unheard.revoked.device()
        defer { device.close() }
        func open() throws -> [[Int]]? { (try device.stored("typedNames") as? [String: Any])?["open"] as? [[Int]] }
        func picked() throws -> [[Int]]? {
            (try device.stored("typedNames") as? [String: Any])?["picked"] as? [[Int]]
        }
        device.type(Self.title)
        #expect(try device.stored("typedNames") == nil, "Nothing in it can name a project")
        device.type(" #Hobby")
        #expect(try open() == [] && picked() == [])
        try await device.pause()
        #expect(try open() == [] && picked() == [])
        LiveRestoreTypedProjectTests.type("#Plans ", in: device.add, at: Self.title.count + 1)
        #expect(try open() == [[16, 22], [23, 29]] && picked() == [])
        #expect(Set(try #require(try device.stored("typedNames") as? [String: Any]).keys) == ["open", "picked"])

        // It stays so while nobody does anything, and until somebody says which one counts.
        for _ in 1...2 {
            try await device.relaunch()
            #expect(try open() == [[16, 22], [23, 29]])
        }
        device.type(" today")
        #expect(try open() == [[16, 22], [23, 29]])
        try device.retype("#Plans")
        #expect(try open()?.contains([16, 22]) == true)
        try Named.picked.perform(on: device)
        #expect(try picked() == [[23, 29]])
        try await device.pause()
        #expect(try open() == [] && picked() == [[23, 29]])
        try await device.relaunch()
        #expect(try open() == [] && picked() == [[23, 29]])
    }

    /// Neither name gave the draft a project, as the app ended at once, or this device took neither. Plans has another
    /// name then, or is gone.
    @Test(
        "A line that was never read to one project doesn't go to the name that is left either",
        arguments: Meanwhile.allCases, [Reader.device, .server])
    func neverRead(_ meanwhile: Meanwhile, readBy reader: Reader) async throws {
        // This device still reads both names then: the form shows the Inbox, and means it.
        if meanwhile == .readOnly, reader == .device { return }
        // For the server the first name counts, whatever stands behind it.
        let lines = reader == .device ? ["#Plans #Hobby", "#Hobby #Plans"] : ["#Plans #Hobby"]
        let shown = reader == .device ? [false, true] : [false]
        for (line, isRead) in lines.flatMap({ line in shown.map { (line, $0) } }) {
            for format in Format.allCases {
                let laters = format == .current && !isRead ? meanwhile.laters : Later.few
                for later in laters where later != .letter {
                    let note: Comment = "\(line), read: \(isRead), \(later.rawValue), a draft \(format.rawValue)"
                    let device = try await Self.device(meanwhile.loss ?? .revoked, readBy: reader)
                    defer { device.close() }
                    device.type(Self.title + " " + line)
                    if isRead { try await device.pause() }
                    #expect(device.add.projectID == nil, note)
                    device.quit()
                    if format == .earlier { try device.store(nil, in: "typedNames") }
                    try await meanwhile.happen(on: device)
                    if meanwhile == .readOnly { device.named["Plans"] = nil }
                    try await device.relaunch()
                    try await later.perform(on: device)
                    try await names.expectWaiting(device, note)
                    #expect(device.add.projectID != "hobby", note)
                    try device.retype("#Hobby")
                    try await names.expectSaved(device, in: "hobby", titled: Self.title + " #Plans", note)
                }
            }
        }
    }

    @Test(
        "Nor does it matter when the other project goes: the form was opened again before",
        arguments: Meanwhile.allCases, [false, true])
    func goneLater(_ meanwhile: Meanwhile, isShown: Bool) async throws {
        // This device still reads both names then.
        if meanwhile == .readOnly { return }
        for later in Later.allCases {
            let note: Comment = "\(later.rawValue)"
            let device = try await Self.device(meanwhile.loss ?? .revoked)
            defer { device.close() }
            if isShown {
                try await openAgain(device)
            } else {
                device.type(Self.title + " #Plans #Hobby")
                try await device.relaunch()
            }
            // Of a line that gave the form no project, this device takes neither name, so Add would save it.
            let isSaved = !isShown && (later == .offline || later.isRefused)
            if !isSaved { try await later.perform(on: device) }
            device.quit()
            try await meanwhile.happen(on: device)
            try await device.relaunch()
            try await names.expectWaiting(device, note)
            #expect(device.add.projectID != "hobby", note)
            try device.retype("#Hobby")
            try await names.expectSaved(device, in: "hobby", titled: Self.title + " #Plans", note)
        }
    }

    @Test("Once the other name is gone from the line, a word that names nothing doesn't take its place")
    func replaced() async throws {
        let ways = [Reader.device, .server].flatMap { reader in ["#4711", "#Nowhere"].map { (reader, $0) } }
        for (reader, word) in ways {
            for format in Format.allCases {
                for (times, isShown) in [(1, true), (2, true), (1, false), (2, false)] {
                    let note: Comment = "\(reader), \(word), \(format.rawValue), \(times) times, shown: \(isShown)"
                    let device = try await Self.device(readBy: reader)
                    defer { device.close() }
                    if isShown {
                        try await openAgain(device, format) { try await $0.lose(.revoked) }
                    } else {
                        device.type(Self.title + " #Plans #Hobby")
                        device.quit()
                        if format == .earlier { try device.store(nil, in: "typedNames") }
                        // The hash of the projects stays the same.
                        try await device.change(.renamed)
                        try await device.relaunch()
                    }
                    device.add.title = device.add.title.replacingOccurrences(of: "#Plans ", with: "")
                    LiveRestoreTypedProjectTests.type(word + " ", in: device.add, at: Self.title.count + 1)
                    if times == 2 { try await device.relaunch() }
                    try await names.expectSaved(device, in: "hobby", titled: Self.title + " " + word, note)
                }
            }
        }
    }

    @Test("Another project typed in its place does, until the user says which one counts")
    func replacedByProject() async throws {
        for times in 1...2 {
            let device = try await Self.device()
            defer { device.close() }
            try await openAgain(device) { try await $0.lose(.revoked) }
            device.add.title = device.add.title.replacingOccurrences(of: "#Plans ", with: "")
            LiveRestoreTypedProjectTests.type("#Garden ", in: device.add, at: Self.title.count + 1)
            if times == 2 { try await device.relaunch() }
            try await names.expectWaiting(device, "opened \(times) times")
            try device.choose("garden")
            try await names.expectSaved(device, in: "garden", titled: Self.title + " #Garden #Hobby")
        }
    }

    @Test("Places that the line doesn't have say nothing, and the rest still counts")
    func strangePlaces() async throws {
        for (open, isWaiting) in [([[16, 22], [23, 400]], true), ([[300, 400]], false), ([], false)] {
            let device = try await Unheard.revoked.device()
            defer { device.close() }
            try await openAgain(device) {
                try $0.store(["open": open, "picked": [[90, 95]]] as [String: Any], in: "typedNames")
            }
            if isWaiting {
                try await names.expectWaiting(device, "\(open)")
            } else {
                try await names.expectSaved(device, in: "hobby", titled: Self.title + " #Plans", "\(open)")
            }
        }
    }

    @Test("A form that is opened again asks the server once about such a line")
    func questionsRelaunched() async throws {
        for format in Format.allCases {
            let device = try await Unheard.revoked.device()
            defer { device.close() }
            try await openAgain(device, format)
            #expect(device.questions == 1, "The form that showed Hobby")
            for _ in 1...3 { #expect(try await device.press() == false) }
            #expect(device.questions == 2)
            device.type(" today")
            for _ in 1...2 { #expect(try await device.press() == false) }
            #expect(device.questions == 2, "It has said what it takes there")
        }
        let device = try await Self.device()
        defer { device.close() }
        try await openAgain(device)
        #expect(try await device.press() == false)
        #expect(device.questions == 0, "Nobody by the default setting")
    }

    // MARK: - The form stays open, and this device alone reads the line

    /// Plans goes, so the second name of the line or the first one. This device takes neither of two names, so it
    /// doesn't matter which. The server takes the first.
    nonisolated static let orders = ["#Hobby #Plans", "#Plans #Hobby"]

    /// How the form got both names. It shows the Inbox or Plans then, never Hobby.
    enum Beside: String, CaseIterable, Sendable {
        case read = "both read, as neither"
        case unread = "nothing read"
        case plansShown = "#Plans read, #Hobby typed beside it"

        @MainActor
        func type(_ line: String, on device: Device) async throws {
            switch self {
            case .read, .unread:
                device.type(LiveLostNameTests.title + " " + line)
                if self == .read { try await device.pause() }
            case .plansShown:
                device.type(LiveLostNameTests.title + " #Plans")
                try await device.pause()
                if line.hasPrefix("#Plans") {
                    device.type(" #Hobby")
                } else {
                    LiveRestoreTypedProjectTests.type("#Hobby ", in: device.add, at: LiveLostNameTests.title.count + 1)
                }
            }
            try #require(device.add.projectID == (self == .plansShown ? "plans" : nil))
            try #require(device.add.title == LiveLostNameTests.title + " " + line)
        }
    }

    /// What the user does after Plans went. An ordinary word says nothing of where the text belongs.
    enum TypedOn: String, CaseIterable, Sendable {
        case atOnce = "typed on, Add at once"
        case read = "typed on, read"
        case readTwice = "typed on, read, typed on, read"
        case refusedAndRead = "typed on, Add, read"
        case refusedAndTypedOn = "typed on, Add, typed on, read"
        case readAgain = "read without another word"
        case offline = "typed on, read offline"
        case relaunched = "typed on, read, relaunched"
        case relaunchedAndRead = "typed on, read, relaunched, typed on, read"
        case refusedAndRelaunched = "typed on, Add, relaunched, read"

        @MainActor
        func perform(on device: Device) async throws {
            if self == .offline { device.set(offline: true) }
            if self != .readAgain { device.type(" please") }
            if [.refusedAndRead, .refusedAndTypedOn, .refusedAndRelaunched].contains(self) {
                #expect(try await device.press() == false)
                #expect(try await device.places() == .nowhere)
            } else if self != .atOnce {
                try await device.pause()
            }
            switch self {
            case .atOnce, .read, .readAgain, .offline: break
            case .refusedAndRead: try await device.pause()
            case .readTwice, .refusedAndTypedOn:
                device.type(" soon")
                try await device.pause()
            case .relaunched: try await device.relaunch()
            case .relaunchedAndRead:
                try await device.relaunch()
                device.type(" soon")
                try await device.pause()
            case .refusedAndRelaunched:
                try await device.relaunch()
                try await device.pause()
            }
        }
    }

    /// The gap of 28 December 2026: "#Hobby #Plans" waited with Add at once, and went to Hobby after a pause.
    @Test(
        "In a form that stays open, neither order leaves the text to the shared project, at once or after a pause",
        arguments: orders, TypedOn.allCases)
    func openForm(_ line: String, _ typedOn: TypedOn) async throws {
        // This device can't tell the three losses apart.
        let losses = typedOn == .atOnce || typedOn == .read ? Loss.allCases : [.revoked]
        for beside in Beside.allCases {
            for loss in losses {
                let note: Comment = "\(beside.rawValue), \(loss.rawValue)"
                let device = try await Self.device(loss)
                defer { device.close() }
                try await beside.type(line, on: device)
                try await device.lose(loss)
                try await typedOn.perform(on: device)
                #expect(device.add.projectID != "hobby", note)
                try await names.expectWaiting(device, note)
                device.set(offline: false)
                #expect(try await device.places() == .nowhere, "Nor later. \(note)")
                #expect(device.questions == 0, "The device alone reads the line. \(note)")
                try device.choose("hobby")
                try await names.expectSaved(device, in: "hobby", titled: device.add.title, note)
            }
        }
    }

    @Test(
        "Nor does it once Plans is archived or has another name", arguments: orders, [Change.archived, .renamed])
    func openFormChanged(_ line: String, _ change: Change) async throws {
        for beside in Beside.allCases {
            for typedOn in [TypedOn.atOnce, .read, .relaunched, .refusedAndRelaunched] {
                let note: Comment = "\(beside.rawValue), \(typedOn.rawValue)"
                let device = try await Self.device()
                defer { device.close() }
                try await beside.type(line, on: device)
                try await device.change(change)
                // The words gave the form this very project, whatever it is called by now.
                let isKept = change == .renamed && beside == .plansShown
                if isKept, typedOn == .refusedAndRelaunched { continue }
                try await typedOn.perform(on: device)
                #expect(device.add.projectID != "hobby", note)
                if isKept {
                    try await names.expectSaved(device, in: "plans", titled: Self.title + " #Hobby please", note)
                } else {
                    try await names.expectWaiting(device, note)
                }
            }
        }
    }

    /// The title of the task once the user has decided, with the ordinary word that was typed on.
    private static func title(_ named: Named, of line: String) -> String {
        switch named {
        case .typed, .picked: title + " #Plans please"
        case .chosen, .inbox: title + " \(line) please"
        case .plansDeleted: title + " please"
        case .plansQuoted: title + " \"#Plans\" please"
        }
    }

    @Test(
        "What the user names or chooses in it counts, whenever it is read", arguments: Named.allCases, orders)
    func openFormDecided(_ named: Named, _ line: String) async throws {
        for beside in Beside.allCases {
            for waits in [false, true] {
                for reads in [false, true] {
                    let note: Comment = "\(beside.rawValue), read before: \(waits), after: \(reads)"
                    let device = try await Self.device()
                    defer { device.close() }
                    try await beside.type(line, on: device)
                    try await device.lose(.revoked)
                    device.type(" please")
                    if waits {
                        try await device.pause()
                        try await names.expectWaiting(device, note)
                    }
                    try named.perform(on: device)
                    if reads {
                        try await device.pause()
                        #expect(device.add.projectID == named.project, note)
                    }
                    #expect(try await device.places() == .nowhere, "The choice alone saves nothing")
                    try await names.expectSaved(device, in: named.project, titled: Self.title(named, of: line), note)
                }
            }
        }
    }

    @Test("Once an ordinary word takes the place of #Plans, Hobby is the one name of the line", arguments: orders)
    func openFormReplaced(_ line: String) async throws {
        for reads in [false, true] {
            for word in ["#4711", "#Nowhere", "please"] {
                let device = try await Self.device()
                defer { device.close() }
                try await Beside.read.type(line, on: device)
                try await device.lose(.revoked)
                device.type(" soon")
                try await device.pause()
                try await names.expectWaiting(device, "\(word)")
                device.add.title = device.add.title.replacingOccurrences(of: "#Plans", with: word)
                if reads { try await device.pause() }
                try await names.expectSaved(
                    device, in: "hobby", titled: Self.title + " \(word) soon", "\(word), read: \(reads)")
            }
        }
    }

    /// A line in which nothing went that could have had the text. It went to Hobby before, and does now.
    enum Clear: String, CaseIterable, Sendable {
        case shown = "the form shows Hobby, and #Plans is typed behind it"
        case picked = "Hobby is picked, #Plans is typed behind it, and nothing is read"
        case chosen = "Hobby is chosen in the menu"
        case number = "#Hobby #4711"
        case unknown = "#Hobby #Nowhere"
        case quoted = "#Hobby \"#Plans\""
        case unknownInFront = "#Nowhere #Hobby"
        case typedLater = "#Hobby is typed once Plans is gone"

        /// - Returns: What is left in the title.
        @MainActor
        func type(on device: Device) async throws -> String {
            switch self {
            case .shown:
                device.type(LiveLostNameTests.title + " #Hobby")
                try await device.pause()
                device.type(" #Plans")
                try await device.lose(.revoked)
                return " #Plans"
            case .picked:
                device.type(LiveLostNameTests.title + " #Hobby")
                try Named.picked.perform(on: device)
                device.type("#Plans")
                try await device.lose(.revoked)
                return " #Plans"
            case .chosen:
                device.type(LiveLostNameTests.title + " #Hobby #Plans")
                try device.choose("hobby")
                try await device.lose(.revoked)
                return " #Hobby #Plans"
            case .number, .unknown, .quoted, .unknownInFront:
                device.type(LiveLostNameTests.title + " " + rawValue)
                try await device.pause()
                try await device.lose(.revoked)
                return rawValue.replacingOccurrences(of: "#Hobby", with: " ").split(separator: " ").map { " " + $0 }
                    .joined()
            case .typedLater:
                device.type(LiveLostNameTests.title + " #Plans")
                try await device.pause()
                try await device.lose(.revoked)
                LiveRestoreTypedProjectTests.type("#Hobby ", in: device.add, at: LiveLostNameTests.title.count + 1)
                return " #Plans"
            }
        }
    }

    @Test("Lines that mean Hobby still go there without a question", arguments: Clear.allCases, [false, true])
    func openFormClear(_ clear: Clear, reads: Bool) async throws {
        let device = try await Self.device()
        defer { device.close() }
        let rest = try await clear.type(on: device)
        device.type(" please")
        if reads {
            try await device.pause()
            #expect(device.add.projectID == "hobby")
            device.type(" soon")
            try await device.pause()
        }
        try await names.expectSaved(
            device, in: "hobby", titled: Self.title + rest + " please" + (reads ? " soon" : ""))
        #expect(device.questions == 0)
    }

    /// Until typing pauses, the form shows Hobby, and Add means what it shows.
    @Test("#Plans typed in front of the Hobby that the form shows holds the text back once the line is read")
    func openFormInFront() async throws {
        for reads in [false, true] {
            let device = try await Self.device()
            defer { device.close() }
            device.type(Self.title + " #Hobby")
            try await device.pause()
            LiveRestoreTypedProjectTests.type("#Plans ", in: device.add, at: Self.title.count + 1)
            try #require(device.add.projectID == "hobby")
            try await device.lose(.revoked)
            device.type(" please")
            if reads {
                try await device.pause()
                try await names.expectWaiting(device)
            } else {
                try await names.expectSaved(device, in: "hobby", titled: Self.title + " #Plans please")
            }
        }
    }

    /// As with Add at once (``pickedBefore(isRead:)``).
    @Test("A suggestion picked before the loss counts, unless the form took neither name since", arguments: orders)
    func openFormPicked(_ line: String) async throws {
        for isRead in [false, true] {
            for reads in [false, true] {
                let note: Comment = "read before: \(isRead), after: \(reads)"
                let device = try await Self.device()
                defer { device.close() }
                device.type(Self.title + " " + line)
                try Named.picked.perform(on: device)
                if isRead { try await device.pause() }
                try #require(device.add.projectID == (isRead ? nil : "hobby"))
                try await device.lose(.revoked)
                device.type(" please")
                if reads { try await device.pause() }
                if isRead {
                    try await names.expectWaiting(device, note)
                    try Named.picked.perform(on: device)
                }
                try await names.expectSaved(device, in: "hobby", titled: Self.title + " #Plans please", note)
            }
        }
    }

    @Test(
        "Of three names, the last one that is left doesn't get the text either",
        arguments: ["#Hobby #Plans #Garden", "#Plans #Hobby #Garden", "#Plans #Garden #Hobby"])
    func openFormThree(_ line: String) async throws {
        for reads in [false, true] {
            let device = try await Self.device()
            defer { device.close() }
            device.type(Self.title + " " + line)
            try await device.pause()
            try await device.lose(.revoked)
            device.type(" please")
            try await device.pause()
            #expect(device.add.projectID == nil, "This device goes on to read two names, and takes neither")
            try await device.revoke("garden", named: "Garden")
            device.type(" soon")
            if reads { try await device.pause() }
            try await names.expectWaiting(device, "read: \(reads)")
        }
    }

    /// The server takes the first name, whatever stands behind it.
    @Test("With server recognition the first name still counts when the one behind it goes", arguments: [false, true])
    func openFormByServer(isRead: Bool) async throws {
        for (reads, isOffline) in [(false, false), (true, false), (false, true), (true, true)] {
            let note: Comment = "read: \(reads), first offline: \(isOffline)"
            let device = try await Self.device(readBy: .server)
            defer { device.close() }
            device.type(Self.title + " #Hobby #Plans")
            if isRead {
                try await device.pause()
                #expect(device.add.projectID == "hobby", note)
            }
            try await device.lose(.revoked)
            device.type(" please")
            if isOffline {
                device.set(offline: true)
                try await device.pause()
                device.set(offline: false)
            }
            if reads { try await device.pause() }
            try await names.expectSaved(device, in: "hobby", titled: Self.title + " #Plans please", note)
        }
    }

    /// This device finds "Budget 2027" by "#2027", and so takes neither name, like for "#Plans". The server doesn't.
    @Test("A project found by a word inside its name holds the text back only for this device alone, once it is gone")
    func openFormInnerWord() async throws {
        for line in ["#Hobby #2027", "#2027 #Hobby"] {
            for (reader, isGone) in [(Reader.device, false), (.device, true), (.server, false)] {
                for reads in [false, true] {
                    let note: Comment = "\(line), \(reader), gone: \(isGone), read: \(reads)"
                    let device = try await Device(
                        ["Hobby": "hobby", "Budget 2027": "budget"], shared: ["hobby", "budget"], readBy: reader)
                    defer { device.close() }
                    device.type(Self.title + " " + line)
                    try await device.pause()
                    #expect(device.add.projectID == (reader == .device ? nil : "hobby"), note)
                    if isGone { try await device.revoke("budget", named: "Budget 2027") }
                    device.type(" please")
                    if reads { try await device.pause() }
                    if isGone {
                        try await names.expectWaiting(device, note)
                        try device.retype("#Hobby")
                    }
                    let isInbox = reader == .device && !isGone
                    try await names.expectSaved(
                        device, in: isInbox ? nil : "hobby",
                        titled: Self.title + (isInbox ? " \(line) please" : " #2027 please"), note)
                }
            }
        }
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
