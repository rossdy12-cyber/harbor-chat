import SwiftUI
import UIKit
import UserNotifications

final class HarborAppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    func application(
        _ application: UIApplication,
        didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
    ) {
        let hex = deviceToken.map { String(format: "%02x", $0) }.joined()
        Task { @MainActor in
            ChatStore.shared?.didRegisterAPNsToken(hex)
        }
    }

    func application(
        _ application: UIApplication,
        didFailToRegisterForRemoteNotificationsWithError error: Error
    ) {
        let msg = error.localizedDescription
        Task { @MainActor in
            ChatStore.shared?.didFailAPNsRegistration(msg)
        }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list, .sound])
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let tid = response.notification.request.content.userInfo["threadId"] as? String
        if let tid, !tid.isEmpty {
            Task { @MainActor in
                ChatStore.shared?.select(tid)
            }
        }
        completionHandler()
    }
}

@main
struct HarborChatApp: App {
    @UIApplicationDelegateAdaptor(HarborAppDelegate.self) private var appDelegate
    @StateObject private var store = ChatStore()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
                .preferredColorScheme(.dark)
                .tint(Theme.red)
        }
    }
}

struct RootView: View {
    @EnvironmentObject private var store: ChatStore
    @State private var showThreads = false
    @State private var showNewChat = false
    @State private var showAccount = false

    var body: some View {
        Group {
            if store.isAuthenticated {
                NavigationStack {
                    ChatView()
                        .navigationTitle(store.current?.title ?? "Harbor")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .topBarLeading) {
                                HStack(spacing: 12) {
                                    Button { showThreads = true } label: {
                                        Image(systemName: "line.3.horizontal")
                                            .foregroundStyle(Theme.ink)
                                    }
                                    .accessibilityLabel("Conversations")

                                    Button { showNewChat = true } label: {
                                        Image(systemName: "square.and.pencil")
                                            .foregroundStyle(Theme.agy)
                                    }
                                    .accessibilityLabel("New Conversation")
                                }
                            }
                            ToolbarItem(placement: .topBarTrailing) {
                                HStack(spacing: 8) {
                                    StatePill(state: store.state)
                                    Button { showAccount = true } label: {
                                        Image(systemName: "lock.shield")
                                            .font(.system(size: 14, weight: .semibold))
                                            .foregroundStyle(Theme.dim)
                                    }
                                    .accessibilityLabel("Account & Security")
                                }
                            }
                        }
                        .toolbarBackground(Theme.panel, for: .navigationBar)
                        .toolbarBackground(.visible, for: .navigationBar)
                }
                .sheet(isPresented: $showThreads) {
                    ThreadListView(isPresented: $showThreads, showNewChat: $showNewChat)
                        .environmentObject(store)
                        .presentationBackground(Theme.panel)
                }
                .sheet(isPresented: $showNewChat) {
                    NewChatSheet()
                        .environmentObject(store)
                        .presentationBackground(Theme.panel)
                }
                .sheet(isPresented: $showAccount) {
                    AccountSettingsSheet()
                        .environmentObject(store)
                        .presentationBackground(Theme.panel)
                }
            } else {
                AuthGateView()
                    .environmentObject(store)
            }
        }
        .task {
            await store.bootstrap()
        }
    }
}

struct StatePill: View {
    let state: ChatStore.State

    var body: some View {
        Text(label)
            .font(.system(size: 10, weight: .semibold, design: .monospaced))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.9))
            .foregroundStyle(Color.black)
            .clipShape(Capsule())
    }

    private var label: String {
        switch state {
        case .live: return "live"
        case .idle: return "idle"
        case .offline: return "offline"
        case .sending: return "sending"
        }
    }

    private var color: Color {
        switch state {
        case .live, .idle: return Theme.ok
        case .offline: return Theme.err
        case .sending: return Theme.warn
        }
    }
}
