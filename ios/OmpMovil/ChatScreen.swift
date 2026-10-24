import MarkdownUI
import PhotosUI
import SwiftUI

struct ChatScreen: View {
    let title: String
    @State private var model: ChatModel
    @State private var draft = ""
    @State private var picks: [PhotosPickerItem] = []
    @State private var images: [Data] = []
    @State private var showModels = false
    @Environment(\.scenePhase) private var phase

    init(api: API, sessionId: String, title: String) {
        self.title = title
        _model = State(initialValue: ChatModel(api: api, sessionId: sessionId))
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if model.hiddenCount > 0 {
                        Text("\(model.hiddenCount) mensajes anteriores no se muestran")
                            .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity)
                    }
                    ForEach(model.messages) { m in
                        MessageView(msg: m, tools: model.tools)
                    }
                    if model.busy {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("Trabajando…").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Color.clear.frame(height: 1).id("fondo")
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
            .defaultScrollAnchor(.bottom)
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: model.messages.count) { proxy.scrollTo("fondo", anchor: .bottom) }
            .onChange(of: model.messages.last?.blocks.last?.text.count) { proxy.scrollTo("fondo", anchor: .bottom) }
        }
        .safeAreaInset(edge: .bottom) { composer }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                VStack(spacing: 0) {
                    Text(title).font(.subheadline.bold()).lineLimit(1)
                    HStack(spacing: 4) {
                        if !model.connected { Image(systemName: "wifi.slash") }
                        Text(model.model.name)
                        if !model.thinking.isEmpty { Text("· \(model.thinking)") }
                    }
                    .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            ToolbarItem(placement: .topBarTrailing) { menu }
        }
        .sheet(isPresented: $showModels) { ModelPicker(model: model) }
        .sheet(item: Binding(get: { model.dialog.map(UIRequest.init) }, set: { if $0 == nil { model.dialog = nil } })) {
            DialogSheet(req: $0.json, model: model)
        }
        .alert("omp", isPresented: Binding(get: { model.notice != nil }, set: { if !$0 { model.notice = nil } })) {
            Button("OK") {}
        } message: {
            Text(model.notice ?? "")
        }
        .onAppear { model.start() }
        .onDisappear { model.stop() }
        .onChange(of: phase) {
            if phase == .active { model.stop(); model.start() }  // iOS corta el SSE en segundo plano
        }
        .onChange(of: picks) { Task { await loadPicks() } }
    }

    private var menu: some View {
        Menu {
            Button { showModels = true } label: { Label("Modelo: \(model.model.name)", systemImage: "cpu") }
            Menu {
                ForEach(thinkingLevels, id: \.self) { lvl in
                    Button { Task { await model.setThinking(lvl) } } label: {
                        if lvl == model.thinking { Label(lvl, systemImage: "checkmark") } else { Text(lvl) }
                    }
                }
            } label: { Label("Razonamiento", systemImage: "brain") }
            Button { Task { await model.compact() } } label: { Label("Compactar contexto", systemImage: "arrow.down.right.and.arrow.up.left") }
            Button { Task { await model.reload() } } label: { Label("Recargar", systemImage: "arrow.clockwise") }
            Button(role: .destructive) { Task { try? await model.api.close(model.sessionId) } } label: {
                Label("Cerrar omp en el servidor", systemImage: "power")
            }
        } label: { Image(systemName: "ellipsis.circle") }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(model.queued.enumerated()), id: \.offset) { _, q in
                Label(q, systemImage: "clock").font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            if !images.isEmpty {
                ScrollView(.horizontal) {
                    HStack {
                        ForEach(Array(images.enumerated()), id: \.offset) { i, data in
                            if let ui = UIImage(data: data) {
                                Image(uiImage: ui).resizable().scaledToFill().frame(width: 56, height: 56)
                                    .clipShape(RoundedRectangle(cornerRadius: 8))
                                    .overlay(alignment: .topTrailing) {
                                        Button { images.remove(at: i) } label: { Image(systemName: "xmark.circle.fill") }
                                            .foregroundStyle(.white, .black.opacity(0.6))
                                    }
                            }
                        }
                    }
                }
            }
            HStack(alignment: .bottom, spacing: 8) {
                PhotosPicker(selection: $picks, maxSelectionCount: 4, matching: .images) {
                    Image(systemName: "photo").font(.title3).padding(.bottom, 6)
                }
                TextField(model.busy ? "Corregir sobre la marcha…" : "Mensaje", text: $draft, axis: .vertical)
                    .lineLimit(1...6)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18))
                if model.busy && draft.isEmpty && images.isEmpty {
                    Button { Task { draft = await model.abort() } } label: {
                        Image(systemName: "stop.circle.fill").font(.title)
                    }
                    .tint(.red)
                } else {
                    Button(action: send) { Image(systemName: "arrow.up.circle.fill").font(.title) }
                        .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && images.isEmpty)
                }
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(.bar)
    }

    private func send() {
        let text = draft, imgs = images
        draft = ""
        images = []
        Task { await model.send(text, images: imgs) }
    }

    private func loadPicks() async {
        guard !picks.isEmpty else { return }
        for item in picks {
            if let data = try? await item.loadTransferable(type: Data.self), let jpg = shrink(data) { images.append(jpg) }
        }
        picks = []
    }

    /// JPEG de 1600 px como mucho: las fotos del iPhone pesan demasiado para mandarlas tal cual.
    private func shrink(_ data: Data) -> Data? {
        guard let img = UIImage(data: data) else { return nil }
        let scale = min(1, 1600 / max(img.size.width, img.size.height))
        let size = CGSize(width: img.size.width * scale, height: img.size.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in img.draw(in: CGRect(origin: .zero, size: size)) }
            .jpegData(compressionQuality: 0.8)
    }
}

struct UIRequest: Identifiable {
    let json: JSON
    var id: String { json["id"]?.stringValue ?? "" }
}

struct MessageView: View {
    let msg: Msg
    let tools: [String: ToolState]

    var body: some View {
        switch msg.role {
        case "user":
            HStack {
                Spacer(minLength: 40)
                VStack(alignment: .trailing, spacing: 6) {
                    ForEach(Array(msg.blocks.enumerated()), id: \.offset) { _, b in
                        if b.kind == .image { Base64Image(data: b.text) }
                        else if !b.text.isEmpty { Text(b.text).textSelection(.enabled) }
                    }
                }
                .padding(10)
                .background(Color.accentColor.opacity(0.18), in: RoundedRectangle(cornerRadius: 16))
            }
        case "assistant":
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(msg.blocks.enumerated()), id: \.offset) { _, b in
                    BlockView(block: b, tool: b.toolId.flatMap { tools[$0] })
                }
                if let e = msg.error {
                    Label(e, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.red)
                }
            }
        default:
            Text(msg.blocks.first?.text ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(6)
        }
    }
}

struct BlockView: View {
    let block: Block
    let tool: ToolState?

    var body: some View {
        switch block.kind {
        case .text:
            Markdown(block.text).textSelection(.enabled)
        case .thinking:
            if !block.text.isEmpty {
                DisclosureGroup {
                    Text(block.text).font(.footnote).foregroundStyle(.secondary).textSelection(.enabled)
                } label: {
                    Label("Razonamiento", systemImage: "brain").font(.footnote).foregroundStyle(.secondary)
                }
            }
        case .tool:
            ToolCard(block: block, state: tool)
        case .image:
            Base64Image(data: block.text)
        }
    }
}

struct ToolCard: View {
    let block: Block
    let state: ToolState?
    @State private var open = false

    private var summary: String? {
        block.intent ?? block.args?["command"]?.stringValue ?? block.args?["path"]?.stringValue ?? block.args?["pattern"]?.stringValue
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { open.toggle() } label: {
                HStack(spacing: 8) {
                    if state?.running == true {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: state?.isError == true ? "xmark.octagon" : "wrench.and.screwdriver")
                            .foregroundStyle(state?.isError == true ? Color.red : Color.secondary)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(block.name ?? "herramienta").font(.footnote.monospaced().bold())
                        if let summary { Text(summary).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
                    }
                    Spacer()
                    Image(systemName: open ? "chevron.up" : "chevron.down").font(.caption).foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if open {
                Text(String((block.args?.pretty ?? block.text).prefix(4000)))
                    .font(.caption.monospaced()).textSelection(.enabled)
                if let out = state?.output, !out.isEmpty {
                    Divider()
                    Text(String(out.prefix(8000))).font(.caption.monospaced()).textSelection(.enabled)
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
    }
}

struct Base64Image: View {
    let data: String

    var body: some View {
        if let d = Data(base64Encoded: data), let ui = UIImage(data: d) {
            Image(uiImage: ui).resizable().scaledToFit().frame(maxWidth: 220, maxHeight: 220)
                .clipShape(RoundedRectangle(cornerRadius: 10))
        } else {
            Label("Imagen", systemImage: "photo").font(.caption)
        }
    }
}
