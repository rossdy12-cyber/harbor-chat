import SwiftUI

@main
struct HarborChatApp: App {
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

    var body: some View {
        NavigationStack {
            ChatView()
                .navigationTitle(store.current?.title ?? "Harbor")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button { showThreads = true } label: {
                            Image(systemName: "line.3.horizontal")
                                .foregroundStyle(Theme.ink)
                        }
                        .accessibilityLabel("Chats")
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        StatePill(state: store.state)
                    }
                }
                .toolbarBackground(Theme.panel, for: .navigationBar)
                .toolbarBackground(.visible, for: .navigationBar)
        }
        .sheet(isPresented: $showThreads) {
            ThreadListView(isPresented: $showThreads)
                .environmentObject(store)
                .presentationBackground(Theme.panel)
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
