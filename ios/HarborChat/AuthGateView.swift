import SwiftUI
import UniformTypeIdentifiers

struct AuthGateView: View {
    @EnvironmentObject private var store: ChatStore
    @State private var setupPin: String = ""
    @State private var username: String = ""
    @State private var password: String = ""
    @State private var confirmPassword: String = ""
    @State private var showEndpointOverride = false
    @State private var localError: String?

    private var isSetup: Bool {
        store.authState == .needsSetup
    }

    var body: some View {
        ZStack {
            BloodBackground()
            ScrollView {
                VStack(spacing: 18) {
                    Spacer(minLength: 28)

                    VStack(spacing: 8) {
                        ZStack {
                            Circle()
                                .fill(Theme.oxblood.opacity(0.35))
                                .frame(width: 68, height: 68)
                                .overlay(Circle().stroke(Theme.red.opacity(0.6), lineWidth: 1.5))
                            Image(systemName: "lock.shield.fill")
                                .font(.system(size: 30, weight: .bold))
                                .foregroundStyle(Theme.red)
                        }

                        Text("HARBOR")
                            .font(.system(size: 26, weight: .black, design: .serif))
                            .tracking(2.0)
                            .foregroundStyle(Theme.ink)

                        Text("DeepAI Code · Google Antigravity")
                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                            .foregroundStyle(Theme.agy)
                    }

                    if store.authState == .checking {
                        VStack(spacing: 12) {
                            ProgressView().tint(Theme.red)
                            Text("Connecting to Harbor Hub…")
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundStyle(Theme.dim)
                        }
                        .padding(.vertical, 36)
                    } else {
                        VStack(alignment: .leading, spacing: 12) {
                            Text(isSetup ? "Create Owner Login" : "Owner Sign In")
                                .font(.system(size: 17, weight: .bold, design: .serif))
                                .foregroundStyle(Theme.ink)

                            Text(
                                isSetup
                                    ? "Enter your one-time 6-digit Setup Code to lock Harbor exclusively to your chosen username and password."
                                    : "Sign in to access your private DeepAI Code and Antigravity sessions."
                            )
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(Theme.dim)

                            if let err = localError ?? store.authError {
                                Text(err)
                                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(Theme.err)
                                    .padding(9)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(Theme.oxblood.opacity(0.45), in: RoundedRectangle(cornerRadius: 8))
                            }

                            if isSetup {
                                fieldLabel("6-DIGIT SETUP CODE")
                                TextField("000000", text: $setupPin)
                                    .keyboardType(.numberPad)
                                    .font(.system(size: 15, weight: .bold, design: .monospaced))
                                    .padding(11)
                                    .background(Theme.bg, in: RoundedRectangle(cornerRadius: 9))
                                    .overlay(RoundedRectangle(cornerRadius: 9).stroke(Theme.line, lineWidth: 1))
                                    .foregroundStyle(Theme.ink)
                            }

                            fieldLabel("USERNAME")
                            TextField("ross", text: $username)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .textContentType(.username)
                                .font(.system(size: 14, design: .monospaced))
                                .padding(11)
                                .background(Theme.bg, in: RoundedRectangle(cornerRadius: 9))
                                .overlay(RoundedRectangle(cornerRadius: 9).stroke(Theme.line, lineWidth: 1))
                                .foregroundStyle(Theme.ink)

                            fieldLabel("PASSWORD")
                            SecureField("••••••••", text: $password)
                                .textContentType(isSetup ? .newPassword : .password)
                                .font(.system(size: 14, design: .monospaced))
                                .padding(11)
                                .background(Theme.bg, in: RoundedRectangle(cornerRadius: 9))
                                .overlay(RoundedRectangle(cornerRadius: 9).stroke(Theme.line, lineWidth: 1))
                                .foregroundStyle(Theme.ink)

                            if isSetup {
                                fieldLabel("CONFIRM PASSWORD")
                                SecureField("••••••••", text: $confirmPassword)
                                    .textContentType(.newPassword)
                                    .font(.system(size: 14, design: .monospaced))
                                    .padding(11)
                                    .background(Theme.bg, in: RoundedRectangle(cornerRadius: 9))
                                    .overlay(RoundedRectangle(cornerRadius: 9).stroke(Theme.line, lineWidth: 1))
                                    .foregroundStyle(Theme.ink)
                            }

                            Button {
                                submit()
                            } label: {
                                HStack {
                                    if store.isSubmittingAuth {
                                        ProgressView().tint(.black)
                                    }
                                    Text(isSetup ? "Create Login & Unlock" : "Unlock Harbor")
                                        .font(.system(size: 14, weight: .bold, design: .monospaced))
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(Theme.red, in: RoundedRectangle(cornerRadius: 10))
                                .foregroundStyle(Color.black)
                            }
                            .disabled(store.isSubmittingAuth)
                            .padding(.top, 4)
                        }
                        .padding(18)
                        .background(Theme.panel, in: RoundedRectangle(cornerRadius: 16))
                        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Theme.line, lineWidth: 1))

                        DisclosureGroup("Bridge Endpoint", isExpanded: $showEndpointOverride) {
                            VStack(alignment: .leading, spacing: 8) {
                                TextField("https://navidrome.nas-server.co.uk/harbor", text: $store.base)
                                    .keyboardType(.URL)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                    .font(.system(size: 12, design: .monospaced))
                                    .padding(9)
                                    .background(Theme.bg, in: RoundedRectangle(cornerRadius: 8))
                                    .foregroundStyle(Theme.ink)

                                HStack {
                                    Button("Auto-Detect Hub") {
                                        store.base = ""
                                        Task { await store.bootstrap() }
                                    }
                                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                                    .foregroundStyle(Theme.agy)
                                    Spacer()
                                    Button("Reconnect") {
                                        Task { await store.bootstrap() }
                                    }
                                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                                    .foregroundStyle(Theme.red)
                                }
                            }
                            .padding(.top, 8)
                        }
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Theme.dim)
                        .padding(14)
                        .background(Theme.panel.opacity(0.8), in: RoundedRectangle(cornerRadius: 12))
                    }
                }
                .padding(.horizontal, 18)
            }
        }
        .onAppear {
            if username.isEmpty { username = store.savedUsername }
        }
    }

    private func fieldLabel(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .bold, design: .monospaced))
            .foregroundStyle(Theme.dim)
    }

    private func submit() {
        localError = nil
        let cleanUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanUser.isEmpty, !password.isEmpty else {
            localError = "Enter both username and password."
            return
        }
        if isSetup {
            guard password == confirmPassword else {
                localError = "Passwords do not match."
                return
            }
            guard password.count >= 6 else {
                localError = "Password must be at least 6 characters."
                return
            }
            Task { await store.setupAccount(pin: setupPin, username: cleanUser, password: password) }
        } else {
            Task { await store.login(username: cleanUser, password: password) }
        }
    }
}

struct AccountSettingsSheet: View {
    @EnvironmentObject private var store: ChatStore
    @Environment(\.dismiss) private var dismiss
    @State private var currentPassword = ""
    @State private var newUsername = ""
    @State private var newPassword = ""
    @State private var feedback: String?
    @State private var isError = false
    @State private var pushFeedback: String?
    @State private var showProfilePicker = false

    var body: some View {
        NavigationStack {
            ZStack {
                BloodBackground()
                Form {
                    Section("Session & Bridge Status") {
                        HStack {
                            Text("Signed In As")
                            Spacer()
                            Text(store.currentUsername)
                                .font(.system(size: 13, weight: .bold, design: .monospaced))
                                .foregroundStyle(Theme.ok)
                        }
                        HStack {
                            Text("Desktop Bridge")
                            Spacer()
                            Text(store.desktopOnline ? "Online" : "Asleep (TrueNAS 24/7 Active)")
                                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                .foregroundStyle(store.desktopOnline ? Theme.ok : Theme.warn)
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Active Hub URL")
                                .font(.caption)
                                .foregroundStyle(Theme.dim)
                            TextField("https://navidrome.nas-server.co.uk/harbor", text: $store.base)
                                .keyboardType(.URL)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .font(.system(size: 12, design: .monospaced))
                        }
                        Picker("Event Log Detail", selection: $store.kinds) {
                            Text("Messages & Tools").tag("msg")
                            Text("All Raw Events").tag("all")
                        }
                    }

                    Section {
                        Toggle("Agent Reply Push Alerts", isOn: $store.pushEnabled)

                        VStack(alignment: .leading, spacing: 4) {
                            Text("APNs Status (Team G42YL9QS8W)")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Theme.dim)
                            Text(store.apnsStatusText)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(store.apnsTokenHex.isEmpty ? Theme.warn : Theme.ok)
                        }

                        Button {
                            Task {
                                pushFeedback = "Sending test push…"
                                pushFeedback = await store.sendTestPush()
                            }
                        } label: {
                            Label("Send Test Push Notification", systemImage: "bell.badge.fill")
                                .foregroundStyle(Theme.agy)
                        }

                        Button {
                            showProfilePicker = true
                        } label: {
                            Label("Import com.harbor.chat.mobileprovision", systemImage: "doc.badge.plus")
                                .foregroundStyle(Theme.red)
                        }

                        if let pushFeedback {
                            Text(pushFeedback)
                                .font(.caption)
                                .foregroundStyle(Theme.ink)
                        }
                    } header: {
                        Text("Apple Push Notifications (APNs)")
                    } footer: {
                        Text("TrueNAS already holds your Apple APNs key (HF7B387X74). If APNs awaits an explicit profile, create App ID 'com.harbor.chat' with Push Notifications on developer.apple.com, generate an iOS Development profile, and import it here (or drop it into DuoSync) — Stark Store will re-sign Harbor automatically.")
                    }

                    Section("Change Username or Password") {
                        SecureField("Current Password", text: $currentPassword)
                        TextField("New Username", text: $newUsername)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        SecureField("New Password (6+ chars)", text: $newPassword)

                        Button("Update Harbor Credentials") {
                            Task {
                                let err = await store.changePassword(
                                    currentPassword: currentPassword,
                                    newUsername: newUsername.isEmpty ? store.currentUsername : newUsername,
                                    newPassword: newPassword
                                )
                                if let err {
                                    isError = true
                                    feedback = err
                                } else {
                                    isError = false
                                    feedback = "Credentials updated & rotated across all devices."
                                    currentPassword = ""
                                    newPassword = ""
                                }
                            }
                        }
                        .foregroundStyle(Theme.agy)

                        if let feedback {
                            Text(feedback)
                                .font(.caption)
                                .foregroundStyle(isError ? Theme.err : Theme.ok)
                        }
                    }

                    Section {
                        Button(role: .destructive) {
                            dismiss()
                            store.logout()
                        } label: {
                            Label("Sign Out of Harbor", systemImage: "rectangle.portrait.and.arrow.right")
                        }
                    }
                }
                .scrollContentBackground(.hidden)
            }
            .navigationTitle("Account & Security")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .foregroundStyle(Theme.red)
                }
            }
            .onAppear {
                newUsername = store.currentUsername
                Task { await store.refreshPushStatus() }
            }
            .fileImporter(
                isPresented: $showProfilePicker,
                allowedContentTypes: [.data, .item],
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    guard let url = urls.first else { return }
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    if let data = try? Data(contentsOf: url) {
                        Task {
                            pushFeedback = "Uploading profile & re-signing Harbor…"
                            pushFeedback = await store.uploadProvisioningProfile(data)
                        }
                    } else {
                        pushFeedback = "Could not read selected .mobileprovision file."
                    }
                case .failure(let err):
                    pushFeedback = err.localizedDescription
                }
            }
        }
    }
}
