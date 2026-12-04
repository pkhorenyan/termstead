import AppKit
import Observation
import UserNotifications

/// A drag or file-picker operation produces one result, including after retries.
struct TransferBatchResult {
    enum Outcome { case done, failed, skipped, cancelled }
    private(set) var remaining: Set<UUID>
    private(set) var completed = 0
    private(set) var failed = 0
    private(set) var skipped = 0
    private(set) var cancelled = 0

    init(ids: [UUID]) { remaining = Set(ids) }

    mutating func record(_ id: UUID, outcome: Outcome) {
        guard remaining.remove(id) != nil else { return }
        switch outcome {
        case .done: completed += 1
        case .failed: failed += 1
        case .skipped: skipped += 1
        case .cancelled: cancelled += 1
        }
    }

    var shouldNotify: Bool {
        remaining.isEmpty && (failed > 0 || (completed > 0 && cancelled == 0))
    }

    var body: String {
        var parts = ["\(completed) completed"]
        if failed > 0 { parts.append("\(failed) failed. Reconnect if needed, then retry in the transfer queue") }
        if skipped > 0 { parts.append("\(skipped) skipped") }
        if cancelled > 0 { parts.append("\(cancelled) cancelled") }
        return parts.joined(separator: ". ") + "."
    }
}

@MainActor
@Observable
final class TransferNotifications: NSObject, UNUserNotificationCenterDelegate {
    enum Mode: String, CaseIterable, Identifiable {
        case off, errors, all
        var id: String { rawValue }
        var label: String {
            switch self {
            case .off: "Off"
            case .errors: "Errors Only"
            case .all: "Completion and Errors"
            }
        }
    }

    static let preferenceKey = "files.transferNotifications"
    static let shared = TransferNotifications()
    private(set) var authorization: UNAuthorizationStatus = .notDetermined
    private(set) var authorizationError: String?
    @ObservationIgnored var onOpen: ((UUID) -> Void)?

    func start() { UNUserNotificationCenter.current().delegate = self }

    func refreshAuthorization() async {
        authorization = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }

    func requestAuthorization() async {
        do {
            _ = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
            authorizationError = nil
        } catch {
            authorizationError = error.localizedDescription
        }
        await refreshAuthorization()
    }

    func send(batch: UUID, result: TransferBatchResult, connectionID: UUID, host: String) {
        guard result.shouldNotify, !NSApp.isActive else { return }
        Task {
            let center = UNUserNotificationCenter.current()
            let settings = await center.notificationSettings()
            let mode = UserDefaults.standard.string(forKey: Self.preferenceKey).flatMap(Mode.init) ?? .errors
            guard mode != .off, mode == .all || result.failed > 0,
                  settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional,
                  !NSApp.isActive else { return }
            let content = UNMutableNotificationContent()
            content.title = result.failed > 0 ? "File transfer failed — \(host)" : "File transfer complete — \(host)"
            content.body = result.body
            content.sound = .default
            content.threadIdentifier = "sftp-\(connectionID)"
            content.userInfo = ["connectionID": connectionID.uuidString]
            do {
                try await center.add(UNNotificationRequest(identifier: "sftp-\(batch)", content: content, trigger: nil))
            } catch {
                // The queue remains the source of truth if notification delivery fails.
                NSLog("Transfer notification delivery failed: %@", error.localizedDescription)
            }
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        // Suppress banners if Termstead becomes active before delivery.
        completionHandler([])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let id = (response.notification.request.content.userInfo["connectionID"] as? String).flatMap(UUID.init(uuidString:))
        if response.actionIdentifier == UNNotificationDefaultActionIdentifier, let id {
            Task { @MainActor in
                self.onOpen?(id)
                NSApp.activate(ignoringOtherApps: true)
            }
        }
        completionHandler()
    }
}
