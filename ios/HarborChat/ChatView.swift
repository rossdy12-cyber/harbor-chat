import SwiftUI

struct ChatView: View {
    @EnvironmentObject private var store: ChatStore
    @State private var draft: String = ""
    @State private var showAll = false
    @FocusState private var composing: Bool

    var body: some View {
        ZStack {
            BloodBackground()
            VStack(spacing: 0) {
                if let banner = store.banner {
                    BannerView(text: banner)
                }
                log
                composer
            }
        }
        .background(Theme.bg)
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
            .onChange(of: store.events.last?.seq) { _, _ in
                withAnimation(.easeOut(duration: 0.18)) { proxy.scrollTo("bottom", anchor: .bottom) }
            }
        }
    }

    private var composer: some View {
        VStack(spacing: 0) {
            HairlineRule()
            HStack(alignment: .bottom, spacing: 8) {
                TextField("message…", text: $draft, axis: .vertical)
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
                        .background(Theme.red)
                        .clipShape(Circle())
                }
                .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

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
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(Theme.panel)
        }
    }
}

struct EventRow: View {
    let event: ChatEvent
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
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
            if !event.body.isEmpty {
                Text(event.body)
                    .font(.system(size: 13, design: .monospaced))
                    .foregroundStyle(Theme.tint(event.kind))
                    .textSelection(.enabled)
            }
            if let detail = event.detail {
                Button(expanded ? "hide payload" : "payload") { expanded.toggle() }
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(Theme.dim)
                if expanded {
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
