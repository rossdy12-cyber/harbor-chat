import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct ThreadListView: View {
    @EnvironmentObject private var store: ChatStore
    @Binding var isPresented: Bool
    @Binding var showNewChat: Bool
    @State private var filter = ""

    var body: some View {
        NavigationStack {
            ZStack {
                BloodBackground()
                VStack(spacing: 0) {
                    enginePickerBar
                    HairlineRule()
                    List {
                        ForEach(filtered) { thread in
                            Button {
                                store.select(thread.id)
                                isPresented = false
                            } label: {
                                row(thread)
                            }
                            .listRowBackground(
                                thread.id == store.currentThreadID
                                    ? Theme.oxblood.opacity(0.35)
                                    : Color.clear
                            )
                            .listRowSeparatorTint(Theme.line)
                        }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .searchable(text: $filter, prompt: "filter DeepAI & Antigravity chats")
                }
            }
            .navigationTitle("Conversations")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    HStack(spacing: 12) {
                        Button {
                            Task { await store.loadThreads() }
                        } label: {
                            Image(systemName: "arrow.clockwise").foregroundStyle(Theme.dim)
                        }
                        Button {
                            isPresented = false
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                                showNewChat = true
                            }
                        } label: {
                            Label("New", systemImage: "plus.circle.fill")
                                .font(.system(size: 13, weight: .bold, design: .monospaced))
                                .foregroundStyle(Theme.agy)
                        }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("done") { isPresented = false }
                        .foregroundStyle(Theme.red)
                }
            }
            .toolbarBackground(Theme.panel, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
        }
        .task { await store.loadThreads() }
    }

    private var enginePickerBar: some View {
        HStack(spacing: 8) {
            ForEach(EngineFilter.allCases) { mode in
                let active = store.engineFilter == mode
                Button {
                    store.engineFilter = mode
                } label: {
                    Text(mode == .antigravity ? "🪐 Antigravity" : (mode == .deepai ? "⚡ DeepAI" : "All"))
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .frame(maxWidth: .infinity)
                        .background(
                            active
                                ? (mode == .antigravity ? Theme.agy : Theme.red)
                                : Theme.bg,
                            in: Capsule()
                        )
                        .foregroundStyle(active ? Color.black : Theme.ink)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Theme.panel)
    }

    private var filtered: [ChatThread] {
        let pool = store.filteredThreads
        guard !filter.isEmpty else { return pool }
        let q = filter.lowercased()
        return pool.filter {
            $0.title.lowercased().contains(q)
                || ($0.preview ?? "").lowercased().contains(q)
                || ($0.sourceName ?? "").lowercased().contains(q)
        }
    }

    private func row(_ thread: ChatThread) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(thread.title)
                .font(.system(size: 14, weight: .medium, design: .serif))
                .foregroundStyle(Theme.ink)
                .lineLimit(2)

            HStack(spacing: 7) {
                Text(thread.isAntigravity ? "🪐 ANTIGRAVITY" : "⚡ DEEPAI")
                    .font(.system(size: 9, weight: .heavy, design: .monospaced))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        (thread.isAntigravity ? Theme.agy : Theme.red).opacity(0.18),
                        in: Capsule()
                    )
                    .foregroundStyle(thread.isAntigravity ? Theme.agy : Theme.red)

                if let src = thread.sourceName {
                    Text(src.uppercased())
                        .foregroundStyle(Theme.ink.opacity(0.75))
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
                    .foregroundStyle(Theme.dim.opacity(0.85))
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 4)
    }
}

struct NewChatSheet: View {
    @EnvironmentObject private var store: ChatStore
    @Environment(\.dismiss) private var dismiss
    @State private var target: String = "desktop-antigravity"
    @State private var model: String = "pro"
    @State private var prompt: String = ""
    @State private var pendingAttachments: [PendingAttachment] = []
    @State private var showPhotoPicker = false
    @State private var pickedPhotos: [PhotosPickerItem] = []
    @State private var showCamera = false
    @State private var showFileImporter = false
    @State private var errorText: String?
    @State private var isCreating = false

    private var canStart: Bool {
        !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !pendingAttachments.isEmpty
    }

    var body: some View {
        NavigationStack {
            ZStack {
                BloodBackground()
                Form {
                    Section("Choose Agent Engine") {
                        Picker("Engine", selection: $target) {
                            Text("🪐 Antigravity · Desktop PC").tag("desktop-antigravity")
                            Text("🪐 Antigravity · TrueNAS 24/7 Ops").tag("truenas-antigravity")
                            Text("⚡ DeepAI · TrueNAS 24/7 Agent").tag("truenas-deepai")
                        }
                        .pickerStyle(.inline)
                        .labelsHidden()
                    }

                    if target == "desktop-antigravity" {
                        Section("Antigravity Model") {
                            Picker("Model", selection: $model) {
                                Text("Pro (Complex Coding & Reasoning)").tag("pro")
                                Text("Flash (Fast Tasks)").tag("flash")
                            }
                            .pickerStyle(.segmented)
                        }
                    }

                    Section("Opening Prompt") {
                        TextField("Ask Antigravity or DeepAI to build, debug, or inspect…", text: $prompt, axis: .vertical)
                            .lineLimit(4...10)
                            .font(.system(size: 13, design: .monospaced))
                    }

                    Section("Attachments (Optional)") {
                        HStack(spacing: 12) {
                            Button {
                                showPhotoPicker = true
                            } label: {
                                Label("Photos", systemImage: "photo.on.rectangle")
                                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                            }
                            .buttonStyle(.bordered)
                            .tint(Theme.agy)

                            if UIImagePickerController.isSourceTypeAvailable(.camera) {
                                Button {
                                    showCamera = true
                                } label: {
                                    Label("Camera", systemImage: "camera")
                                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                }
                                .buttonStyle(.bordered)
                                .tint(Theme.agy)
                            }

                            Button {
                                showFileImporter = true
                            } label: {
                                Label("Files", systemImage: "doc")
                                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                            }
                            .buttonStyle(.bordered)
                            .tint(Theme.red)
                        }
                        .padding(.vertical, 2)

                        ForEach(pendingAttachments) { att in
                            HStack(spacing: 8) {
                                if att.isImage, let uiImg = UIImage(data: att.data) {
                                    Image(uiImage: uiImg)
                                        .resizable()
                                        .scaledToFill()
                                        .frame(width: 34, height: 34)
                                        .clipShape(RoundedRectangle(cornerRadius: 6))
                                } else {
                                    Image(systemName: "doc.fill")
                                        .foregroundStyle(Theme.agy)
                                }
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(att.name)
                                        .font(.system(size: 12, design: .monospaced))
                                        .lineLimit(1)
                                    Text(att.sizeLabel)
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundStyle(Theme.dim)
                                }
                                Spacer()
                                Button {
                                    pendingAttachments.removeAll { $0.id == att.id }
                                } label: {
                                    Image(systemName: "trash")
                                        .foregroundStyle(Theme.err)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    if let errorText {
                        Section {
                            Text(errorText)
                                .font(.caption)
                                .foregroundStyle(Theme.err)
                        }
                    }
                }
                .scrollContentBackground(.hidden)
            }
            .navigationTitle("New Conversation")
            .navigationBarTitleDisplayMode(.inline)
            .photosPicker(
                isPresented: $showPhotoPicker,
                selection: $pickedPhotos,
                maxSelectionCount: 6,
                matching: .images
            )
            .onChange(of: pickedPhotos) { items in
                guard !items.isEmpty else { return }
                pickedPhotos = []
                Task {
                    let loaded = await AttachmentHelper.fromPickerItems(items)
                    pendingAttachments.append(contentsOf: loaded)
                }
            }
            .fullScreenCover(isPresented: $showCamera) {
                CameraImagePicker { image in
                    if let att = AttachmentHelper.fromUIImage(image, name: "camera_\(Int(Date().timeIntervalSince1970)).jpg") {
                        pendingAttachments.append(att)
                    }
                }
                .ignoresSafeArea()
            }
            .fileImporter(
                isPresented: $showFileImporter,
                allowedContentTypes: [.item],
                allowsMultipleSelection: true
            ) { result in
                if case .success(let urls) = result {
                    pendingAttachments.append(contentsOf: AttachmentHelper.fromFileURLs(urls))
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { dismiss() }
                        .foregroundStyle(Theme.dim)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        isCreating = true
                        errorText = nil
                        let atts = pendingAttachments
                        Task {
                            let err = await store.createNewChat(target: target, model: model, text: prompt, attachments: atts)
                            isCreating = false
                            if let err {
                                errorText = err
                            } else {
                                dismiss()
                            }
                        }
                    } label: {
                        if isCreating {
                            ProgressView().tint(Theme.agy)
                        } else {
                            Text("Start")
                                .fontWeight(.bold)
                                .foregroundStyle(Theme.red)
                        }
                    }
                    .disabled(isCreating || !canStart)
                }
            }
            .onAppear {
                if !store.desktopOnline {
                    target = "truenas-antigravity"
                }
            }
        }
    }
}
