import SwiftUI

/// The menu button's sheet: every chat DeepAI Code has, newest first.
struct ThreadListView: View {
    @EnvironmentObject private var store: ChatStore
    @Binding var isPresented: Bool
    @State private var filter = ""

    var body: some View {
        NavigationStack {
            ZStack {
                BloodBackground()
                List {
                    ForEach(filtered) { thread in
                        Button {
                            store.select(thread.id)
                            isPresented = false
                        } label: {
                            row(thread)
                        }
                        .listRowBackground(thread.id == store.currentThreadID
                                           ? Theme.oxblood.opacity(0.35) : Color.clear)
                        .listRowSeparatorTint(Theme.line)
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .searchable(text: $filter, prompt: "filter chats")
            }
            .navigationTitle("Chats")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("done") { isPresented = false }
                        .foregroundStyle(Theme.red)
                }
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        Task { await store.loadThreads() }
                    } label: {
                        Image(systemName: "arrow.clockwise").foregroundStyle(Theme.dim)
                    }
                }
            }
            .toolbarBackground(Theme.panel, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
        }
        .task { await store.loadThreads() }
    }

    private var filtered: [ChatThread] {
        guard !filter.isEmpty else { return store.threads }
        let q = filter.lowercased()
        return store.threads.filter {
            $0.title.lowercased().contains(q) || ($0.preview ?? "").lowercased().contains(q)
        }
    }

    private func row(_ thread: ChatThread) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(thread.title)
                .font(.system(size: 14, weight: .medium, design: .serif))
                .foregroundStyle(Theme.ink)
                .lineLimit(2)
            HStack(spacing: 8) {
                if let src = thread.sourceName {
                    Text(src.uppercased())
                        .foregroundStyle(Theme.red.opacity(0.8))
                }
                Text("\(thread.events) ev")
                Text(thread.lastAt.map { EventRow.clock($0) } ?? "")
                if let role = thread.lastRole { Text(role) }
            }
            .font(.system(size: 10, design: .monospaced))
            .foregroundStyle(Theme.dim)
            if let preview = thread.preview, !preview.isEmpty {
                Text(preview)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Theme.dim.opacity(0.8))
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 4)
    }
}
