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
        session.clearTransactions()
        defer { session.clearTransactions() }
        let tips = DaylineTips()
        let products = try await DaylineTips.products()
        #expect(products.map(\.id) == DaylineTips.productIDs)
        #expect(products.map(\.price) == [99, 299, 499].map { Decimal($0) / 100 })
        let coffee = try #require(products.first)
        var purchases = Set<UInt64>()
        for product in products + [coffee] {
            // SKTestSession returns the test transaction directly. Supply it as the
            // successful purchase result without opening a system sign-in dialog.
            let purchase = try await session.buyProduct(identifier: product.id)
            try #require(purchase.environment == .xcode)
            purchases.insert(purchase.id)
            await tips.purchase { .success(.verified(purchase)) }
            try #require(tips.status == .completed(isTest: true))
            tips.resetFeedback()
        }
        try #require(purchases.count == 4)
        // StoreKit can still return a just-finished transaction in the next snapshot.
        // Recheck the queue, never the purchase, and fail if any of our IDs remain.
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(3)
        var remaining = await unfinishedPurchases(in: purchases)
        while !remaining.isEmpty && clock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
            remaining = await unfinishedPurchases(in: purchases)
        }
        #expect(remaining.isEmpty)
    }

    private func unfinishedPurchases(in purchases: Set<UInt64>) async -> Set<UInt64> {
        var remaining = Set<UInt64>()
        for await result in Transaction.unfinished {
            if case .verified(let transaction) = result, purchases.contains(transaction.id) {
                remaining.insert(transaction.id)
            }
        }
        return remaining
    }

    private final class TestBundle {}
}
