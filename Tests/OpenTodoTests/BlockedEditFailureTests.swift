import Foundation
import Testing
@testable import OpenTodo

@MainActor
@Suite("Unsynced edit recovery")
struct BlockedEditFailureTests {
    @Test("An unreadable change never reports a failed deletion", arguments: ["en", "de"])
    func failureStage(language: String) {
        let locale = Locale(identifier: language)
        let load = BlockedEditFailure.load.message(locale: locale)
        let discard = BlockedEditFailure.discard.message(locale: locale)
        #expect(load != discard)
        if language == "en" {
            #expect(load == "The edit could not be loaded. Try syncing again.")
            #expect(discard == "The edit could not be discarded. Try syncing again.")
        } else {
            #expect(load == "Die Änderung konnte nicht geladen werden. Versuche, erneut zu synchronisieren.")
            #expect(discard == "Die Änderung konnte nicht verworfen werden. Versuche, erneut zu synchronisieren.")
        }
    }
}
