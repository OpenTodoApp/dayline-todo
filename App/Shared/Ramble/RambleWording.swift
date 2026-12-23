import Foundation
import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel

/// The sheet's sentences for what ``RambleModel`` reports.
enum RambleWording {
    // Select the catalog with the view's language, including when it differs from the app's.
    // The formatting locale alone only selects how numbers are rendered.
    private static func wording(_ key: String, _ locale: Locale) -> String {
        Bundle.main.localizedString(forKey: key, value: nil, table: "Ramble", localizations: [locale.language])
    }

    static func speechProblem(_ problem: RambleModel.SpeechProblem, locale: Locale) -> String {
        switch problem {
        case .permissionDenied:
            wording("Dayline may not use the microphone. Allow it in Settings, or type instead.", locale)
        case .notPrepared:
            wording("The speech model couldn’t be downloaded. Try again when you’re online, or type instead.", locale)
        case .recordingFailed:
            wording("The recording stopped. What was heard until then is in the note.", locale)
        case .nothingHeard:
            wording("Nothing was heard. Try again, or type instead.", locale)
        }
    }

    static func notice(_ notice: RambleModel.Notice, locale: Locale) -> String {
        switch notice {
        case .unavailable(.notEnabled):
            wording("Apple Intelligence is turned off. The tasks are the lines and sentences of the note.", locale)
        case .unavailable(.notReady):
            wording("Apple Intelligence isn’t ready yet. The tasks are the lines and sentences of the note.", locale)
        case .unavailable(.notSupported):
            wording(
                "Apple Intelligence isn’t available for this device or language. The tasks are the lines and sentences of the note.",
                locale)
        case .tooLong:
            wording(
                "The note is too long for Apple Intelligence. The tasks are its lines and sentences.", locale)
        case .timedOut:
            wording("Apple Intelligence took too long. These are the lines and sentences of the note.", locale)
        case .failed:
            wording("Apple Intelligence couldn’t find tasks. These are the lines and sentences of the note.", locale)
        }
    }

    static func issue(_ issue: RambleProposalIssue, locale: Locale) -> String {
        switch issue {
        case .empty:
            wording("Enter a task or deselect it.", locale)
        case .tooLong:
            String(
                format: wording("Too long. Use up to %lld characters.", locale), locale: locale,
                SubtaskSteps.maximumTitleLength)
        case .notAllowed:
            wording("This text can’t be used as a title.", locale)
        case .duplicate:
            wording("Same as another task.", locale)
        case .projectUnavailable:
            wording("You can’t add tasks to this project. Choose another one.", locale)
        }
    }

    static func problem(_ problem: RambleModel.Problem, locale: Locale) -> String {
        switch problem {
        case .accountChanged:
            wording("Another account is open now. Nothing more was added.", locale)
        case .workspaceChanged:
            wording("Another workspace is open now. Use it for these tasks, or switch back.", locale)
        case .workspaceGone:
            wording("The workspace of these tasks is no longer available.", locale)
        case .targetsChanged:
            wording("The projects have changed. Check the marked tasks. Nothing was added.", locale)
        case .notChecked:
            wording("Your projects couldn’t be checked. Nothing was added. Try again.", locale)
        case let .notStored(saved, failed):
            String(
                format: wording("Added: %lld. Not added: %lld. The tasks that are missing are still here.", locale),
                locale: locale, saved, failed)
        case .unconfirmed:
            wording("It’s not clear whether all tasks were added. Add again to check first.", locale)
        }
    }

    /// A time that counts wherever the user is.
    static func floating(locale: Locale) -> String { wording("Wherever I Am", locale) }

    /// Where a task goes: its project, or the Inbox.
    static func project(_ id: ProjectID?, in targets: [RambleTarget], locale: Locale) -> String {
        guard let id else { return wording("Inbox", locale) }
        guard let target = targets.first(where: { $0.id == id }) else { return wording("Unavailable project", locale) }
        return StructureNamePresentation.text(.project, target.name, locale: locale)
    }
}
