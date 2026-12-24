import SwiftUI
import UIKit
import UserNotifications

/// Receives the APNs callbacks and registers the notification categories at launch.
final class AppDelegate: NSObject, UIApplicationDelegate {
    private var actions: NotificationActions?

    func application(
        _ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        // The delegate is set before launch ends, so a tap that launched the app is delivered to it.
        let actions = NotificationActions(model: .shared)
        self.actions = actions
        UNUserNotificationCenter.current().delegate = actions
        AppModel.registerCategories()
        #if DEBUG
            FixtureNotification.postIfAsked()
            FixtureNotification.openIfAsked(.shared)
        #endif
        Task { await PushRegistration.shared.refreshIfAuthorized() }
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        Task { await PushRegistration.shared.didRegister(deviceToken: deviceToken) }
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        Task { await PushRegistration.shared.didFail() }
    }
}

@main
struct RipcordApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = AppModel.shared

    var body: some Scene {
        WindowGroup {
            RootView(model: model)
        }
    }
}

/// The app's one window: the inbox, with pairing, requests, settings and About reached from it. While the app is
/// in the foreground it posts any signed answer that has not reached the hub.
struct RootView: View {
    @Bindable var model: AppModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var showFirstRun: Bool
    @AppStorage(Appearance.key) private var appearance = Appearance.system

    init(model: AppModel) {
        _model = Bindable(model)
        _showFirstRun = State(initialValue: model.shouldShowFirstRun())
    }

    var body: some View {
        NavigationStack(path: $model.route) {
            InboxView(app: model)
        }
        .appearance(appearance)
        .recordingOpenedURLs()
        .fullScreenCover(isPresented: $showFirstRun) {
            FirstRunView(app: model) {
                FirstRun.complete(defaults: .standard)
                showFirstRun = false
            }
        }
        .task(id: scenePhase) {
            if scenePhase == .active {
                await model.resumePending()
                await model.refreshRelay()
            }
        }
    }
}
