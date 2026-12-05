import Foundation
import Security
import SwiftUI
import UIKit
import UserNotifications

enum HarborKeychain {
    private static let service = "com.harbor.chat.auth.v2"
    private static let account = "bearerToken"
    private static let fallbackKey = "harbor.fallbackToken.v2"

    static func loadToken() -> String {
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var ref: CFTypeRef?
        if SecItemCopyMatching(q as CFDictionary, &ref) == errSecSuccess,
           let data = ref as? Data,
           let s = String(data: data, encoding: .utf8), !s.isEmpty {
            return s
        }
        return UserDefaults.standard.string(forKey: fallbackKey) ?? ""
    }

    static func saveToken(_ token: String) {
        UserDefaults.standard.set(token, forKey: fallbackKey)
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(q as CFDictionary)
        guard !token.isEmpty, let data = token.data(using: .utf8) else { return }
        var add = q
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
    }

    static func clear() {
        UserDefaults.standard.removeObject(forKey: fallbackKey)
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(q as CFDictionary)
    }
}

@MainActor
final class ChatStore: ObservableObject {
    static weak var shared: ChatStore?

    enum State { case live, idle, offline, sending }
    enum AuthState: Equatable {
        case checking
        case needsSetup
        case needsLogin
        case authenticated(String)
    }

    @Published private(set) var threads: [ChatThread] = []
    @Published private(set) var events: [ChatEvent] = []
    @Published private(set) var state: State = .idle
    @Published private(set) var authState: AuthState = .checking
    @Published var authError: String?
    @Published var isSubmittingAuth = false
    @Published var desktopOnline: Bool = true
    @Published var currentThreadID: String?
    @Published var engineFilter: EngineFilter = .all
    @Published var banner: String?
    @Published var actionError: String?

    @AppStorage("harborPushEnabled") var pushEnabled: Bool = true {
        didSet { Task { await syncPushRegistration() } }
    }
    @Published var apnsTokenHex: String = UserDefaults.standard.string(forKey: "harbor.apnsTokenHex") ?? ""
    @Published var apnsStatusText: String = "Requesting Apple Push token…"
    @Published var serverHasPushProfile: Bool = false

    init() {
        Self.shared = self
    }

    @AppStorage("harborBaseV2") var base: String = ""
    @AppStorage("harborUsername") var savedUsername: String = ""
    @AppStorage("kinds") var kinds: String = "msg"

    private var authToken: String = HarborKeychain.loadToken()
    private var lastSeq: Int = 0
    private var pollTask: Task<Void, Never>?
    private var isPolling: Bool = false
    private var consecutiveFailures: Int = 0
    private let uploadCache = NSCache<NSString, NSData>()

    private let session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 45
        cfg.timeoutIntervalForResource = 90
        cfg.waitsForConnectivity = false
        return URLSession(configuration: cfg)
    }()

    var isAuthenticated: Bool {
        if case .authenticated = authState { return true }
        return false
    }

    var currentUsername: String {
        if case .authenticated(let u) = authState { return u }
        return savedUsername
    }

    var current: ChatThread? { threads.first { $0.id == currentThreadID } }

    var filteredThreads: [ChatThread] {
        switch engineFilter {
        case .all:
            return threads
        case .antigravity:
            return threads.filter { $0.isAntigravity }
        case .deepai:
            return threads.filter { !$0.isAntigravity }
        }
    }

    static let candidates = [
        "https://navidrome.nas-server.co.uk/harbor",
        "https://hs.nas-server.co.uk/harbor",
        "http://100.64.0.4:18790",
        "http://100.64.0.3:8787",
        "http://192.168.1.10:8787",
    ]

    private static func isCancelled(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if let u = error as? URLError, u.code == .cancelled { return true }
        return false
    }

    // MARK: Discovery & Auth

    func resolveBase() async -> PingResponse? {
        let cleanSaved = base.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanSaved.isEmpty, let res = await probe(cleanSaved) {
            return res
        }
        for candidate in Self.candidates {
            if let res = await probe(candidate) {
                base = candidate
                return res
            }
        }
        return nil
    }

    private func probe(_ candidate: String) async -> PingResponse? {
        let trimmed = candidate.hasSuffix("/") ? String(candidate.dropLast()) : candidate
        guard let url = URL(string: trimmed + "/api/ping") else { return nil }
        for attempt in 0..<2 {
            var req = URLRequest(url: url)
            req.timeoutInterval = 7
            if !authToken.isEmpty {
                req.setValue("Bearer \(authToken)", forHTTPHeaderField: "Authorization")
            }
            if let (data, resp) = try? await session.data(for: req),
               let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
               let decoded = try? JSONDecoder().decode(PingResponse.self, from: data) {
                return decoded
            }
            if attempt == 0 { try? await Task.sleep(nanoseconds: 350_000_000) }
        }
        return nil
    }

    func bootstrap() async {
        authError = nil
        guard let ping = await resolveBase() else {
            state = .offline
            if !authToken.isEmpty {
                authState = .authenticated(savedUsername.isEmpty ? "ross" : savedUsername)
                banner = "Bridge unreachable — check internet or Wi-Fi connection."
                startPolling()
            } else {
                authState = .needsLogin
                authError = "Cannot reach Harbor Hub (https://navidrome.nas-server.co.uk/harbor)."
            }
            return
        }

        desktopOnline = ping.desktopOnline ?? true
        let authReq = ping.authRequired ?? true
        if !authReq {
            authState = .authenticated(savedUsername.isEmpty ? "Owner" : savedUsername)
            await enterAuthenticatedSession()
            return
        }

        if ping.setupRequired == true {
            authState = .needsSetup
            return
        }

        if ping.authenticated == true {
            let uname = (ping.username?.isEmpty == false) ? ping.username! : (savedUsername.isEmpty ? "Owner" : savedUsername)
            savedUsername = uname
            authState = .authenticated(uname)
            await enterAuthenticatedSession()
        } else {
            authState = .needsLogin
        }
    }

    private func enterAuthenticatedSession() async {
        consecutiveFailures = 0
        banner = nil
        requestPushNotifications()
        await refreshPushStatus()
        await syncPushRegistration()
        await loadThreads()
        if currentThreadID == nil || !threads.contains(where: { $0.id == currentThreadID }) {
            currentThreadID = threads.first?.id
        }
        lastSeq = 0
        events = []
        await poll()
        startPolling()
    }

    // MARK: Apple Push Notifications (APNs)

    func requestPushNotifications() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
            guard granted else {
                Task { @MainActor in
                    self.apnsStatusText = "Notifications disabled in iOS Settings."
                }
                return
            }
            DispatchQueue.main.async {
                UIApplication.shared.registerForRemoteNotifications()
            }
        }
    }

    func didRegisterAPNsToken(_ hex: String) {
        apnsTokenHex = hex
        UserDefaults.standard.set(hex, forKey: "harbor.apnsTokenHex")
        apnsStatusText = "APNs Token Active (\(hex.prefix(10))…)"
        Task { await syncPushRegistration() }
    }

    func didFailAPNsRegistration(_ errorMessage: String) {
        if errorMessage.localizedCaseInsensitiveContains("aps-environment") {
            apnsStatusText = serverHasPushProfile
                ? "Reinstall Harbor from Stark Store once to activate Push profile."
                : "Upload com.harbor.chat.mobileprovision below to enable APNs."
        } else {
            apnsStatusText = "APNs: \(errorMessage)"
        }
    }

    func refreshPushStatus() async {
        guard isAuthenticated else { return }
        if let st: PushStatusResponse = try? await get("/api/push/status") {
            serverHasPushProfile = (st.profileInstalled == true && st.apsEnvironment != nil)
            if !apnsTokenHex.isEmpty {
                apnsStatusText = "Connected · Team \(st.teamId ?? "G42YL9QS8W") (\(apnsTokenHex.prefix(8))…)"
            } else if serverHasPushProfile {
                apnsStatusText = "Push Profile Ready on Stark Store — reinstall Harbor once to bind token."
            } else {
                apnsStatusText = "APNs Key \(st.keyId ?? "HF7B387X74") Ready · Needs com.harbor.chat profile"
            }
        }
    }

    func syncPushRegistration() async {
        guard isAuthenticated, !apnsTokenHex.isEmpty else { return }
        _ = try? await post("/api/push/register", [
            "token": apnsTokenHex,
            "enabled": pushEnabled ? "true" : "false",
            "bundleId": Bundle.main.bundleIdentifier ?? "com.harbor.chat",
        ]) as SendResult
    }

    func sendTestPush() async -> String {
        do {
            let res: SendResult = try await post("/api/push/test", [
                "threadId": currentThreadID ?? "",
            ])
            if res.ok == true {
                return "Sent live Apple APNs push — check your Lock Screen / banner!"
            }
            return res.error ?? "APNs device token not registered yet."
        } catch {
            return "Push test failed: \(error.localizedDescription)"
        }
    }

    func uploadProvisioningProfile(_ data: Data) async -> String {
        do {
            let res: SendResult = try await post("/api/push/upload-profile", [
                "provBase64": data.base64EncodedString(),
            ])
            await refreshPushStatus()
            if res.ok == true {
                return res.message ?? "Installed Push profile & re-signed Harbor Chat on Stark Store!"
            }
            return res.error ?? "Profile upload rejected."
        } catch {
            return "Upload failed: \(error.localizedDescription)"
        }
    }

    func setupAccount(pin: String, username: String, password: String) async {
        authError = nil
        isSubmittingAuth = true
        defer { isSubmittingAuth = false }
        if base.isEmpty { _ = await resolveBase() }
        do {
            let res: AuthResult = try await postUnchecked("/api/auth/setup", [
                "setupPin": pin.trimmingCharacters(in: .whitespacesAndNewlines),
                "username": username.trimmingCharacters(in: .whitespacesAndNewlines),
                "password": password,
            ])
            guard res.ok == true, let tok = res.token, !tok.isEmpty else {
                authError = res.error ?? "Setup failed."
                return
            }
            authToken = tok
            HarborKeychain.saveToken(tok)
            let uname = res.username ?? username
            savedUsername = uname
            authState = .authenticated(uname)
            await enterAuthenticatedSession()
        } catch {
            authError = "Setup error: \(error.localizedDescription)"
        }
    }

    func login(username: String, password: String) async {
        authError = nil
        isSubmittingAuth = true
        defer { isSubmittingAuth = false }
        if base.isEmpty { _ = await resolveBase() }
        do {
            let res: AuthResult = try await postUnchecked("/api/auth/login", [
                "username": username.trimmingCharacters(in: .whitespacesAndNewlines),
                "password": password,
            ])
            if res.setupRequired == true {
                authState = .needsSetup
                authError = "Enter your 6-digit Setup Code to create your login first."
                return
            }
            guard res.ok == true, let tok = res.token, !tok.isEmpty else {
                authError = res.error ?? "Invalid username or password."
                return
            }
            authToken = tok
            HarborKeychain.saveToken(tok)
            let uname = res.username ?? username
            savedUsername = uname
            authState = .authenticated(uname)
            await enterAuthenticatedSession()
        } catch {
            authError = "Login error: \(error.localizedDescription)"
        }
    }

    func changePassword(currentPassword: String, newUsername: String, newPassword: String) async -> String? {
        do {
            let res: AuthResult = try await postUnchecked("/api/auth/change-password", [
                "currentPassword": currentPassword,
                "newUsername": newUsername.trimmingCharacters(in: .whitespacesAndNewlines),
                "newPassword": newPassword,
            ])
            guard res.ok == true, let tok = res.token, !tok.isEmpty else {
                return res.error ?? "Could not update password."
            }
            authToken = tok
            HarborKeychain.saveToken(tok)
            let uname = res.username ?? newUsername
            savedUsername = uname
            authState = .authenticated(uname)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func logout() {
        stopPolling()
        authToken = ""
        HarborKeychain.clear()
        threads = []
        events = []
        currentThreadID = nil
        authError = nil
        actionError = nil
        banner = nil
        authState = .needsLogin
    }

    // MARK: Polling & Threads

    func startPolling() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            var tick = 0
            while !Task.isCancelled {
                let delay: UInt64 = self?.state == .offline ? 4_500_000_000 : 2_000_000_000
                try? await Task.sleep(nanoseconds: delay)
                if Task.isCancelled { break }
                await self?.poll()
                tick += 1
                if tick % 4 == 0 {
                    await self?.loadThreads()
                }
            }
        }
    }

    func stopPolling() { pollTask?.cancel() }

    func loadThreads() async {
        guard isAuthenticated else { return }
        do {
            let res: ThreadsResponse = try await get("/api/threads")
            threads = res.threads
            if let desk = res.desktopOnline { desktopOnline = desk }
            consecutiveFailures = 0
            if state == .offline { state = .idle }
            banner = nil
        } catch AuthError.unauthorised {
            handleUnauthorised()
        } catch {
            if Self.isCancelled(error) { return }
            consecutiveFailures += 1
            if consecutiveFailures >= 3 {
                state = .offline
                banner = "Reconnecting to Harbor Hub…"
            }
        }
    }

    func select(_ id: String) {
        guard id != currentThreadID else { return }
        currentThreadID = id
        lastSeq = 0
        events = []
        actionError = nil
        Task { await poll() }
    }

    func poll() async {
        guard isAuthenticated, !isPolling, let id = currentThreadID else { return }
        isPolling = true
        defer { isPolling = false }

        let encoded = Self.encodeSegment(id)
        do {
            let res: EventsResponse = try await get("/api/threads/\(encoded)/events?after=\(lastSeq)&kinds=\(kinds)")
            guard id == currentThreadID else { return }
            consecutiveFailures = 0
            banner = nil
            if !res.events.isEmpty {
                merge(res.events)
                state = .live
            } else if state != .sending {
                state = .idle
            }
        } catch AuthError.unauthorised {
            handleUnauthorised()
        } catch {
            if Self.isCancelled(error) { return }
            consecutiveFailures += 1
            if consecutiveFailures >= 3 {
                state = .offline
                banner = "Connection interrupted — reconnecting…"
                _ = await resolveBase()
            }
        }
    }

    private func merge(_ incoming: [ChatEvent]) {
        var bySeq = Dictionary(uniqueKeysWithValues: events.map { ($0.seq, $0) })
        for e in incoming { bySeq[e.seq] = e }
        let merged = bySeq.values.sorted { $0.seq < $1.seq }
        events = Array(merged.suffix(400))
        if let maxSeq = events.last?.seq {
            lastSeq = maxSeq
        }
    }

    // MARK: Actions

    func loadAttachmentData(id: String) async -> Data? {
        guard !id.isEmpty else { return nil }
        if let cached = uploadCache.object(forKey: id as NSString) {
            return cached as Data
        }
        let encoded = Self.encodeSegment(id)
        guard let url = buildURL("/api/uploads/\(encoded)") else { return nil }
        for attempt in 0..<2 {
            var req = URLRequest(url: url)
            req.timeoutInterval = 30
            if !authToken.isEmpty {
                req.setValue("Bearer \(authToken)", forHTTPHeaderField: "Authorization")
            }
            if let (data, resp) = try? await session.data(for: req),
               let http = resp as? HTTPURLResponse,
               (200..<300).contains(http.statusCode),
               !data.isEmpty {
                uploadCache.setObject(data as NSData, forKey: id as NSString)
                return data
            }
            if attempt == 0 {
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
        }
        return nil
    }

    private func serializeAttachments(_ attachments: [PendingAttachment]) -> [[String: String]] {
        for att in attachments {
            uploadCache.setObject(att.data as NSData, forKey: att.id as NSString)
        }
        return attachments.map { att in
            [
                "id": att.id,
                "name": att.name,
                "mimeType": att.mimeType,
                "dataBase64": att.data.base64EncodedString(),
            ]
        }
    }

    func send(_ text: String, attachments: [PendingAttachment] = []) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let id = currentThreadID, (!trimmed.isEmpty || !attachments.isEmpty) else { return }
        actionError = nil
        state = .sending
        var payload: [String: Any] = [
            "thread": id,
            "text": trimmed,
        ]
        if !attachments.isEmpty {
            payload["attachments"] = serializeAttachments(attachments)
        }
        do {
            let res: SendResult = try await postAny("/api/send", payload)
            if res.ok == false {
                let errMsg = res.errors?.joined(separator: "; ") ?? res.error ?? "Send rejected"
                actionError = errMsg
                state = .idle
                return
            }
            if let redirectedId = res.threadId, !redirectedId.isEmpty, redirectedId != id {
                await loadThreads()
                select(redirectedId)
                return
            }
            try? await Task.sleep(nanoseconds: 400_000_000)
            state = .live
            await poll()
        } catch AuthError.unauthorised {
            handleUnauthorised()
        } catch {
            if Self.isCancelled(error) { return }
            state = .idle
            actionError = "Send failed: \(error.localizedDescription)"
        }
    }

    func compact() async {
        guard let id = currentThreadID else { return }
        actionError = nil
        state = .sending
        do {
            let res: SendResult = try await post("/api/compact", ["thread": id])
            if res.ok == false {
                actionError = res.errors?.joined(separator: "; ") ?? res.error ?? "Compact failed"
            }
            state = .idle
            await poll()
        } catch AuthError.unauthorised {
            handleUnauthorised()
        } catch {
            if Self.isCancelled(error) { return }
            state = .idle
            actionError = "Compact failed: \(error.localizedDescription)"
        }
    }

    func createNewChat(target: String, model: String, text: String, attachments: [PendingAttachment] = []) async -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !attachments.isEmpty else { return "Prompt or attachment required." }
        state = .sending
        var payload: [String: Any] = [
            "target": target,
            "model": model,
            "text": trimmed,
        ]
        if !attachments.isEmpty {
            payload["attachments"] = serializeAttachments(attachments)
        }
        do {
            let res: SendResult = try await postAny("/api/new", payload)
            if res.ok == false {
                state = .idle
                return res.errors?.joined(separator: "; ") ?? res.error ?? "Could not start chat."
            }
            try? await Task.sleep(nanoseconds: 450_000_000)
            await loadThreads()
            if let tid = res.threadId, !tid.isEmpty {
                select(tid)
            } else if let newest = threads.first {
                select(newest.id)
            }
            state = .live
            return nil
        } catch AuthError.unauthorised {
            handleUnauthorised()
            return "Session expired — please sign in again."
        } catch {
            state = .idle
            return error.localizedDescription
        }
    }

    // MARK: Transport (with 1-retry resilience on mobile handoff)

    private enum AuthError: Error { case unauthorised }

    private func handleUnauthorised() {
        stopPolling()
        authToken = ""
        HarborKeychain.clear()
        authState = .needsLogin
        authError = "Please sign in with your Harbor username and password."
    }

    private static func encodeSegment(_ raw: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return raw.addingPercentEncoding(withAllowedCharacters: allowed) ?? raw
    }

    private func buildURL(_ path: String) -> URL? {
        var b = base.trimmingCharacters(in: .whitespacesAndNewlines)
        while b.hasSuffix("/") { b.removeLast() }
        return URL(string: b + path)
    }

    private func get<T: Decodable>(_ path: String) async throws -> T {
        guard let url = buildURL(path) else { throw URLError(.badURL) }
        var lastError: Error = URLError(.badServerResponse)
        for attempt in 0..<2 {
            do {
                var req = URLRequest(url: url)
                if !authToken.isEmpty {
                    req.setValue("Bearer \(authToken)", forHTTPHeaderField: "Authorization")
                }
                let (data, resp) = try await session.data(for: req)
                guard let http = resp as? HTTPURLResponse else { throw URLError(.badServerResponse) }
                if http.statusCode == 401 { throw AuthError.unauthorised }
                guard (200..<300).contains(http.statusCode) else { throw URLError(.badServerResponse) }
                return try JSONDecoder().decode(T.self, from: data)
            } catch AuthError.unauthorised {
                throw AuthError.unauthorised
            } catch {
                if Self.isCancelled(error) { throw error }
                lastError = error
                if attempt == 0 {
                    try? await Task.sleep(nanoseconds: 250_000_000)
                }
            }
        }
        throw lastError
    }

    private func post<T: Decodable>(_ path: String, _ body: [String: String]) async throws -> T {
        guard let url = buildURL(path) else { throw URLError(.badURL) }
        var lastError: Error = URLError(.badServerResponse)
        for attempt in 0..<2 {
            do {
                var req = URLRequest(url: url)
                req.httpMethod = "POST"
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                if !authToken.isEmpty {
                    req.setValue("Bearer \(authToken)", forHTTPHeaderField: "Authorization")
                }
                req.httpBody = try JSONEncoder().encode(body)
                let (data, resp) = try await session.data(for: req)
                guard let http = resp as? HTTPURLResponse else { throw URLError(.badServerResponse) }
                if http.statusCode == 401 { throw AuthError.unauthorised }
                return try JSONDecoder().decode(T.self, from: data)
            } catch AuthError.unauthorised {
                throw AuthError.unauthorised
            } catch {
                if Self.isCancelled(error) { throw error }
                lastError = error
                if attempt == 0 {
                    try? await Task.sleep(nanoseconds: 300_000_000)
                }
            }
        }
        throw lastError
    }

    private func postAny<T: Decodable>(_ path: String, _ body: [String: Any]) async throws -> T {
        guard let url = buildURL(path) else { throw URLError(.badURL) }
        let jsonData = try JSONSerialization.data(withJSONObject: body, options: [])
        var lastError: Error = URLError(.badServerResponse)
        for attempt in 0..<2 {
            do {
                var req = URLRequest(url: url)
                req.httpMethod = "POST"
                req.timeoutInterval = 60
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                if !authToken.isEmpty {
                    req.setValue("Bearer \(authToken)", forHTTPHeaderField: "Authorization")
                }
                req.httpBody = jsonData
                let (data, resp) = try await session.data(for: req)
                guard let http = resp as? HTTPURLResponse else { throw URLError(.badServerResponse) }
                if http.statusCode == 401 { throw AuthError.unauthorised }
                return try JSONDecoder().decode(T.self, from: data)
            } catch AuthError.unauthorised {
                throw AuthError.unauthorised
            } catch {
                if Self.isCancelled(error) { throw error }
                lastError = error
                if attempt == 0 {
                    try? await Task.sleep(nanoseconds: 350_000_000)
                }
            }
        }
        throw lastError
    }

    private func postUnchecked<T: Decodable>(_ path: String, _ body: [String: String]) async throws -> T {
        guard let url = buildURL(path) else { throw URLError(.badURL) }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !authToken.isEmpty {
            req.setValue("Bearer \(authToken)", forHTTPHeaderField: "Authorization")
        }
        req.httpBody = try JSONEncoder().encode(body)
        let (data, _) = try await session.data(for: req)
        return try JSONDecoder().decode(T.self, from: data)
    }
}
