#if os(iOS)
import OpenTodoFeatures
import Testing
@testable import OpenTodo

@MainActor
struct WidgetBackgroundFlushTests {
    @MainActor
    private final class Grant {
        var events: [String] = []
        var expire: (@MainActor @Sendable () -> Void)?
        var system: BackgroundFlush.System {
            .init(
                begin: {
                    self.events.append("begin")
                    self.expire = $0
                    return 17
                },
                end: { id in
                    #expect(id == 17)
                    self.events.append("end")
                })
        }
    }

    @Test func grantCoversBothWidgetWritesInOrder() async {
        let grant = Grant()
        let flush = AppExtensionLink.flushWidgets(
            system: grant.system, today: { grant.events.append("today") }, lists: { grant.events.append("lists") })
        #expect(grant.events == ["begin"])
        await flush.waitUntilDone()
        grant.expire?()
        #expect(grant.events == ["begin", "today", "lists", "end"])
    }

    @Test func expirationDuringTodayDoesNotStartAnotherWrite() async {
        let grant = Grant()
        let flush = AppExtensionLink.flushWidgets(
            system: grant.system,
            today: {
                grant.events.append("today")
                grant.expire?()
            },
            lists: { grant.events.append("lists") })
        await flush.waitUntilDone()
        #expect(grant.events == ["begin", "today", "end"])
    }
}
#endif
