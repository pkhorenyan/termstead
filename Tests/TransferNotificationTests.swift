import Foundation
import Testing
@testable import Termstead

struct TransferNotificationTests {
    @Test func waitsForEntireBatchAndCountsEachItemOnce() {
        let ids = (0..<50).map { _ in UUID() }
        var result = TransferBatchResult(ids: ids)
        for id in ids.dropLast() { result.record(id, outcome: .done) }
        #expect(!result.shouldNotify)
        result.record(ids[0], outcome: .failed)
        result.record(UUID(), outcome: .done)
        #expect(result.failed == 0)
        result.record(ids.last!, outcome: .done)
        #expect(result.shouldNotify)
        #expect(result.completed == 50)
    }

    @Test func failedBatchIncludesSuccessfulAndSkippedItems() {
        let ids = (0..<3).map { _ in UUID() }
        var result = TransferBatchResult(ids: ids)
        result.record(ids[0], outcome: .failed)
        #expect(!result.shouldNotify)
        result.record(ids[1], outcome: .done)
        result.record(ids[2], outcome: .skipped)
        #expect(result.shouldNotify)
        #expect(result.failed == 1)
        #expect(result.completed == 1)
        #expect(result.skipped == 1)
    }

    @Test func cancellationAndSkippedOnlyBatchesStayQuiet() {
        let ids = [UUID(), UUID()]
        var result = TransferBatchResult(ids: ids)
        result.record(ids[0], outcome: .done)
        result.record(ids[1], outcome: .cancelled)
        #expect(!result.shouldNotify)
        var skipped = TransferBatchResult(ids: ids)
        for id in ids { skipped.record(id, outcome: .skipped) }
        #expect(!skipped.shouldNotify)
    }

    @Test func cancellationDoesNotHideFailures() {
        let ids = [UUID(), UUID()]
        var result = TransferBatchResult(ids: ids)
        result.record(ids[0], outcome: .cancelled)
        result.record(ids[1], outcome: .failed)
        #expect(result.shouldNotify)
    }

    @Test func retryHasIndependentResult() {
        let id = UUID()
        var first = TransferBatchResult(ids: [id])
        first.record(id, outcome: .failed)
        var retry = TransferBatchResult(ids: [id])
        #expect(!retry.shouldNotify)
        retry.record(id, outcome: .done)
        #expect(retry.shouldNotify)
        #expect(retry.failed == 0)
        #expect(first.failed == 1)
    }

    @Test @MainActor func disconnectedPendingTransfersRemainRetryable() {
        let browser = FileBrowser(connection: nil)
        let queue = browser.transfers
        defer { queue.stop() }
        queue.upload([URL(fileURLWithPath: "/missing-one"), URL(fileURLWithPath: "/missing-two")], to: "/")
        #expect(browser.activities.count == 2)
        queue.sourceDisconnected()
        #expect(browser.activities.allSatisfy(queue.canRetry))
        queue.retry(browser.activities.map(\.id))
        #expect(browser.activities.allSatisfy { $0.state == .queued })
        queue.sourceDisconnected()
        #expect(browser.activities.allSatisfy(queue.canRetry))
    }

    @Test @MainActor func notificationPreferenceDefaultsAndLoads() {
        let name = "TransferNotificationTests.\(UUID())"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let settings = ThemeStore(defaults: defaults)
        #expect(settings.transferNotifications == .errors)
        defaults.set("all", forKey: TransferNotifications.preferenceKey)
        let allSettings = ThemeStore(defaults: defaults)
        #expect(allSettings.transferNotifications == .all)
        #expect(allSettings.snapshot.transferNotifications == .all)
    }
}
