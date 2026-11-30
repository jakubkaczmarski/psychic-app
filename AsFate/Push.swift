import Foundation
import UIKit
import UserNotifications

// Push notifications from the server: your reading for two is ready, or a friend has started one with you.
// Morning messages are separate: those are scheduled on the phone (see MorningMessages).

enum Push {
    /// Which of Apple's push services this build's token belongs to: builds run from Xcode use the
    /// sandbox, TestFlight and App Store builds use production.
    static var environment: String {
        #if DEBUG
        "sandbox"
        #else
        "production"
        #endif
    }

    /// iOS hasn't been asked about notifications yet, so asking will show the system prompt.
    static func undecided() async -> Bool {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .notDetermined
    }

    /// The code of the reading a notification is about, if it is one of ours.
    static func pairCode(in userInfo: [AnyHashable: Any]) -> String? {
        guard userInfo["action"] as? String == "pair", let code = userInfo["code"] as? String else { return nil }
        let clean = PairLink.clean(code)
        return clean.count == PairLink.codeLength ? clean : nil
    }
}

extension Notification.Name {
    /// iOS handed over this install's push token (the object is the token in hex).
    static let pushTokenReceived = Notification.Name("pushTokenReceived")
    /// The user tapped a notification about a reading for two (the object is its code).
    static let openPairFromPush = Notification.Name("openPairFromPush")
    /// A notification about a reading for two arrived while the app was open.
    static let pairPushArrived = Notification.Name("pairPushArrived")
}

extension ReadingClient {
    private struct TokenBody: Encodable { let token: String; let environment: String }

    func registerPush(token: String) async throws {
        _ = try await jsonCall("PUT", "v1/push-token", body: TokenBody(token: token, environment: Push.environment))
    }
}
