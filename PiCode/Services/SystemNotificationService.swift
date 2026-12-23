//
//  SystemNotificationService.swift
//  PiCode
//
//  Pure notification delivery policy and bundle-guarded macOS
//  UNUserNotificationCenter wrapper. Safe to call in non-.app processes
//  (such as standalone swiftc smoke tests) where UserNotifications crashes on
//  accessing `.current()`.
//

import Foundation
import UserNotifications

enum NotificationEventKind: Equatable, Sendable {
    case completion
    case failure
    case extensionDialog
    case permissionRequest
}

enum NotificationPolicy {
    static let minimumCompletionDuration: TimeInterval = 5.0

    static func shouldDeliver(
        event: NotificationEventKind,
        enabled: Bool,
        isAppActive: Bool,
        isSelectedSession: Bool,
        turnDuration: TimeInterval?
    ) -> Bool {
        guard enabled else { return false }
        if isAppActive && isSelectedSession { return false }
        switch event {
        case .completion:
            guard let turnDuration, turnDuration >= minimumCompletionDuration else { return false }
            return true
        case .failure, .extensionDialog, .permissionRequest:
            return true
        }
    }
}

@MainActor
final class SystemNotificationService {
    nonisolated static let controllerKeyUserInfoKey = "controllerKey"
    nonisolated static let requestIDUserInfoKey = "permissionRequestID"
    nonisolated static let permissionRequestCategoryID = "picode.permissionRequest"
    nonisolated static let allowOnceActionID = "picode.permission.allowOnce"
    nonisolated static let rejectActionID = "picode.permission.reject"

    static var isNotificationCenterAvailable: Bool {
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    }

    var onOpenSession: ((_ sessionKey: String) -> Void)?
    var onPermissionAction: ((_ sessionKey: String, _ requestID: String, _ allow: Bool) -> Void)?

    private var delegateProxy: NotificationDelegateProxy?

    private var center: UNUserNotificationCenter? {
        guard Self.isNotificationCenterAvailable else { return nil }
        return UNUserNotificationCenter.current()
    }

    /// Registers interactive banner actions (`Allow Once` / `Reject`) for
    /// permission request notifications without pulling focus away from other apps.
    static func registerCategoriesIfAvailable() {
        guard isNotificationCenterAvailable else { return }
        let allowAction = UNNotificationAction(
            identifier: allowOnceActionID,
            title: L10n.string("Allow Once"),
            options: []
        )
        let rejectAction = UNNotificationAction(
            identifier: rejectActionID,
            title: L10n.string("Reject"),
            options: [.destructive]
        )
        let permissionCategory = UNNotificationCategory(
            identifier: permissionRequestCategoryID,
            actions: [allowAction, rejectAction],
            intentIdentifiers: [],
            options: []
        )
        UNUserNotificationCenter.current().setNotificationCategories([permissionCategory])
    }

    func installDelegateIfAvailable() {
        Self.registerCategoriesIfAvailable()
        guard let center, center.delegate == nil, delegateProxy == nil else { return }
        let proxy = NotificationDelegateProxy(
            onOpenSession: { [weak self] sessionKey in
                self?.onOpenSession?(sessionKey)
            },
            onPermissionAction: { [weak self] sessionKey, requestID, allow in
                self?.onPermissionAction?(sessionKey, requestID, allow)
            }
        )
        center.delegate = proxy
        delegateProxy = proxy
    }

    func authorizationStatus() async -> UNAuthorizationStatus {
        guard let center else { return .notDetermined }
        let settings = await center.notificationSettings()
        return settings.authorizationStatus
    }

    @discardableResult
    func requestAuthorizationIfNeeded() async -> Bool {
        guard let center else { return false }
        installDelegateIfAvailable()
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional:
            return true
        case .notDetermined:
            do {
                return try await center.requestAuthorization(options: [.alert, .sound, .badge])
            } catch {
                return false
            }
        default:
            return false
        }
    }

    @discardableResult
    func deliver(
        event: NotificationEventKind,
        title: String,
        body: String,
        sessionKey: String,
        enabled: Bool,
        isAppActive: Bool,
        isSelectedSession: Bool,
        turnDuration: TimeInterval?,
        permissionRequestID: String? = nil
    ) async -> Bool {
        guard NotificationPolicy.shouldDeliver(
            event: event,
            enabled: enabled,
            isAppActive: isAppActive,
            isSelectedSession: isSelectedSession,
            turnDuration: turnDuration
        ) else {
            return false
        }
        guard let center else { return false }
        installDelegateIfAvailable()

        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        var userInfo: [AnyHashable: Any] = [Self.controllerKeyUserInfoKey: sessionKey]
        if event == .permissionRequest, let permissionRequestID, !permissionRequestID.isEmpty {
            content.categoryIdentifier = Self.permissionRequestCategoryID
            userInfo[Self.requestIDUserInfoKey] = permissionRequestID
        }
        content.userInfo = userInfo

        let request = UNNotificationRequest(
            identifier: "picode.\(UUID().uuidString)",
            content: content,
            trigger: nil
        )
        do {
            try await center.add(request)
            return true
        } catch {
            return false
        }
    }
}

private final class NotificationDelegateProxy: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    private let onOpenSession: @MainActor (String) -> Void
    private let onPermissionAction: @MainActor (String, String, Bool) -> Void

    init(
        onOpenSession: @escaping @MainActor (String) -> Void,
        onPermissionAction: @escaping @MainActor (String, String, Bool) -> Void
    ) {
        self.onOpenSession = onOpenSession
        self.onPermissionAction = onPermissionAction
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound, .list])
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let userInfo = response.notification.request.content.userInfo
        let sessionKey = userInfo[SystemNotificationService.controllerKeyUserInfoKey] as? String
        let requestID = userInfo[SystemNotificationService.requestIDUserInfoKey] as? String
        let actionID = response.actionIdentifier

        if let sessionKey, let requestID,
           actionID == SystemNotificationService.allowOnceActionID || actionID == SystemNotificationService.rejectActionID {
            let allow = (actionID == SystemNotificationService.allowOnceActionID)
            Task { @MainActor in
                self.onPermissionAction(sessionKey, requestID, allow)
            }
        } else if let sessionKey {
            Task { @MainActor in
                self.onOpenSession(sessionKey)
            }
        }
        completionHandler()
    }
}
