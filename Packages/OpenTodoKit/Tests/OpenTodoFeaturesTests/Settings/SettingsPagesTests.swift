import Foundation
import OpenTodoModel
import OpenTodoRepository
import Testing
@testable import OpenTodoFeatures

/// Which Settings pages and rows exist, and which wait for another package (WP-42).
@Suite("Settings pages")
struct SettingsPagesTests {
    @Test("iPhone: the account card, then the pages in their sections; every page once")
    func phonePages() {
        let pages = SettingsPage.pages(on: .iPhone)
        #expect(pages.first == .account)
        #expect(Set(pages) == Set(SettingsPage.allCases))
        #expect(pages.count == SettingsPage.allCases.count, "No page twice")
        #expect(SettingsPage.phoneSections.first == [.sync], "Sync right below the account")
    }

    @Test("Mac: every page but Apple Watch is a toolbar tab, Account first")
    func macTabs() {
        let tabs = SettingsPage.pages(on: .mac)
        #expect(tabs.first == .account)
        #expect(Set(tabs) == Set(SettingsPage.allCases).subtracting([.appleWatch]))
        #expect(tabs.count == SettingsPage.allCases.count - 1)
    }

    @Test("Apple Watch: an iPhone page after Shortcuts, listed only with a paired Watch (issue #149)")
    func appleWatchPage() {
        #expect(SettingsPage.pages(on: .iPhone).contains(.appleWatch))
        #expect(!SettingsPage.macTabs.contains(.appleWatch))
        let group = SettingsPage.phoneSections.first { $0.contains(.appleWatch) }
        #expect(group?.last == .appleWatch)
        #expect(group?.contains(.shortcuts) == true)
        #expect(SettingsPage.phoneSections(showsAppleWatch: true) == SettingsPage.phoneSections)
        let unpaired = SettingsPage.phoneSections(showsAppleWatch: false)
        #expect(!unpaired.joined().contains(.appleWatch))
        #expect(Array(unpaired.joined()).count == SettingsPage.phoneSections.joined().count - 1)
        #expect(SettingsPage.appleWatch.titleKey == "Apple Watch")
        #expect(SettingsPage.appleWatch.symbol == "applewatch")
    }

    @Test("Every page has a title, a tile symbol and a tab symbol")
    func pageTexts() {
        for page in SettingsPage.allCases {
            #expect(!page.titleKey.isEmpty)
            #expect(!page.symbol.isEmpty)
            #expect(!page.macSymbol.isEmpty)
        }
        #expect(Set(SettingsPage.allCases.map(\.titleKey)).count == SettingsPage.allCases.count)
    }

    @Test("Only Quick Add’s destination is unavailable on both platforms")
    func quickAddDisabledEverywhere() {
        for platform in [SettingsPlatform.iPhone, .mac] {
            #expect(
                UnavailableSetting.disabled(on: .quickAdd, platform: platform)
                    == [.quickAddDestination])
        }
    }

    @Test("Location reminders are no longer Coming later: the setting is on the Notifications page (WP-46)")
    func comingLater() {
        #expect(UnavailableSetting.locationReminders.presentation(on: .iPhone) == .hidden)
        #expect(UnavailableSetting.locationReminders.presentation(on: .mac) == .hidden)
        #expect(UnavailableSetting.disabled(on: nil, platform: .iPhone).isEmpty)
        #expect(UnavailableSetting.disabled(on: nil, platform: .mac).isEmpty)
    }

    @Test("Notifications is a page on iPhone and a tab on the Mac, with nothing shown disabled (issue #156)")
    func notificationsPage() {
        #expect(SettingsPage.phoneSections.contains { $0.contains(.notifications) })
        #expect(SettingsPage.macTabs.contains(.notifications))
        #expect(SettingsPage.notifications.titleKey == "Notifications")
        for platform in [SettingsPlatform.iPhone, .mac] {
            #expect(UnavailableSetting.disabled(on: .notifications, platform: platform).isEmpty)
        }
    }

    @Test("Every unavailable setting says why")
    func reasons() {
        for setting in UnavailableSetting.allCases {
            #expect(!setting.reasonKey.isEmpty, "\(setting)")
            #expect(!setting.titleKey.isEmpty, "\(setting)")
        }
    }

    @Test("Nothing unavailable is shown on a page that works without it")
    func appearanceAndPlanningHaveNoDisabledRows() {
        for platform in [SettingsPlatform.iPhone, .mac] {
            #expect(UnavailableSetting.disabled(on: .appearance, platform: platform).isEmpty)
            #expect(UnavailableSetting.disabled(on: .planning, platform: platform).isEmpty)
            #expect(UnavailableSetting.disabled(on: .privacy, platform: platform).isEmpty)
        }
    }

    @Test("Weekend days start on the calendar's first weekday")
    func weekendOrder() {
        var german = Calendar(identifier: .gregorian)
        german.locale = Locale(identifier: "de_DE")
        german.firstWeekday = 2
        let days = WhenWeekendDay.ordered(for: german)
        #expect(days.first == .monday)
        #expect(days.last == .sunday)
        #expect(Set(days) == Set(WhenWeekendDay.allCases))
        #expect(WhenWeekendDay.saturday.name(in: german) == "Samstag")

        var american = Calendar(identifier: .gregorian)
        american.locale = Locale(identifier: "en_US")
        american.firstWeekday = 1
        #expect(WhenWeekendDay.ordered(for: american).first == .sunday)
        #expect(WhenWeekendDay.ordered(for: american).count == 7)
        #expect(WhenWeekendDay.sunday.name(in: american) == "Sunday")
    }

    @Test("The Weekend setting writes the When picker's preference")
    func weekendPreference() throws {
        let suite = "SettingsPagesTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = WhenPreferences(defaults: defaults)
        #expect(preferences.weekendDay == .saturday)
        preferences.weekendDay = .sunday
        #expect(defaults.integer(forKey: "when.weekendDay") == 1)
        #expect(WhenPreferences(defaults: defaults).weekendDay == .sunday)
    }

    @Test("Sync Now is offered only for a live account")
    @MainActor
    func syncNowNeedsLiveAccount() async {
        let model = SettingsModel(repository: FixtureRepository(projects: [], tasks: []), platform: .iPhone)
        #expect(!model.canSyncNow)
        await model.syncNow()
        #expect(!model.isSyncing)
    }
}
