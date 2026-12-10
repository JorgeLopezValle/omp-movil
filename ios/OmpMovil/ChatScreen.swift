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
    @State private var closing = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase

    init(api: API, sessionId: String, title: String) {
        self.title = title
        _model = State(initialValue: ChatModel(api: api, sessionId: sessionId))
    }

    init(api: API, host: LiveHost) {
        title = host.displayTitle
        _model = State(initialValue: ChatModel(api: api, host: host))
    }

    private var displayMessages: [Msg] {
        var result: [Msg] = []
        for message in model.messages {
            if message.role == "assistant", let last = result.last,
               last.role == "assistant", last.error == nil {
                result[result.count - 1].blocks.append(contentsOf: message.blocks)
                result[result.count - 1].error = message.error
            } else {
                result.append(message)
            }
        }
        return result
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 20) {
                    if model.hiddenCount > 0 {
                        Label("\(model.hiddenCount) mensajes anteriores no se muestran", systemImage: "arrow.up")
                            .font(.system(size: 13))
                            .foregroundStyle(Color.omp.texto2)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(Color.omp.superficie, in: Capsule())
                            .frame(maxWidth: .infinity)
                    }
                    ForEach(displayMessages) { m in
                        MessageView(msg: m, tools: model.tools)
                    }
                    if model.busy {
                        HStack(spacing: 8) {
                            HStack(spacing: 4) {
                                ForEach(0..<3) { index in
                                    Circle().fill(Color.omp.acento.opacity(1 - Double(index) * 0.3))
                                        .frame(width: 6, height: 6)
                                }
                            }
                            Text("Trabajando…").font(.system(size: 14)).foregroundStyle(Color.omp.texto2)
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("chat-working")
                    }
                    Color.clear.frame(height: 1).id("fondo")
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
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
                    Text(title).font(.callout.weight(.semibold)).lineLimit(1)
                    HStack(spacing: 4) {
                        if let machine = model.host?.machine { Text(machine) }
                        if model.host != nil && !model.model.name.isEmpty { Text("·") }
                        Text(model.model.name)
                        if !model.thinking.isEmpty { Text("· \(model.thinking)") }
                        if !model.connected {
                            Image(systemName: "wifi.slash")
                                .foregroundStyle(Color.omp.aviso)
                                .accessibilityLabel("Conexión perdida")
                        }
                    }
                    .font(.caption).foregroundStyle(Color.omp.texto2).lineLimit(1)
                }
            }
            ToolbarItem(placement: .topBarTrailing) { menu }
        }
        .ompScreen()
        .sheet(isPresented: $showModels) { ModelPicker(model: model).ompSheet() }
        .sheet(item: Binding(get: { model.dialog.map(UIRequest.init) }, set: { if $0 == nil { model.dialog = nil } })) {
            DialogSheet(req: $0.json, model: model).ompSheet()
        }
        .alert("omp", isPresented: Binding(get: { model.notice != nil }, set: { if !$0 { model.notice = nil } })) {
            Button("OK") {}
        } message: {
            Text(model.notice ?? "")
        }
        .onAppear { if !closing { model.start() } }
        .onDisappear { model.stop() }
        .onChange(of: phase) {
            if phase == .active && !closing { model.stop(); model.start() } // iOS corta el SSE en segundo plano
            if phase == .background { model.stop() }
        }
        .onChange(of: picks) { Task { await loadPicks() } }
    }

    private var menu: some View {
        Menu {
            if !model.isCollab {
                Section {
                    Button { showModels = true } label: {
                        Label("Modelo: \(model.model.name)", systemImage: "cpu")
                    }
                    .accessibilityIdentifier("chat-model")
                    Picker(selection: Binding(get: { model.thinking }, set: { level in
                        Task { await model.setThinking(level) }
                    })) {
                        ForEach(thinkingLevels, id: \.self) { Text($0).tag($0) }
                    } label: {
                        Label("Razonamiento", systemImage: "brain")
                    }
                    .pickerStyle(.menu)
                    .accessibilityIdentifier("chat-thinking")
                }
            }
            Section {
                if !model.isCollab {
                    Button { Task { await model.compact() } } label: {
                        Label("Compactar contexto", systemImage: "arrow.down.right.and.arrow.up.left")
                    }
                    .accessibilityIdentifier("chat-compact")
                }
                Button { Task { await model.reload() } } label: {
                    Label(model.isCollab ? "Volver a unirse" : "Recargar", systemImage: "arrow.clockwise")
                }
                .accessibilityIdentifier("chat-reload")
            }
            if !model.isCollab {
                Section {
                    Button(role: .destructive) { Task { await closeSession() } } label: {
                        Label("Cerrar omp en el servidor", systemImage: "power")
                    }
                    .disabled(closing)
                    .accessibilityIdentifier("chat-close-session")
                }
            }
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.system(size: 24))
                .foregroundStyle(Color.omp.acento)
        }
        .buttonStyle(.borderless)
        .accessibilityLabel("Opciones de la conversación")
        .accessibilityIdentifier("chat-menu")
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !model.queued.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    Text("EN COLA · \(model.queued.count)")
                        .font(.system(size: 11, weight: .semibold))
                        .tracking(0.4)
                        .foregroundStyle(Color.omp.texto3)
                        .padding(.top, 10)
                    ForEach(Array(model.queued.enumerated()), id: \.offset) { _, queued in
                        Label(queued, systemImage: "clock")
                            .font(.system(size: 14))
                            .foregroundStyle(Color.omp.texto2)
                            .lineLimit(1)
                            .frame(minHeight: 36, alignment: .leading)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.omp.superficie, in: RoundedRectangle(cornerRadius: 18))
                .accessibilityIdentifier("chat-queue")
            }
            if !images.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(Array(images.enumerated()), id: \.offset) { index, data in
                            if let image = UIImage(data: data) {
                                Image(uiImage: image).resizable().scaledToFill()
                                    .frame(width: 64, height: 64)
                                    .clipShape(RoundedRectangle(cornerRadius: 16))
                                    .accessibilityLabel("Foto adjunta \(index + 1)")
                                    .overlay(alignment: .topTrailing) {
                                        Button { images.remove(at: index) } label: {
                                            Image(systemName: "xmark")
                                                .font(.system(size: 10, weight: .bold))
                                                .foregroundStyle(.white)
                                                .frame(width: 24, height: 24)
                                                .background(.black, in: Circle())
                                                .overlay(Circle().strokeBorder(Color.omp.fondo, lineWidth: 2))
                                        }
                                        .frame(width: 44, height: 44)
                                        .accessibilityLabel("Quitar foto \(index + 1)")
                                        .accessibilityIdentifier("chat-remove-photo-\(index)")
                                    }
                            }
                        }
                    }
                    .padding(.top, 6)
                    .padding(.trailing, 6)
                }
                .padding(.leading, 48)
            }
            HStack(alignment: .bottom, spacing: 8) {
                PhotosPicker(selection: $picks, maxSelectionCount: 6, matching: .images) {
                    Image(systemName: "photo.on.rectangle")
                        .font(.system(size: 20))
                        .foregroundStyle(Color.omp.acentoTexto)
                        .frame(width: 40, height: 40)
                        .background(Color.omp.elevada, in: Circle())
                }
                .frame(minWidth: 44, minHeight: 44)
                .accessibilityLabel("Adjuntar fotos")
                .accessibilityIdentifier("chat-photos")
                HStack(alignment: .bottom, spacing: 6) {
                    TextField(model.busy ? "Corregir sobre la marcha…" : "Escribe a omp…", text: $draft, axis: .vertical)
                        .font(.callout)
                        .lineLimit(1...6)
                        .padding(.vertical, 9)
                        .accessibilityLabel("Mensaje")
                        .accessibilityIdentifier("chat-input")
                    Button {
                        if shouldStop {
                            Task { draft = await model.abort() }
                        } else {
                            send()
                        }
                    } label: {
                        Image(systemName: shouldStop ? "stop.fill" : "arrow.up")
                            .font(.system(size: shouldStop ? 12 : 15, weight: .bold))
                            .foregroundStyle(shouldStop ? Color.white : Color.omp.sobreAcento)
                            .frame(width: 30, height: 30)
                            .background(shouldStop ? Color.omp.parar : Color.omp.acento, in: Circle())
                    }
                    .frame(width: 44, height: 44)
                    .buttonStyle(.plain)
                    .disabled(!shouldStop && draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && images.isEmpty)
                    .opacity(!shouldStop && draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && images.isEmpty ? 0.45 : 1)
                    .padding(.vertical, 5)
                    .accessibilityLabel(shouldStop ? "Parar al agente" : "Enviar")
                    .accessibilityIdentifier(shouldStop ? "chat-stop" : "chat-send")
                }
                .padding(.leading, 14)
                .padding(.trailing, 5)
                .background(Color.omp.superficie, in: RoundedRectangle(cornerRadius: 20))
                .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(Color.omp.separador))
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(Color.omp.fondo.opacity(0.94))
        .overlay(alignment: .top) { Divider().overlay(Color.omp.separador) }
    }

    private var shouldStop: Bool { model.busy && draft.isEmpty && images.isEmpty }

    private func closeSession() async {
        guard !closing else { return }
        closing = true
        model.stop()
        do {
            try await model.api.close(model.sessionId)
            dismiss()
        } catch {
            closing = false
            model.notice = error.localizedDescription
            model.start()
        }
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
            do {
                guard let data = try await item.loadTransferable(type: Data.self), let jpg = shrink(data) else {
                    model.notice = "No se ha podido cargar una de las fotos."
                    continue
                }
                images.append(jpg)
            } catch {
                model.notice = error.localizedDescription
            }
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

    private var blockRuns: [Range<Int>] {
        var runs: [Range<Int>] = []
        var index = 0
        while index < msg.blocks.count {
            let start = index
            index += 1
            if msg.blocks[start].kind == .tool {
                while index < msg.blocks.count && msg.blocks[index].kind == .tool { index += 1 }
            }
            runs.append(start..<index)
        }
        return runs
    }

    var body: some View {
        switch msg.role {
        case "user":
            VStack(alignment: .trailing, spacing: 6) {
                ForEach(Array(msg.blocks.enumerated()), id: \.offset) { _, block in
                    if block.kind == .image { Base64Image(data: block.text) }
                }
                let texts = msg.blocks.filter { $0.kind != .image && !$0.text.isEmpty }
                if !texts.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(texts.enumerated()), id: \.offset) { _, block in
                            Text(block.text).textSelection(.enabled)
                        }
                    }
                    .font(.callout)
                    .foregroundStyle(Color.omp.texto)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(Color.omp.burbujaUsuario, in: UnevenRoundedRectangle(
                        topLeadingRadius: 22, bottomLeadingRadius: 22, bottomTrailingRadius: 6, topTrailingRadius: 22
                    ))
                }
            }
            .frame(maxWidth: 300, alignment: .trailing)
            .frame(maxWidth: .infinity, alignment: .trailing)
        case "assistant":
            VStack(alignment: .leading, spacing: 12) {
                ForEach(blockRuns, id: \.lowerBound) { run in
                    if msg.blocks[run.lowerBound].kind == .tool {
                        ToolGroupView(entries: run.map { index in
                            let block = msg.blocks[index]
                            return ToolEntry(id: block.toolId ?? "\(msg.id)-\(index)", block: block,
                                             state: block.toolId.flatMap { tools[$0] })
                        })
                    } else {
                        BlockView(block: msg.blocks[run.lowerBound], tool: nil)
                    }
                }
                if let error = msg.error {
                    Label(error, systemImage: error == "Interrumpido" ? "xmark" : "exclamationmark.circle")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.omp.error)
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(Color.omp.error.opacity(0.12), in: Capsule())
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        default:
            HStack(spacing: 10) {
                Rectangle().fill(Color.omp.separador).frame(height: 1)
                Label(msg.blocks.first?.text ?? "", systemImage: "arrow.down.right.and.arrow.up.left")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.omp.texto3)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .layoutPriority(1)
                Rectangle().fill(Color.omp.separador).frame(height: 1)
            }
        }
    }
}

struct BlockView: View {
    let block: Block
    let tool: ToolState?
    @State private var thinkingExpanded = false

    var body: some View {
        switch block.kind {
        case .text:
            Markdown(block.text).markdownTheme(.omp).textSelection(.enabled)
        case .thinking:
            if !block.text.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Button { withAnimation(.snappy) { thinkingExpanded.toggle() } } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 11, weight: .semibold))
                                .rotationEffect(.degrees(thinkingExpanded ? 90 : 0))
                            Text("Razonamiento").font(.footnote)
                        }
                        .foregroundStyle(Color.omp.texto3)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityValue(thinkingExpanded ? "Desplegado" : "Plegado")
                    .accessibilityIdentifier("chat-reasoning")
                    if thinkingExpanded {
                        Text(block.text)
                            .font(.footnote)
                            .foregroundStyle(Color.omp.texto2)
                            .textSelection(.enabled)
                            .padding(.leading, 12)
                            .overlay(alignment: .leading) {
                                Rectangle().fill(Color.omp.separador).frame(width: 2)
                            }
                    }
                }
            }
        case .tool:
            ToolGroupView(entries: [ToolEntry(id: block.toolId ?? "tool", block: block, state: tool)])
        case .image:
            Base64Image(data: block.text)
        }
    }
}

struct Base64Image: View {
    let data: String

    var body: some View {
        if let d = Data(base64Encoded: data), let ui = UIImage(data: d) {
            Image(uiImage: ui).resizable().scaledToFit().frame(maxWidth: 220, maxHeight: 220)
                .clipShape(RoundedRectangle(cornerRadius: 18))
                .accessibilityLabel("Imagen adjunta")
        } else {
            Label("Imagen", systemImage: "photo").font(.caption)
        }
    }
}
