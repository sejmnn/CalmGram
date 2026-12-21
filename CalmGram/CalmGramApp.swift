import SwiftUI
import UserNotifications
import AVFoundation

@main
struct CalmGramApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}

extension Notification.Name {
    static let calmOpenNotification = Notification.Name("calm.openNotification")
}

final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        // Background checking is off for now (notifications come from the official app).
        // NotificationChecker.register()
        UNUserNotificationCenter.current().delegate = self
        // Voice messages and videos play out loud even with the silent switch on
        // (like Instagram and Safari); other audio, e.g. music, gets mixed in.
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, options: [.mixWithOthers])
        return true
    }

    /// Tapping a notification opens the chat (or activity) it is about.
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        await MainActor.run {
            NotificationCenter.default.post(name: .calmOpenNotification, object: nil, userInfo: info)
        }
    }

    /// Inside the app you see it anyway.
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        []
    }
}
