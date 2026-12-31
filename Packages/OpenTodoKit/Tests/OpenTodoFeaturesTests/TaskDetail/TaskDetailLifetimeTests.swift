import Foundation
import OpenTodoFeatures
import Testing

@MainActor
struct TaskDetailLifetimeTests {
    init() async { await rushIsOver() }

    @Test func releasesDetailAfterNavigation() async throws {
        let (lists, window) = makeLists(makeDetailRepository())
        defer { window.cancel() }
        let visits = ProcessInfo.processInfo.environment["DAYLINE_LARGE_ACCOUNT"] == "1" ? 100 : 2
        for index in 0..<visits {
            weak var previous: TaskDetailModel?
            do {
                let detail = lists.detailModel(index.isMultiple(of: 2) ? T.cancelMembership.en : T.renewPassport.en)
                previous = detail
                let visible = Task { await detail.run() }
                defer { visible.cancel() }
                try #require(await eventually { detail.phase == .loaded })
                visible.cancel()
                await visible.value
            }
            try #require(await eventually { previous == nil })
        }
    }
}
