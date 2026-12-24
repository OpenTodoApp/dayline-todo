import OpenTodoPersistence
import Testing

@testable import OpenTodoSync

@Suite("The keys of projects kept aside (issue #81)")
struct WithheldProjectKeyTests {
    @Test("The store recognises them when it counts without the sync engine")
    func prefix() {
        #expect(SQLiteLocalStore.withheldProjectKeyPrefix == WithheldProjects.keyPrefix)
    }
}
