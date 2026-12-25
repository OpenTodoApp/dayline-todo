import Foundation
import OpenTodoModel
import Testing
@testable import OpenTodoDesignSystem

@Suite("Keep Server's Version and the purge notice (issue #299)")
struct RefusedChangePresentationTests {
    static let english = Locale(identifier: "en_US")
    static let german = Locale(identifier: "de_DE")
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin")!
        return calendar
    }()
    /// Wednesday 11 March 2026, 09:00 in Berlin.
    static let now = calendar.date(from: DateComponents(year: 2026, month: 3, day: 11, hour: 9))!

    @Test("Only a refused change offers Keep Server's Version")
    func onlyRefused() {
        #expect(SyncStatusPresentation(.rejected(reason: "forbidden"), locale: Self.english).canKeepServerVersion)
        for state: SyncState in [.synced, .notSynced, .savedOnWatch, .sentToPhone, .failed(.offline)] {
            #expect(!SyncStatusPresentation(state, locale: Self.english).canKeepServerVersion)
        }
        #expect(RefusedChangePresentation.actionTitle(locale: Self.english) == "Keep Server's Version…")
        #expect(RefusedChangePresentation.actionTitle(locale: Self.german) == "Version des Servers behalten …")
    }

    @Test("The sheet lists the user's values field by field, in English and German")
    func rows() {
        let items = [
            RefusedChangeItem(field: .title, value: .text("Buy oat milk")),
            RefusedChangeItem(field: .when, value: .someday),
            RefusedChangeItem(field: .priority, value: .priority(TaskItem.defaultPriority)),
            RefusedChangeItem(field: .completion, value: .completed(false)),
            RefusedChangeItem(field: .reminder, value: .locationReminder(arrive: true, radiusMeters: 150)),
        ]
        let english = RefusedChangePresentation(
            items: items, reason: "forbidden", now: Self.now, calendar: Self.calendar, locale: Self.english)
        #expect(english.title == "Refused Change")
        #expect(english.rowsTitle == "Your Change")
        #expect(english.keepTitle == "Keep Server's Version")
        #expect(english.cancelTitle == "Cancel")
        #expect(english.keepFailedText == "Your change couldn't be removed. Try again.")
        #expect(english.noRowsText == nil)
        #expect(!english.reason.isEmpty)
        #expect(!english.explanation.isEmpty)
        #expect(!english.keepFooter.isEmpty)
        #expect(english.rows.map(\.title) == ["Title", "When", "Priority", "Status", "Reminder"])
        #expect(english.rows.map(\.value) == ["Buy oat milk", "Someday", "No priority", "Open", "When I arrive · Within 150 m"])
        #expect(english.rows.map(\.id) == [0, 1, 2, 3, 4])

        let german = RefusedChangePresentation(
            items: items, reason: "forbidden", now: Self.now, calendar: Self.calendar, locale: Self.german)
        #expect(german.title == "Abgelehnte Änderung")
        #expect(german.rowsTitle == "Deine Änderung")
        #expect(german.keepFailedText == "Deine Änderung konnte nicht entfernt werden. Versuch es erneut.")
        #expect(german.rows.map(\.title) == ["Titel", "Wann", "Priorität", "Status", "Erinnerung"])
        #expect(german.rows.map(\.value) == ["Buy oat milk", "Irgendwann", "Keine Priorität", "Offen", "Beim Ankommen · Im Umkreis von 150 m"])
        #expect(german.reason != english.reason)
    }

    @Test("A refused duration is named in hours and minutes (issue #68)")
    func duration() {
        func value(_ minutes: Int, _ locale: Locale) -> String? {
            RefusedChangePresentation(
                items: [RefusedChangeItem(field: .when, value: .minutes(minutes))], reason: "forbidden", now: Self.now,
                calendar: Self.calendar, locale: locale
            ).rows.first?.value
        }
        // The words are the system's, so only the numbers are checked.
        for locale in [Self.english, Self.german] {
            #expect(value(45, locale)?.contains("45") == true)
            let long = value(95, locale)
            #expect(long?.contains("1") == true && long?.contains("35") == true && long?.contains("95") == false)
        }
    }

    @Test("Values say what the user set, removed values included")
    func values() {
        func english(_ value: RefusedChangeItem.Value) -> String {
            RefusedChangePresentation.text(of: value, now: Self.now, calendar: Self.calendar, locale: Self.english)
        }
        func german(_ value: RefusedChangeItem.Value) -> String {
            RefusedChangePresentation.text(of: value, now: Self.now, calendar: Self.calendar, locale: Self.german)
        }
        let cases: [(RefusedChangeItem.Value, String, String)] = [
            (.none, "None", "Keine"),
            (.noDate, "No Date", "Kein Datum"),
            (.thisEvening, "This Evening", "Heute Abend"),
            (.morning, "Morning", "Vormittag"),
            (.afternoon, "Afternoon", "Nachmittag"),
            (.completed(true), "Completed", "Erledigt"),
            (.deleted(true), "Deleted", "Gelöscht"),
            (.deleted(false), "Restored", "Wiederhergestellt"),
            (.changed, "Changed", "Geändert"),
            (.reminderRemoved, "Removed", "Entfernt"),
            (.reminderDismissed(true), "Dismissed", "Ausgeschaltet"),
            (.reminderDismissed(false), "Armed", "Aktiv"),
            (.locationReminder(arrive: false, radiusMeters: nil), "When I leave", "Beim Verlassen"),
            (.priority(3), "Priority 3", "Priorität 3"),
        ]
        for (value, englishText, germanText) in cases {
            #expect(english(value) == englishText, "\(value)")
            #expect(german(value) == germanText, "\(value)")
        }
        // Dates use the date formats of the task detail; a start date says so.
        let day = CalendarDay(year: 2026, month: 3, day: 13)
        #expect(english(.starts(day)).hasPrefix("Starts "))
        #expect(german(.starts(day)).hasPrefix("Beginnt "))
        #expect(english(.starts(day)).hasSuffix(english(.day(day))))
        let at = Self.calendar.date(from: DateComponents(year: 2026, month: 3, day: 13, hour: 18))!
        #expect(english(.reminderTime(at)).contains(english(.day(day))))
        #expect(english(.reminderTime(at)) != english(.day(day)))
        #expect(RefusedChangePresentation.distance(1_500, locale: Self.german) == "1,5 km")
        #expect(RefusedChangePresentation.distance(1_000, locale: Self.english) == "1 km")
    }

    @Test("Without values the sheet says so")
    func noRows() {
        let presentation = RefusedChangePresentation(
            items: [], reason: "forbidden", now: Self.now, calendar: Self.calendar, locale: Self.english)
        #expect(presentation.rows.isEmpty)
        #expect(presentation.noRowsText != nil)
    }

    @Test("The purge notice counts tasks, in English and German")
    func purgeNotice() {
        let one = PurgeNoticePresentation(taskCount: 1, locale: Self.english)
        #expect(one.title == "A task with changes that weren't sent yet was deleted on the server.")
        #expect(one.dismissTitle == "Dismiss")
        #expect(one.accessibilityLabel == one.title + " " + one.detail)
        let germanOne = PurgeNoticePresentation(taskCount: 1, locale: Self.german)
        #expect(germanOne.title == "Eine Aufgabe mit noch nicht gesendeten Änderungen wurde auf dem Server gelöscht.")
        #expect(germanOne.dismissTitle == "Schließen")
        let many = PurgeNoticePresentation(taskCount: 3, locale: Self.english)
        #expect(many.title.hasPrefix("3 tasks "))
        #expect(PurgeNoticePresentation(taskCount: 3, locale: Self.german).title.hasPrefix("3 Aufgaben "))
        #expect(many.detail != one.detail)
    }

    @Test("The warning after a server restore says what happened and whom to ask, in English and German")
    func restoreAccessNotice() {
        let english = RestoreAccessNoticePresentation(locale: Self.english)
        #expect(english.title == "Shared projects were removed from this device.")
        #expect(english.detail.contains("restored from a backup"))
        #expect(english.dismissTitle == "Dismiss")
        #expect(english.accessibilityLabel == english.title + " " + english.detail)
        let german = RestoreAccessNoticePresentation(locale: Self.german)
        #expect(german.title == "Geteilte Projekte wurden von diesem Gerät entfernt.")
        #expect(german.detail != english.detail)
        #expect(german.dismissTitle == "Schließen")
    }

    @Test("The warning about removed projects stays as it was unless ownership is unconfirmed (issue #81)")
    func restoreAccessNoticeByDefault() {
        for locale in [Self.english, Self.german] {
            let notice = RestoreAccessNoticePresentation(locale: locale)
            #expect(
                notice
                    == RestoreAccessNoticePresentation(
                        hasUnconfirmedOwnership: false, hasRemovedProjects: true, locale: locale))
            // One paragraph under the title, so the banner's layout is the same too.
            #expect(notice.details == [notice.detail])
            #expect(notice.symbolName == "person.2.slash")
        }
        #expect(
            RestoreAccessNoticePresentation(locale: Self.english).detail
                == "After the server was restored from a backup, you no longer have access to one or more shared projects. If you still need them, ask the project's owner or your server's owner."
        )
        #expect(
            RestoreAccessNoticePresentation(locale: Self.german).detail
                == "Nachdem der Server aus einem Backup wiederhergestellt wurde, hast du auf ein oder mehrere geteilte Projekte keinen Zugriff mehr. Wenn du sie noch brauchst, wende dich an den Eigentümer des Projekts oder den Betreiber deines Servers."
        )
    }

    @Test("Projects without confirmed ownership stay on the device, and signing out loses them (issue #81)")
    func unconfirmedOwnership() {
        let english = RestoreAccessNoticePresentation(
            hasUnconfirmedOwnership: true, hasRemovedProjects: false, locale: Self.english)
        #expect(english.title == "Shared projects stay protected on this device.")
        #expect(
            english.details == [
                "After the server was restored from a backup, Dayline can't confirm that one or more projects you shared are still yours. Dayline keeps them on this device without sending or deleting anything, even if you dismiss this message. If you sign out, this copy is lost."
            ])
        #expect(english.accessibilityLabel == english.title + " " + english.detail)
        #expect(!english.accessibilityLabel.contains("removed"))
        #expect(english.dismissTitle == "Dismiss")
        #expect(english.symbolName == "exclamationmark.shield")
        let german = RestoreAccessNoticePresentation(
            hasUnconfirmedOwnership: true, hasRemovedProjects: false, locale: Self.german)
        #expect(german.title == "Geteilte Projekte bleiben auf diesem Gerät geschützt.")
        #expect(
            german.details == [
                "Nachdem der Server aus einem Backup wiederhergestellt wurde, kann Dayline nicht bestätigen, dass ein oder mehrere von dir geteilte Projekte noch dir gehören. Dayline behält sie auf diesem Gerät, ohne etwas zu senden oder zu löschen, auch wenn du diese Meldung schließt. Wenn du dich abmeldest, geht diese Kopie verloren."
            ])
        #expect(!german.accessibilityLabel.contains("entfernt"))
        #expect(german.dismissTitle == "Schließen")
    }

    @Test("With both, one paragraph says what stays and the next what was removed (issue #81)")
    func unconfirmedOwnershipAndRemovedProjects() {
        let english = RestoreAccessNoticePresentation(
            hasUnconfirmedOwnership: true, hasRemovedProjects: true, locale: Self.english)
        #expect(english.title == "Some shared projects stay protected on this device, others were removed.")
        #expect(english.details.count == 2)
        #expect(english.details.first?.contains("keeps them on this device") == true)
        #expect(
            english.details.last
                == "You no longer have access to one or more other shared projects, so they were removed from this device. If you still need them, ask the project's owner or your server's owner."
        )
        // VoiceOver reads the title and both paragraphs, in the order they are shown.
        #expect(
            english.accessibilityLabel == ([english.title] + english.details).joined(separator: " "))
        let german = RestoreAccessNoticePresentation(
            hasUnconfirmedOwnership: true, hasRemovedProjects: true, locale: Self.german)
        #expect(
            german.title == "Einige geteilte Projekte bleiben auf diesem Gerät geschützt, andere wurden entfernt.")
        #expect(german.details.last?.contains("von diesem Gerät entfernt") == true)
    }

    /// How each language's text says "sign out".
    static let signOutWords = [
        "ar": "الخروج", "de": "abmeldest", "en": "sign out", "es": "cierras sesión", "fr": "déconnectez",
        "hi": "साइन आउट", "it": "esci dall’account", "ja": "サインアウト", "ko": "로그아웃", "nl": "uitlogt",
        "pl": "wylogujesz", "pt-BR": "sair da conta", "ru": "выйдете", "tr": "Çıkış", "zh-Hans": "退出登录",
        "zh-Hant": "登出",
    ]

    @Test("The three notices after a server restore differ in every language and name no project (issue #81)")
    func restoreNoticesInEveryLanguage() {
        #expect(Set(Self.signOutWords.keys) == LocalizationTests.languages)
        for (language, signOut) in Self.signOutWords {
            let locale = Locale(identifier: language)
            let removed = RestoreAccessNoticePresentation(locale: locale)
            let kept = RestoreAccessNoticePresentation(
                hasUnconfirmedOwnership: true, hasRemovedProjects: false, locale: locale)
            let both = RestoreAccessNoticePresentation(
                hasUnconfirmedOwnership: true, hasRemovedProjects: true, locale: locale)
            #expect(Set([removed.title, kept.title, both.title]).count == 3, "\(language)")
            #expect(both.details.count == 2 && both.details.first == kept.detail, "\(language)")
            #expect(both.details.last != removed.detail, "\(language)")
            // The device's copy goes with a sign-out, so whoever still has one there is told.
            #expect(kept.detail.contains(signOut), "\(language): \(kept.detail)")
            #expect(!removed.detail.contains(signOut), "\(language): \(removed.detail)")
            for notice in [removed, kept, both] {
                #expect(!notice.accessibilityLabel.contains("%"), "\(language): \(notice.accessibilityLabel)")
            }
        }
    }

    @Test("The notice about an incomplete move says where the task may be, in English and German")
    func stoppedMoveNotice() {
        let english = StoppedMoveNoticePresentation(locale: Self.english)
        #expect(english.title == "A move between shared projects may be incomplete.")
        #expect(
            english.detail
                == "The task may be in both projects, or one copy may already be in Trash. Check both projects and Trash before you try the move or undo again."
        )
        #expect(english.dismissTitle == "Dismiss")
        #expect(english.accessibilityLabel == english.title + " " + english.detail)
        let german = StoppedMoveNoticePresentation(locale: Self.german)
        #expect(german.title == "Eine Verschiebung zwischen geteilten Projekten ist möglicherweise unvollständig.")
        #expect(
            german.detail
                == "Die Aufgabe ist möglicherweise in beiden Projekten, oder eine Kopie liegt bereits im Papierkorb. Prüfe beide Projekte und den Papierkorb, bevor du das Verschieben oder Widerrufen erneut versuchst."
        )
        #expect(german.dismissTitle == "Schließen")
    }

    /// The Trash as each language's text names it, in the form every case ending shares.
    static let trashWords = [
        "ar": "سلة المهملات", "de": "Papierkorb", "en": "Trash", "es": "Papelera", "fr": "corbeille",
        "hi": "ट्रैश", "it": "Cestino", "ja": "ゴミ箱", "ko": "휴지통", "nl": "prullenmand", "pl": "Kosz",
        "pt-BR": "Lixeira", "ru": "корзин", "tr": "Çöp Kutusu", "zh-Hans": "废纸篓", "zh-Hant": "垃圾桶",
    ]

    @Test("The notice about an incomplete move covers an unknown outcome in every language (issue #81)")
    func stoppedMoveNoticeInEveryLanguage() {
        #expect(Set(Self.trashWords.keys) == LocalizationTests.languages)
        for (language, trash) in Self.trashWords {
            let locale = Locale(identifier: language)
            let notice = StoppedMoveNoticePresentation(locale: locale)
            // A copy may be in the Trash, and the Trash is to be checked too.
            #expect(notice.detail.components(separatedBy: trash).count == 3, "\(language): \(notice.detail)")
            // Two sentences: a third one said that Dayline deleted nothing.
            let sentences = notice.detail.split { ".。।".contains($0) }
            #expect(sentences.count == 2, "\(language): \(notice.detail)")
            // It takes no more room than the warning after a server restore, which has the same layout.
            let restore = RestoreAccessNoticePresentation(locale: locale)
            #expect(
                notice.accessibilityLabel.count <= restore.accessibilityLabel.count,
                "\(language): \(notice.accessibilityLabel)")
        }
    }

    @Test("The local data notices name the problem and the action, in English and German")
    func localDataNotice() {
        let failed = LocalDataNoticePresentation.readFailed(locale: Self.english)
        #expect(failed.title == "Couldn't read your tasks")
        #expect(failed.actionTitle == ErrorAction.retry.title(locale: Self.english))
        let one = LocalDataNoticePresentation.unreadable(taskCount: 1, locale: Self.english)
        #expect(one.title == "A task can't be shown")
        #expect(one.actionTitle == "Dismiss")
        #expect(LocalDataNoticePresentation.unreadable(taskCount: 3, locale: Self.english).title == "3 tasks can't be shown")
        #expect(
            LocalDataNoticePresentation.unreadable(taskCount: 3, locale: Self.german).title
                == "3 Aufgaben können nicht angezeigt werden")
        #expect(LocalDataNoticePresentation.readFailed(locale: Self.german).detail != failed.detail)
        #expect(
            StorageFailurePresentation.detail(locale: Self.german) != StorageFailurePresentation.detail(locale: Self.english))
    }

    // MARK: Refused changes to projects, sections and labels (issue #26)

    @Test("An offline rename stopped for encryption offers a copy without exposing the server name")
    func protectedRename() {
        let change = RefusedStructureChange(
            id: "c", kind: .project, entityID: "p", currentName: "enc:v2:c2VhbGVk",
            reason: RefusedStructureChange.protectedNameReason, name: "House")
        for locale in [Self.english, Self.german] {
            let notice = RefusedStructurePresentation(change, canCorrect: false, locale: locale)
            #expect(!notice.accessibilityLabel.contains("enc:"))
            #expect(notice.enteredName == "House")
            #expect(notice.canCopyName)
            #expect(notice.encryptedNameText != nil)
            #expect(notice.notAllowedText == nil)
            #expect(notice.reason.contains(locale == Self.english ? "encrypted" : "verschlüsselt"))
            #expect(notice.copyTitle == (locale == Self.english ? "Copy Name" : "Namen kopieren"))
        }
    }

    private func refused(
        _ kind: RefusedStructureChange.Kind, reason: String = "forbidden", name: String? = "Finished",
        isNew: Bool = false
    ) -> RefusedStructureChange {
        RefusedStructureChange(
            id: "c", kind: kind, entityID: "x", currentName: "Done", reason: reason, name: name, isNew: isNew)
    }

    @Test("A refused project, section or label change names the item and the reason, in English and German")
    func refusedStructure() {
        let english = RefusedStructurePresentation(refused(.section), canCorrect: true, locale: Self.english)
        #expect(english.title == "Your change to the section “Done” was refused.")
        #expect(english.reason == "You don't have permission to make this change.")
        #expect(english.accessibilityLabel == english.title + " " + english.reason)
        #expect(english.showTitle == "Show…")
        #expect(english.sheetTitle == "Refused Change")
        #expect(english.rowsTitle == "Your Change")
        #expect(english.nameTitle == "Name")
        #expect(english.colorTitle == "Colour")
        #expect(english.copyTitle == "Copy Name")
        #expect(english.correctTitle == "Enter It Again")
        #expect(english.saveTitle == "Save")
        #expect(english.discardTitle == "Discard My Change")
        #expect(english.notAllowedText == nil)

        let german = RefusedStructurePresentation(refused(.section), canCorrect: true, locale: Self.german)
        #expect(german.title == "Deine Änderung am Abschnitt „Done“ wurde abgelehnt.")
        #expect(german.reason == "Du hast keine Berechtigung für diese Änderung.")
        #expect(german.showTitle == "Anzeigen…")
        #expect(german.sheetTitle == "Abgelehnte Änderung")
        #expect(german.nameTitle == "Name")
        #expect(german.colorTitle == "Farbe")
        #expect(german.copyTitle == "Namen kopieren")
        #expect(german.correctTitle == "Erneut eingeben")
        #expect(german.saveTitle == "Sichern")
        #expect(german.discardTitle == "Meine Änderung verwerfen")
        #expect(german.explanation.hasPrefix("Die Listen zeigen wieder die Version des Servers."))

        #expect(
            RefusedStructurePresentation(refused(.project), canCorrect: true, locale: Self.english).title
                == "Your change to the project “Done” was refused.")
        #expect(
            RefusedStructurePresentation(refused(.label), canCorrect: true, locale: Self.german).title
                == "Deine Änderung am Label „Done“ wurde abgelehnt.")
        #expect(
            RefusedStructurePresentation(refused(.label, reason: "invalid"), canCorrect: true, locale: Self.german)
                .reason == "Der Server hat diesen Wert nicht akzeptiert.")
    }

    @Test("A refused archive or restore says so, and names the sub-projects refused with it")
    func refusedArchive() {
        func noValueText(archived: Bool?, others: [String] = [], _ locale: Locale) -> String {
            let change = RefusedStructureChange(
                id: "c1", kind: .project, entityID: "report", currentName: "Report", projectID: "report",
                reason: "forbidden", archived: archived, otherNames: others)
            return RefusedStructurePresentation(change, canCorrect: false, locale: locale).noValueText
        }
        #expect(noValueText(archived: true, Self.english) == "The server didn't archive this project.")
        #expect(
            noValueText(archived: true, others: ["Travel", "Trips"], Self.english)
                == "The server didn't archive this project. Also not archived: Travel, Trips.")
        #expect(
            noValueText(archived: true, others: ["Travel"], Self.german)
                == "Der Server hat dieses Projekt nicht archiviert. Ebenfalls nicht archiviert: Travel.")
        #expect(noValueText(archived: false, Self.english) == "The server didn't restore this project.")
        #expect(
            noValueText(archived: false, Self.german) == "Der Server hat dieses Projekt nicht wiederhergestellt.")
        #expect(noValueText(archived: nil, Self.english) == "What you changed can't be shown here.")
    }

    @Test("Without the right to change it, the sheet says why the value can't be entered again")
    func refusedStructureWithoutRights() {
        let english = RefusedStructurePresentation(refused(.project), canCorrect: false, locale: Self.english)
        #expect(
            english.notAllowedText
                == "Your role in this project doesn't allow this change, so it can't be entered again here.")
        let german = RefusedStructurePresentation(refused(.project), canCorrect: false, locale: Self.german)
        #expect(german.notAllowedText?.hasPrefix("Deine Rolle in diesem Projekt erlaubt diese Änderung nicht") == true)
        // A move has no value, and a refused new item is explained on its own.
        #expect(RefusedStructurePresentation(refused(.project, name: nil), canCorrect: false).notAllowedText == nil)
        let new = RefusedStructurePresentation(refused(.section, isNew: true), canCorrect: false, locale: Self.english)
        #expect(new.notAllowedText == nil)
        #expect(new.explanation == "The server didn't save it. It is on this device only.")
        #expect(
            RefusedStructurePresentation(refused(.section, isNew: true), canCorrect: false, locale: Self.german)
                .explanation == "Der Server hat es nicht gespeichert. Es ist nur auf diesem Gerät.")
    }
}
