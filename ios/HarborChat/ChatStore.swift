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

    /// where the bridge listens; set in Settings if the tailnet address changes
    @AppStorage("bridgeBase") var base: String = "http://100.64.0.3:8787"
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

    // MARK: lifecycle

    func bootstrap() async {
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
