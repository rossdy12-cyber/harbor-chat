import SwiftUI

struct ChatView: View {
    @EnvironmentObject private var store: ChatStore
    @State private var draft: String = ""
    @FocusState private var composing: Bool

    var body: some View {
        ZStack {
            BloodBackground()
            VStack(spacing: 0) {
                if let current = store.current {
                    threadHeaderBar(current)
                }
                if let err = store.actionError {
                    HStack(spacing: 8) {
                        Text(err)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(Color(red: 1, green: 0.75, blue: 0.75))
                        Spacer()
                        Button {
                            store.actionError = nil
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(Theme.dim)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Theme.oxblood.opacity(0.65))
                    .overlay(HairlineRule(), alignment: .bottom)
                }
                if let banner = store.banner {
                    BannerView(text: banner)
                }
                log
                composer
            }
        }
        .background(Theme.bg)
    }

    private func threadHeaderBar(_ thread: ChatThread) -> some View {
        HStack(spacing: 8) {
            Text(thread.isAntigravity ? "🪐 ANTIGRAVITY" : "⚡ DEEPAI")
                .font(.system(size: 10, weight: .heavy, design: .monospaced))
                .foregroundStyle(thread.isAntigravity ? Theme.agy : Theme.red)
            if let src = thread.sourceName {
                Text("· \(src.uppercased())")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(Theme.dim)
            }
            Spacer()
            Text("\(store.events.count) loaded")
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(Theme.dim)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(Theme.panel.opacity(0.85))
        .overlay(HairlineRule(), alignment: .bottom)
    }

    private var log: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(store.events) { event in
                        EventRow(event: event)
                            .id(event.seq)
                        HairlineRule()
                    }
                    Color.clear.frame(height: 8).id("bottom")
                }
                .padding(.horizontal, 12)
            }
            .onChange(of: store.events.last?.seq) { _ in
                withAnimation(.easeOut(duration: 0.18)) { proxy.scrollTo("bottom", anchor: .bottom) }
            }
        }
    }

    private var composer: some View {
        let isAgy = store.current?.isAntigravity ?? false
        return VStack(spacing: 0) {
            HairlineRule()
            HStack(alignment: .bottom, spacing: 8) {
                TextField(isAgy ? "message Antigravity…" : "message DeepAI…", text: $draft, axis: .vertical)
                    .lineLimit(1...5)
                    .font(.system(size: 14, design: .monospaced))
                    .foregroundStyle(Theme.ink)
                    .padding(10)
                    .background(Theme.panel)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.line, lineWidth: 1))
                    .focused($composing)

                Button {
                    let text = draft
                    draft = ""
                    composing = false
                    Task { await store.send(text) }
                } label: {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(Color.black)
                        .padding(11)
                        .background(isAgy ? Theme.agy : Theme.red)
                        .clipShape(Circle())
                }
                .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                if !isAgy {
                    Button {
                        Task { await store.compact() }
                    } label: {
                        Text("cmp")
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .foregroundStyle(Theme.ink)
                            .padding(10)
                            .background(Theme.oxblood)
                            .clipShape(Circle())
                    }
                    .accessibilityLabel("Compact context")
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(Theme.panel)
        }
    }
}

struct EventRow: View {
    let event: ChatEvent
    @State private var showThinking = false
    @State private var showTools = false
    @State private var expandedPayload = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: Theme.typeIcon(event.kind))
                    .font(.system(size: 9))
                    .foregroundStyle(Theme.tint(event.kind).opacity(0.85))
                Text(Self.clock(event.at))
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(Theme.dim)
                Text(event.type)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(Theme.dim.opacity(0.8))
                    .lineLimit(1)
                if event.streaming {
                    Text("streaming…")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(Theme.warn)
                }
                Spacer(minLength: 0)
            }

            if let thinking = event.thinking {
                Button(showThinking ? "▾ hide thinking" : "▸ thinking") {
                    showThinking.toggle()
                }
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundStyle(Theme.agy)

                if showThinking {
                    Text(thinking)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Theme.dim)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Theme.panel, in: RoundedRectangle(cornerRadius: 7))
                }
            }

            if !event.body.isEmpty {
                Text(event.body)
                    .font(.system(size: 13, design: .monospaced))
                    .foregroundStyle(Theme.tint(event.kind))
                    .textSelection(.enabled)
            }

            let tools = event.toolsList
            if !tools.isEmpty {
                Button(showTools ? "▾ hide \(tools.count) tool(s)" : "▸ \(tools.count) tool call(s)") {
                    showTools.toggle()
                }
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundStyle(Color(red: 0.624, green: 0.831, blue: 1.0))

                if showTools {
                    Text(tools.joined(separator: "\n"))
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(Color(red: 0.624, green: 0.831, blue: 1.0))
                        .padding(7)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Theme.panel, in: RoundedRectangle(cornerRadius: 6))
                }
            }

            if let detail = event.detail {
                Button(expandedPayload ? "hide payload" : "payload") { expandedPayload.toggle() }
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(Theme.dim)
                if expandedPayload {
                    Text(detail)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(Theme.dim)
                        .padding(6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Theme.panel)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                }
            }
        }
        .padding(.vertical, 6)
    }

    static func clock(_ iso: String) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let date = f.date(from: iso) ?? ISO8601DateFormatter().date(from: iso) ?? Date()
        let out = DateFormatter()
        out.dateFormat = "HH:mm:ss"
        return out.string(from: date)
    }
}

struct BannerView: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 11, design: .monospaced))
            .foregroundStyle(Color(red: 1, green: 0.70, blue: 0.70))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Theme.oxblood.opacity(0.5))
            .overlay(HairlineRule(), alignment: .bottom)
    }
}
