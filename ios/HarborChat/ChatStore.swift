import Foundation
import SwiftUI

/// Polls the bridge, keeps the log, and survives being backgrounded by remembering
/// the last sequence it saw per thread (the same cursor idea as the web client).
@MainActor
final class ChatStore: ObservableObject {
    enum State { case live, idle, offline, sending }

    @Published private(set) var threads: [ChatThread] = []
    @Published private(set) var events: [ChatEvent] = []
    @Published private(set) var state: State = .idle
    @Published var currentThreadID: String?
    @Published var banner: String?

    /// where the bridge answers; resolved at launch from the candidates below
    @AppStorage("bridgeBase") var base: String = ""
    @AppStorage("kinds") var kinds: String = "msg"

    private var lastSeq: Int = 0
    private var pollTask: Task<Void, Never>?
    private let session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 8
        cfg.waitsForConnectivity = false
        return URLSession(configuration: cfg)
    }()

    var current: ChatThread? { threads.first { $0.id == currentThreadID } }

    /// Cheap to try in order: MagicDNS first (survives a changed tailnet IP), then the literal
    /// address, then the LAN address for when the phone is on the same wifi without Tailscale.
    static let candidates = [
        // literals first: BloodMesh hands the phone DNS 100.100.100.100 with search domain
        // mesh.internal, which is headscale's resolver, not a BloodMesh service - so names are
        // hit and miss. IPs always work when the route does.
        "http://100.64.0.3:8787",
        "http://192.168.1.10:8787",
        "http://desktop-81e1rf4.mesh.internal:8787",
    ]

    /// Pick the first base that answers /api/ping, so one dead route doesn't brick the app.
    func resolveBase() async {
        if !base.isEmpty, await pings(base) { return }
        for candidate in Self.candidates {
            if await pings(candidate) {
                base = candidate
                return
            }
        }
    }

    private func pings(_ candidate: String) async -> Bool {
        guard let url = URL(string: candidate + "/api/ping") else { return false }
        // the first request to a cold bridge can take a few seconds (db page-in), so give it
        // room and one retry rather than writing a machine off as asleep
        for attempt in 0..<2 {
            var req = URLRequest(url: url)
            req.timeoutInterval = 6
            if let (_, resp) = try? await session.data(for: req),
               let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) {
                return true
            }
            if attempt == 0 { try? await Task.sleep(nanoseconds: 400_000_000) }
        }
        return false
    }

    // MARK: lifecycle

    func bootstrap() async {
        await resolveBase()
        await loadThreads()
        if currentThreadID == nil { currentThreadID = threads.first?.id }
        lastSeq = Int(UserDefaults.standard.integer(forKey: "seq.\(currentThreadID ?? "-")"))
        startPolling()
    }

    func startPolling() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.poll()
                let delay: UInt64 = self?.state == .offline ? 6_000_000_000 : 1_500_000_000
                try? await Task.sleep(nanoseconds: delay)
            }
        }
    }

    func stopPolling() { pollTask?.cancel() }

    // MARK: data

    func loadThreads() async {
        do {
            let res: ThreadsResponse = try await get("/api/threads")
            threads = res.threads
            if state == .offline { state = .idle }
            banner = nil
        } catch {
            state = .offline
            banner = "bridge unreachable — showing cached log (\(error.localizedDescription))"
        }
    }

    func select(_ id: String) {
        guard id != currentThreadID else { return }
        currentThreadID = id
        lastSeq = Int(UserDefaults.standard.integer(forKey: "seq.\(id)"))
        events = []
        Task { await loadThreads(); await poll() }
    }

    func poll() async {
        guard let id = currentThreadID else { return }
        do {
            let res: EventsResponse = try await get("/api/threads/\(id)/events?after=\(lastSeq)&kinds=\(kinds)")
            if !res.events.isEmpty {
                merge(res.events)
                state = .live
            } else if state != .sending {
                state = .idle
            }
            banner = nil
        } catch {
            state = .offline
            banner = "offline — last seen \(lastSeq) (\(error.localizedDescription))"
            await resolveBase()
        }
    }

    private func merge(_ incoming: [ChatEvent]) {
        var bySeq = Dictionary(uniqueKeysWithValues: events.map { ($0.seq, $0) })
        for e in incoming { bySeq[e.seq] = e }
        let merged = bySeq.values.sorted { $0.seq < $1.seq }
        events = Array(merged.suffix(400))
        if let maxSeq = events.last?.seq {
            lastSeq = maxSeq
            UserDefaults.standard.set(maxSeq, forKey: "seq.\(currentThreadID ?? "-")")
        }
    }

    // MARK: actions

    func send(_ text: String) async {
        guard let id = currentThreadID, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        state = .sending
        do {
            let _: SendResult = try await post("/api/send", ["thread": id, "text": text])
            await poll()
        } catch {
            state = .offline
            banner = "send failed: \(error.localizedDescription)"
        }
    }

    func compact() async {
        guard let id = currentThreadID else { return }
        state = .sending
        do {
            let _: SendResult = try await post("/api/compact", ["thread": id])
            await poll()
        } catch {
            state = .offline
            banner = "compact failed: \(error.localizedDescription)"
        }
    }

    // MARK: http

    private func url(_ path: String) -> URL? {
        URL(string: base.trimmingCharacters(in: .whitespaces).appending(path))
    }

    private func get<T: Decodable>(_ path: String) async throws -> T {
        guard let url = url(path) else { throw URLError(.badURL) }
        let (data, resp) = try await session.data(from: url)
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        return try JSONDecoder().decode(T.self, from: data)
    }

    private func post<T: Decodable>(_ path: String, _ body: [String: String]) async throws -> T {
        guard let url = url(path) else { throw URLError(.badURL) }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONEncoder().encode(body)
        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        return try JSONDecoder().decode(T.self, from: data)
    }
}
