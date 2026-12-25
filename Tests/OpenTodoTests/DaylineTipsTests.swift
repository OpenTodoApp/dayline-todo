import Foundation
import StoreKit
import StoreKitTest
import Testing
@testable import OpenTodo

@MainActor
@Suite("Optional tips")
struct DaylineTipsTests {
    @Test("Cancellation returns to the choices without a failure or a thank you")
    func cancellation() async {
        let tips = DaylineTips()
        await tips.purchase { .userCancelled }
        #expect(tips.status == .ready)
        await tips.purchase { throw StoreKitError.userCancelled }
        #expect(tips.status == .ready)
    }

    @Test("A failed purchase can be retried, a pending purchase cannot be submitted twice")
    func retry() async {
        let tips = DaylineTips()
        await tips.purchase { throw StoreKitError.networkError(URLError(.notConnectedToInternet)) }
        #expect(tips.status == .failed)
        await tips.purchase { .pending }
        #expect(tips.status == .pending)
        await tips.purchase {
            Issue.record("Duplicate purchase")
            return .userCancelled
        }
        #expect(tips.status == .pending)
    }

    @Test("Only one purchase can run across windows")
    func singlePurchase() async {
        let tips = DaylineTips()
        await tips.purchase {
            tips.resetFeedback()
            #expect(tips.status == .purchasing)
            await tips.purchase {
                Issue.record("Duplicate purchase")
                return .pending
            }
            return .userCancelled
        }
        #expect(tips.status == .ready)
    }

    @Test("The local StoreKit catalog offers three consumables in order and allows repeat purchases")
    func localTips() async throws {
        let url = try #require(Bundle(for: TestBundle.self).url(forResource: "DaylineTips", withExtension: "storekit"))
        let session = try SKTestSession(contentsOf: url)
        session.resetToDefaultState()
        session.disableDialogs = true
        // Clearing starts a sync in the background, and StoreKit never publishes a purchase
        // made during it. Every run clears at its end, so clear only what an aborted one left.
        if !session.allTransactions().isEmpty { session.clearTransactions() }
        defer { session.clearTransactions() }
        let tips = DaylineTips()
        let products = try await DaylineTips.products()
        #expect(products.map(\.id) == DaylineTips.productIDs)
        #expect(products.map(\.price) == [99, 299, 499].map { Decimal($0) / 100 })
        let coffee = try #require(products.first)
        var purchases = Set<UInt64>()
        // StoreKit's copy of the queue expires after 15 seconds, and the next query syncs it.
        // Right after a purchase that sync shows the tip early. The purchase's own sync then
        // overlaps with finishing the tip and can leave it in the queue for good. So query
        // once before buying, and only the purchase's own sync can show the tip.
        for await _ in Transaction.unfinished {}
        for product in products + [coffee] {
            // A simulated purchase can return before StoreKit publishes it. Observe
            // the verified entry before finishing it, then drain it before buying again.
            let purchase = try await session.buyProduct(identifier: product.id)
            try #require(purchase.environment == .xcode)
            try #require(purchase.productID == product.id)
            try #require(purchases.insert(purchase.id).inserted)
            let queued = try await waitForPurchase(purchase.id, present: true)
            let result = try #require(queued, "Tip \(purchase.id) never entered the queue")
            let transaction = try result.payloadValue
            try #require(transaction.environment == .xcode && transaction.productID == product.id)
            await tips.purchase { .success(result) }
            try #require(tips.status == .completed(isTest: true))
            let pending = try await waitForPurchase(purchase.id, present: false)
            try #require(pending == nil, "Tip \(purchase.id) was not finished")
            tips.resetFeedback()
        }
        try #require(purchases.count == 4)
        // A later purchase must not bring back an earlier one.
        for await result in Transaction.unfinished {
            let transaction = try result.payloadValue
            #expect(!purchases.contains(transaction.id))
        }
    }

    private func waitForPurchase(_ id: UInt64, present: Bool) async throws -> VerificationResult<Transaction>? {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(3)
        while true {
            let entry = try await Transaction.unfinished.first { @Sendable in try $0.payloadValue.id == id }
            if (entry != nil) == present || clock.now >= deadline { return entry }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    private final class TestBundle {}
}
