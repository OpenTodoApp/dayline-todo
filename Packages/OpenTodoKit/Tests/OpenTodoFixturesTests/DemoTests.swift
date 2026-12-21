import Foundation
import OpenTodoFixtures
import OpenTodoModel
import Testing

@Suite("Onboarding demo")
struct DemoTests {
    @Test("Today highlights the blog alongside everyday tasks", arguments: FixtureLanguage.allCases)
    func demo(language: FixtureLanguage) throws {
        let data = Fixtures.demo(language)
        let blog = try #require(data.projects.first { $0.name == "Caschys Blog" })
        let buckets = TodayBucketing.buckets(
            for: data.tasks, now: Fixtures.referenceDate, calendar: Fixtures.referenceCalendar)
        let today = buckets.today.filter { $0.projectID == blog.id }
        let visit = language == .german ? "Caschys Blog besuchen" : "Visit Caschy’s blog"
        #expect(today.contains { $0.title == visit })
        #expect(today.contains { $0.notes?.contains("preferences/source?q=stadt-bremerhaven.de") == true })
        let socials = try #require(today.first { $0.notes?.contains("whatsapp.com/channel/") == true }?.notes)
        for channel in ["Threads", "Facebook", "X"] {
            #expect(socials.contains("[\(channel)](https://"))
        }
        #expect(data.tasks.contains { $0.id == Fixtures.SampleTask.buyMilk.id(language) })
        let ids = Set(data.tasks.map(\.id))
        #expect(ids.count == data.tasks.count)
        #expect(data.reminders.allSatisfy { ids.contains($0.taskID) })
        let projects = Set(data.projects.map(\.id))
        #expect(data.tasks.compactMap(\.projectID).allSatisfy { projects.contains($0) })
    }

    @Test("English and German keep the sample's IDs and texts", arguments: FixtureLanguage.allCases)
    func sampleLanguages(language: FixtureLanguage) {
        let data = Fixtures.demo(in: DemoLanguage(language))
        #expect(data == Fixtures.demo(language))
        let sample = Fixtures.sample(language)
        let everyday = Fixtures.demoEverydayTasks.map { $0.id(language) }
        #expect(Set(data.tasks.suffix(everyday.count).map(\.id)) == Set(everyday))
        #expect(data.tasks.suffix(everyday.count) == sample.tasks.filter { everyday.contains($0.id) })
        let projects = ["demo-\(language.rawValue)-blog", "fixture-\(language.rawValue)-project-home"]
        #expect(data.projects.map(\.id.rawValue) == projects)
        #expect(data.labels == sample.labels && data.places == sample.places)
    }

    @Test("Every language has English's plan, links and relations, in its own words", arguments: DemoLanguage.allCases)
    func translated(language: DemoLanguage) throws {
        let english = Fixtures.demo(in: .english)
        let data = Fixtures.demo(in: language)
        #expect(data == Fixtures.demo(in: language), "Deterministic")
        #expect(data.tasks.count == english.tasks.count)
        #expect(data.projects.count == english.projects.count)
        #expect(data.labels.count == english.labels.count)
        #expect(data.places.count == english.places.count)
        #expect(data.reminders.count == english.reminders.count)

        // IDs carry the language, so two demos never share one.
        let prefixes = ["demo-\(language.rawValue)-", "fixture-\(language.rawValue)-"]
        let allIDs = data.tasks.map(\.id.rawValue) + data.projects.map(\.id.rawValue) + data.labels.map(\.id.rawValue)
            + data.places.map(\.id.rawValue) + data.reminders.map(\.id.rawValue)
        #expect(Set(allIDs).count == allIDs.count)
        #expect(allIDs.allSatisfy { id in prefixes.contains { id.hasPrefix($0) } })
        #expect(allIDs.allSatisfy { Identifier<TaskItem>($0).isWellFormed })

        // The same dates, order, priorities and plan as English, task by task.
        for (left, right) in zip(english.tasks, data.tasks) {
            #expect(left.due == right.due && left.deadline == right.deadline && left.evening == right.evening)
            #expect(left.priority == right.priority && left.position == right.position)
            #expect(left.completedAt == right.completedAt && left.labelIDs.count == right.labelIDs.count)
            #expect((left.projectID == nil) == (right.projectID == nil))
            #expect(left.location?.coordinate == right.location?.coordinate)
            #expect(Self.links(left.notes) == Self.links(right.notes), "\(right.id)")
            if language.fixtureLanguage == nil {
                #expect(left.title != right.title && !right.title.isEmpty, "\(right.id)")
                #expect(left.location?.name != right.location?.name || left.location == nil, "\(right.id)")
            }
        }
        if language.fixtureLanguage == nil {
            #expect(zip(english.labels, data.labels).allSatisfy { $0.name != $1.name && $0.color == $1.color })
            #expect(zip(english.places, data.places).allSatisfy { $0.name != $1.name && $0.geo == $1.geo })
            #expect(zip(english.projects, data.projects).dropFirst().allSatisfy { $0.name != $1.name })
        }

        // Every reference leads to something in the same demo.
        let tasks = Set(data.tasks.map(\.id))
        let projects = Set(data.projects.map(\.id))
        let labels = Set(data.labels.map(\.id))
        let places = Set(data.places.map(\.id))
        #expect(data.reminders.allSatisfy { tasks.contains($0.taskID) })
        #expect(data.tasks.compactMap(\.projectID).allSatisfy { projects.contains($0) })
        #expect(data.tasks.flatMap(\.labelIDs).allSatisfy { labels.contains($0) })
        #expect(data.tasks.compactMap(\.parentID).allSatisfy { tasks.contains($0) })
        #expect(data.tasks.compactMap(\.location?.placeID).allSatisfy { places.contains($0) })

        // The blog keeps its name and public links, and Today shows it.
        let blog = try #require(data.projects.first { $0.name == "Caschys Blog" })
        let today = TodayBucketing.buckets(
            for: data.tasks, now: Fixtures.referenceDate, calendar: Fixtures.referenceCalendar
        ).today
        #expect(today.filter { $0.projectID == blog.id }.count == 4)
        for link in data.tasks.flatMap({ Self.links($0.notes) }) {
            #expect(URL(string: link)?.scheme == "https", "\(link)")
        }
    }

    @Test("The address search speaks the demo's language", arguments: DemoLanguage.allCases)
    func placeSearch(language: DemoLanguage) {
        let english = Fixtures.demoPlaceSearchCatalog(.english)
        let results = Fixtures.demoPlaceSearchCatalog(language)
        #expect(results.map(\.coordinate) == english.map(\.coordinate))
        #expect(results.allSatisfy { !$0.name.isEmpty && !$0.address.isEmpty })
        if language.fixtureLanguage == nil {
            #expect(zip(english, results).allSatisfy { $0.name != $1.name })
        }
    }

    @Test(
        "The interface language picks the demo, with its script; anything else is English",
        arguments: [
            ("de_CH", DemoLanguage.german), ("en_US", .english), ("zh_CN", .simplifiedChinese),
            ("zh-Hans-SG", .simplifiedChinese), ("es_MX", .spanish), ("fr_CA", .french), ("it_IT", .italian),
            ("pt_BR", .brazilianPortuguese), ("pt_PT", .brazilianPortuguese), ("ja_JP", .japanese),
            ("ko_KR", .korean), ("zh_TW", .traditionalChinese), ("zh-Hant", .traditionalChinese),
            ("zh_HK", .traditionalChinese), ("zh_MO", .traditionalChinese), ("ar_SA", .arabic),
            ("ar_EG", .arabic), ("hi_IN", .hindi), ("ru_RU", .russian),
            ("tr_TR", .turkish), ("nl_BE", .dutch), ("pl_PL", .polish),
            ("sv_SE", .english),
        ])
    func language(_ identifier: String, _ expected: DemoLanguage) {
        #expect(DemoLanguage(locale: Locale(identifier: identifier)) == expected)
    }

    /// The targets of the Markdown links in `notes`, in order.
    private static func links(_ notes: String?) -> [String] {
        guard let notes, let expression = try? NSRegularExpression(pattern: #"\]\(([^)]+)\)"#) else { return [] }
        return expression.matches(in: notes, range: NSRange(notes.startIndex..., in: notes)).compactMap {
            Range($0.range(at: 1), in: notes).map { String(notes[$0]) }
        }
    }
}
