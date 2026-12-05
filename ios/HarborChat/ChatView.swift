import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct ChatView: View {
    @EnvironmentObject private var store: ChatStore
    @State private var draft: String = ""
    @State private var pendingAttachments: [PendingAttachment] = []
    @State private var showPhotoPicker = false
    @State private var pickedPhotos: [PhotosPickerItem] = []
    @State private var showCamera = false
    @State private var showFileImporter = false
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
            switch result {
            case .success(let urls):
                let loaded = AttachmentHelper.fromFileURLs(urls)
                if loaded.isEmpty && !urls.isEmpty {
                    store.actionError = "Could not read file (max 35 MB per attachment)."
                } else {
                    pendingAttachments.append(contentsOf: loaded)
                }
            case .failure(let err):
                store.actionError = err.localizedDescription
            }
        }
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
        let canSend = !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !pendingAttachments.isEmpty
        return VStack(spacing: 0) {
            if !pendingAttachments.isEmpty {
                HairlineRule()
                PendingAttachmentStripView(attachments: $pendingAttachments)
            }
            HairlineRule()
            HStack(alignment: .bottom, spacing: 8) {
                Menu {
                    Button {
                        showPhotoPicker = true
                    } label: {
                        Label("Photo Library", systemImage: "photo.on.rectangle")
                    }
                    if UIImagePickerController.isSourceTypeAvailable(.camera) {
                        Button {
                            showCamera = true
                        } label: {
                            Label("Take Photo", systemImage: "camera")
                        }
                    }
                    Button {
                        showFileImporter = true
                    } label: {
                        Label("Choose File", systemImage: "doc")
                    }
                } label: {
                    Image(systemName: "paperclip")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(isAgy ? Theme.agy : Theme.ink)
                        .padding(10)
                        .background(Theme.bg)
                        .clipShape(Circle())
                        .overlay(Circle().stroke(Theme.line, lineWidth: 1))
                }
                .accessibilityLabel("Attach photo or file")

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
                    let atts = pendingAttachments
                    draft = ""
                    pendingAttachments = []
                    composing = false
                    Task { await store.send(text, attachments: atts) }
                } label: {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(Color.black)
                        .padding(11)
                        .background((isAgy ? Theme.agy : Theme.red).opacity(canSend ? 1.0 : 0.45))
                        .clipShape(Circle())
                }
                .disabled(!canSend || store.state == .sending)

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

            let atts = event.attachments
            if !atts.isEmpty {
                EventAttachmentsView(attachments: atts)
                    .padding(.vertical, 2)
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

// MARK: - Attachment Pickers & Views

enum AttachmentHelper {
    static let maxBytes = 35 * 1024 * 1024

    static func fromUIImage(_ image: UIImage, name: String) -> PendingAttachment? {
        let maxDim: CGFloat = 2200
        let size = image.size
        let targetImage: UIImage
        if max(size.width, size.height) > maxDim && size.width > 0 && size.height > 0 {
            let ratio = maxDim / max(size.width, size.height)
            let newSize = CGSize(width: round(size.width * ratio), height: round(size.height * ratio))
            let fmt = UIGraphicsImageRendererFormat()
            fmt.scale = 1.0
            targetImage = UIGraphicsImageRenderer(size: newSize, format: fmt).image { _ in
                image.draw(in: CGRect(origin: .zero, size: newSize))
            }
        } else {
            targetImage = image
        }
        guard let data = targetImage.jpegData(compressionQuality: 0.82), !data.isEmpty, data.count <= maxBytes else {
            return nil
        }
        let cleanName = name.lowercased().hasSuffix(".jpg") || name.lowercased().hasSuffix(".jpeg")
            ? name
            : (URL(fileURLWithPath: name).deletingPathExtension().lastPathComponent + ".jpg")
        return PendingAttachment(name: cleanName, mimeType: "image/jpeg", data: data)
    }

    static func fromPickerItems(_ items: [PhotosPickerItem]) async -> [PendingAttachment] {
        var result: [PendingAttachment] = []
        for (idx, item) in items.enumerated() {
            guard let raw = try? await item.loadTransferable(type: Data.self), !raw.isEmpty else { continue }
            let baseName = "photo_\(Int(Date().timeIntervalSince1970))_\(idx + 1).jpg"
            if let img = UIImage(data: raw), let compressed = fromUIImage(img, name: baseName) {
                result.append(compressed)
            } else if raw.count <= maxBytes {
                let mime = item.supportedContentTypes.first?.preferredMIMEType ?? "image/jpeg"
                result.append(PendingAttachment(name: baseName, mimeType: mime, data: raw))
            }
        }
        return result
    }

    static func fromFileURLs(_ urls: [URL]) -> [PendingAttachment] {
        var out: [PendingAttachment] = []
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            guard let data = try? Data(contentsOf: url), !data.isEmpty, data.count <= maxBytes else { continue }
            let name = url.lastPathComponent.isEmpty ? "attachment" : url.lastPathComponent
            let ext = url.pathExtension
            let mime = UTType(filenameExtension: ext)?.preferredMIMEType ?? "application/octet-stream"
            if mime.hasPrefix("image/"), let img = UIImage(data: data), data.count > 1_800_000,
               let compressed = fromUIImage(img, name: name) {
                out.append(compressed)
            } else {
                out.append(PendingAttachment(name: name, mimeType: mime, data: data))
            }
        }
        return out
    }
}

struct PendingAttachmentStripView: View {
    @Binding var attachments: [PendingAttachment]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(attachments) { att in
                    HStack(spacing: 7) {
                        if att.isImage, let uiImg = UIImage(data: att.data) {
                            Image(uiImage: uiImg)
                                .resizable()
                                .scaledToFill()
                                .frame(width: 36, height: 36)
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                        } else {
                            Image(systemName: "doc.fill")
                                .font(.system(size: 15))
                                .foregroundStyle(Theme.agy)
                                .frame(width: 28, height: 36)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(att.name)
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                .foregroundStyle(Theme.ink)
                                .lineLimit(1)
                                .frame(maxWidth: 130, alignment: .leading)
                            Text(att.sizeLabel)
                                .font(.system(size: 9, design: .monospaced))
                                .foregroundStyle(Theme.dim)
                        }
                        Button {
                            attachments.removeAll { $0.id == att.id }
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 14))
                                .foregroundStyle(Theme.dim)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(Theme.bg)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.line, lineWidth: 1))
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
        }
        .background(Theme.panel)
    }
}

struct EventAttachmentsView: View {
    let attachments: [HarborAttachmentMeta]
    @State private var fullScreenImage: IdentifiableImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(attachments) { att in
                if att.isImage {
                    RemoteAttachmentImageView(meta: att) { img in
                        fullScreenImage = IdentifiableImage(image: img, title: att.name)
                    }
                } else {
                    HStack(spacing: 7) {
                        Image(systemName: "doc.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(Theme.agy)
                        Text(att.name)
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundStyle(Theme.ink)
                            .lineLimit(1)
                        if let sz = att.sizeLabel, !sz.isEmpty {
                            Text("· \(sz)")
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(Theme.dim)
                        }
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(Theme.panel)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.line, lineWidth: 1))
                }
            }
        }
        .sheet(item: $fullScreenImage) { item in
            NavigationStack {
                ZStack {
                    Color.black.ignoresSafeArea()
                    Image(uiImage: item.image)
                        .resizable()
                        .scaledToFit()
                        .padding(8)
                }
                .navigationTitle(item.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Done") { fullScreenImage = nil }
                            .foregroundStyle(Theme.red)
                    }
                }
            }
        }
    }
}

private struct IdentifiableImage: Identifiable {
    let id = UUID()
    let image: UIImage
    let title: String
}

private struct RemoteAttachmentImageView: View {
    @EnvironmentObject private var store: ChatStore
    let meta: HarborAttachmentMeta
    let onTap: (UIImage) -> Void
    @State private var loadedImage: UIImage?
    @State private var failed = false

    var body: some View {
        Group {
            if let img = loadedImage {
                Button {
                    onTap(img)
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Image(uiImage: img)
                            .resizable()
                            .scaledToFill()
                            .frame(maxWidth: 230, maxHeight: 190)
                            .clipped()
                            .clipShape(RoundedRectangle(cornerRadius: 9))
                            .overlay(RoundedRectangle(cornerRadius: 9).stroke(Theme.line, lineWidth: 1))
                        Text("🖼 \(meta.name)")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(Theme.dim)
                            .lineLimit(1)
                    }
                }
                .buttonStyle(.plain)
            } else if failed {
                HStack(spacing: 6) {
                    Image(systemName: "photo")
                        .foregroundStyle(Theme.dim)
                    Text(meta.name)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Theme.ink)
                }
                .padding(7)
                .background(Theme.panel, in: RoundedRectangle(cornerRadius: 7))
            } else {
                HStack(spacing: 8) {
                    ProgressView().scaleEffect(0.75).tint(Theme.agy)
                    Text(meta.name)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(Theme.dim)
                }
                .padding(8)
                .background(Theme.panel, in: RoundedRectangle(cornerRadius: 8))
            }
        }
        .task(id: meta.id) {
            if let data = await store.loadAttachmentData(id: meta.id),
               let img = UIImage(data: data) {
                loadedImage = img
            } else {
                failed = true
            }
        }
    }
}

struct CameraImagePicker: UIViewControllerRepresentable {
    let onCapture: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    final class Coordinator: NSObject, UINavigationControllerDelegate, UIImagePickerControllerDelegate {
        let parent: CameraImagePicker
        init(_ parent: CameraImagePicker) { self.parent = parent }

        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let image = info[.originalImage] as? UIImage {
                parent.onCapture(image)
            }
            parent.dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.dismiss()
        }
    }
}
