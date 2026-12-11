import AVFoundation
import MarkdownUI
import SwiftUI

struct ChatScreen: View {
    let title: String
    let initialDraft: Draft?
    @State private var model: ChatModel
    @State private var input = ""
    @State private var images: [Data] = []
    @State private var showModels = false
    @State private var closing = false
    @State private var draftSent = false  // el borrador inicial se manda una sola vez, aunque la vista reaparezca
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase

    /// `seed`: la vista previa que ya pintó OpenSessionView, para no quedarse en blanco al cambiar de vista.
    init(api: API, sessionId: String, title: String, draft: Draft?, seed: ChatModel? = nil) {
        self.title = title
        initialDraft = draft
        _model = State(initialValue: Self.seeded(ChatModel(api: api, sessionId: sessionId), from: seed))
    }

    init(api: API, host: LiveHost, draft: Draft?, seed: ChatModel? = nil) {
        title = host.displayTitle
        initialDraft = draft
        _model = State(initialValue: Self.seeded(ChatModel(api: api, host: host), from: seed))
    }

    private static func seeded(_ m: ChatModel, from seed: ChatModel?) -> ChatModel {
        if let seed {
            m.messages = seed.messages
            m.tools = seed.tools
        }
        return m
    }

    private var subtitle: String {
        if !model.connected { return "Sin conexión" }
        return model.model.name.isEmpty ? "Default" : model.model.name
    }

    var body: some View {
        let items = model.display
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 22) {
                    if model.hiddenCount > 0 {
                        Label("\(model.hiddenCount) mensajes anteriores no se muestran", systemImage: "arrow.up")
                            .font(.claude(size: 13))
                            .foregroundStyle(Color.omp.texto2)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(Color.omp.superficie, in: Capsule())
                            .frame(maxWidth: .infinity)
                    }
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, m in
                        row(m, index: index, isLast: index == items.count - 1)
                    }
                    if model.busy {
                        SparkMark(size: 22, working: true)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("Trabajando")
                            .accessibilityIdentifier("chat-working")
                    } else if items.last?.role == "assistant" {
                        Text("Claude es una IA y puede cometer errores.")
                            .font(.claude(size: 13))
                            .foregroundStyle(Color.omp.texto3)
                            .accessibilityIdentifier("chat-disclaimer")
                    }
                    Color.clear.frame(height: 1).id("fondo")
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
            }
            .defaultScrollAnchor(.bottom)
            .scrollDismissesKeyboard(.interactively)
            .onAppear { settle(proxy) }
            .onChange(of: model.messages.count) { settle(proxy) }
            .onChange(of: model.messages.last?.blocks.last?.text.count) { proxy.scrollTo("fondo", anchor: .bottom) }
        }
        .safeAreaBar(edge: .bottom, spacing: 0) { bottomBar }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.claude(size: 17, weight: .semibold))
                        .foregroundStyle(Color.omp.texto)
                    Text(subtitle)
                        .font(.claude(size: 14))
                        .foregroundStyle(Color.omp.texto3)
                }
                .lineLimit(1)
                // La barra propone un ancho mínimo al elemento y con maxWidth el título quedaba en «A…».
                .frame(width: 190, alignment: .leading)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("chat-title")
            }
            .sharedBackgroundVisibility(.hidden)
            ToolbarItemGroup(placement: .topBarTrailing) {
                contextMenu
                menu
            }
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
        .task { if !store.artifactsLoaded { await store.refreshArtifacts() } }
        .onAppear { if !closing { model.start() } }
        .onDisappear { model.stop(); Speaker.shared.stop() }
        .onChange(of: phase) {
            if phase == .active && !closing { model.stop(); model.start() } // iOS corta el SSE en segundo plano
            if phase == .background { model.stop() }
        }
        .onChange(of: model.connected) { sendDraftIfNeeded() }
        .onChange(of: model.busy) {
            if !model.busy { Task { await store.refreshArtifacts() } }  // el turno puede haber creado artefactos
        }
    }

    /// La LazyVStack estima alturas y, al medir el Markdown, el contenido encoge: un único scrollTo
    /// se quedaba pasado del final y abría con un hueco vacío bajo el último mensaje. Se repite tras medir.
    private func settle(_ proxy: ScrollViewProxy) {
        proxy.scrollTo("fondo", anchor: .bottom)
        Task {
            for ms in [120, 400] {
                try? await Task.sleep(for: .milliseconds(ms))
                proxy.scrollTo("fondo", anchor: .bottom)
            }
        }
    }

    // MARK: mensajes

    @ViewBuilder private func row(_ m: Msg, index: Int, isLast: Bool) -> some View {
        let finished = m.role == "assistant" && !(isLast && model.busy)
        let copyText = m.blocks.filter { $0.kind == .text }.map(\.text).joined(separator: "\n\n")
        VStack(alignment: .leading, spacing: 6) {
            MessageView(msg: m, tools: model.tools)
            if finished && !copyText.isEmpty {
                MessageActions(text: copyText, index: index)
            }
        }
    }

    // MARK: barra superior

    private var contextRatio: Double { max(0, min(100, model.contextPercent ?? 0)) / 100 }

    private var contextLabel: String { "\(Int((model.contextPercent ?? 0).rounded()))" }

    private var ringColor: Color {
        if contextRatio >= 0.95 { return Color.omp.error }
        if contextRatio >= 0.85 { return Color.omp.aviso }
        return Color.blue
    }

    /// Anillo de contexto: al pulsarlo da el porcentaje y deja compactar.
    private var contextMenu: some View {
        Menu {
            Text(model.contextPercent.map { "Contexto usado: \(Int($0.rounded())) %" } ?? "Contexto sin medir todavía")
            if model.canCommand {
                Button { Task { await model.compact() } } label: {
                    Label("Compactar contexto", systemImage: "arrow.down.right.and.arrow.up.left")
                }
                .accessibilityIdentifier("chat-context-compact")
            }
        } label: {
            ZStack {
                Circle().stroke(Color.omp.texto3.opacity(0.35), lineWidth: 2.5)
                Circle()
                    .trim(from: 0, to: contextRatio)
                    .stroke(ringColor, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Text(contextLabel)
                    .font(.claude(size: 11, weight: .medium))
                    .foregroundStyle(Color.omp.texto)
            }
            .frame(width: 30, height: 30)
        }
        .menuIndicator(.hidden)
        .accessibilityLabel("Contexto usado")
        .accessibilityValue(model.contextPercent.map { "\(Int($0.rounded())) %" } ?? "sin medir")
        .accessibilityIdentifier("chat-context")
    }

    private var menu: some View {
        Menu {
            if model.canCommand {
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
                if model.canCommand {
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
            CIcon(.ellipsis, size: 22)
                .foregroundStyle(Color.omp.texto)
        }
        .menuIndicator(.hidden)
        .accessibilityLabel("Opciones de la conversación")
        .accessibilityIdentifier("chat-menu")
    }

    // MARK: barra inferior

    private var bottomBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            queueView
            artifactsCapsule
            Composer(text: $input, images: $images, placeholder: model.host == nil ? "Responde a Claude" : "Usa / para comandos", busy: model.busy,
                     onSend: { send() },
                     onStop: { Task { input = await model.abort() } })
            .codeStyle(model.host != nil)
        }
    }

    @ViewBuilder private var queueView: some View {
        if !model.queued.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                Text("EN COLA · \(model.queued.count)")
                    .font(.claude(size: 11, weight: .semibold))
                    .tracking(0.4)
                    .foregroundStyle(Color.omp.texto3)
                    .padding(.top, 10)
                ForEach(Array(model.queued.enumerated()), id: \.offset) { _, queued in
                    Label(queued, systemImage: "clock")
                        .font(.claude(size: 14))
                        .foregroundStyle(Color.omp.texto2)
                        .lineLimit(1)
                        .frame(minHeight: 36, alignment: .leading)
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassEffect(.regular, in: .rect(cornerRadius: 18))
            .padding(.horizontal, 16)
            .accessibilityIdentifier("chat-queue")
        }
    }

    /// Cápsula «Artefactos · N» sobre el compositor: uno abre directo, varios despliegan la lista.
    @ViewBuilder private var artifactsCapsule: some View {
        let list = store.artifacts.filter { $0.sessionId == model.sessionId }
        if let first = list.first {
            Group {
                if list.count == 1 {
                    Button { store.open(.artifact(first)) } label: { artifactsLabel(list.count) }
                } else {
                    Menu {
                        ForEach(list) { artifact in
                            Button { store.open(.artifact(artifact)) } label: { Text(artifact.name) }
                        }
                    } label: { artifactsLabel(list.count) }
                }
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .accessibilityLabel("Artefactos, \(list.count)")
            .accessibilityIdentifier("chat-artifacts")
        }
    }

    private func artifactsLabel(_ count: Int) -> some View {
        HStack(spacing: 8) {
            CIcon(.artifacts, size: 18)
            Text("Artefactos").font(.claude(size: 15, weight: .semibold))
            Text("·").foregroundStyle(Color.omp.texto3)
            Text("\(count)").foregroundStyle(Color.omp.texto3)
        }
        .font(.claude(size: 15))
        .foregroundStyle(Color.omp.texto2)
        .padding(.horizontal, 14)
        .frame(height: 40)
        .glassEffect(.regular.interactive(), in: .capsule)
        .contentShape(Capsule())
    }

    // MARK: acciones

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
        let text = input, imgs = images
        input = ""
        images = []
        Task { await model.send(text, images: imgs) }
    }

    private func sendDraftIfNeeded() {
        guard model.connected, !draftSent, let d = initialDraft, !d.isEmpty else { return }
        draftSent = true
        Task { await model.send(d.text, images: d.images) }
    }
}

struct UIRequest: Identifiable {
    let json: JSON
    var id: String { json["id"]?.stringValue ?? "" }
}

/// Lee una respuesta en voz alta (es-ES); volver a pulsar la misma la detiene.
@MainActor @Observable
final class Speaker: NSObject, AVSpeechSynthesizerDelegate {
    static let shared = Speaker()
    private(set) var speakingId: Int?
    private let synth = AVSpeechSynthesizer()
    private var current: AVSpeechUtterance?

    override init() {
        super.init()
        synth.delegate = self
    }

    func toggle(_ text: String, id: Int) {
        let wasSpeaking = speakingId == id
        synth.stopSpeaking(at: .immediate)
        current = nil
        speakingId = nil
        guard !wasSpeaking else { return }
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
        try? AVAudioSession.sharedInstance().setActive(true)
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: "es-ES")
        current = utterance
        speakingId = id
        synth.speak(utterance)
    }

    func stop() {
        synth.stopSpeaking(at: .immediate)
        current = nil
        speakingId = nil
    }

    private func finished(_ utterance: AVSpeechUtterance) {
        guard utterance === current else { return }
        current = nil
        speakingId = nil
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in self.finished(utterance) }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor in self.finished(utterance) }
    }
}

/// Copiar y leer en voz alta bajo una respuesta terminada.
struct MessageActions: View {
    let text: String
    let index: Int
    @State private var copied = 0

    private var speaking: Bool { Speaker.shared.speakingId == index }

    var body: some View {
        HStack(spacing: 0) {
            Button {
                UIPasteboard.general.string = text
                copied += 1
            } label: {
                CIcon(.copy, size: 20)
                    .foregroundStyle(Color.omp.texto3)
                    .frame(width: 44, height: 40)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Copiar")
            .accessibilityIdentifier("chat-copy-\(index)")
            Button { Speaker.shared.toggle(text, id: index) } label: {
                CIcon(speaking ? .stopFill : .play, size: 20)
                    .foregroundStyle(Color.omp.texto3)
                    .frame(width: 44, height: 40)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(speaking ? "Detener lectura" : "Leer en voz alta")
            .accessibilityIdentifier("chat-speak-\(index)")
        }
        .padding(.leading, -10)
        .sensoryFeedback(.success, trigger: copied)
    }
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
                    .font(.claude(size: 17))
                    .foregroundStyle(Color.omp.texto)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .background(Color.omp.burbujaUsuario, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.leading, 48)
        case "assistant":
            VStack(alignment: .leading, spacing: 14) {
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
                        .font(.claude(size: 13, weight: .semibold))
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
                    .font(.claude(size: 12))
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
                .frame(maxWidth: .infinity, alignment: .leading)
        case .thinking:
            if !block.text.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Button { withAnimation(.snappy) { thinkingExpanded.toggle() } } label: {
                        HStack(spacing: 6) {
                            CIcon(.chevronRight, size: 14)
                                .rotationEffect(.degrees(thinkingExpanded ? 90 : 0))
                            Text("Razonamiento").font(.claude(size: 15))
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
                            .font(.claude(size: 15))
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
            Image(uiImage: ui).resizable().scaledToFit().frame(maxWidth: 240, maxHeight: 240)
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                .accessibilityLabel("Imagen adjunta")
        } else {
            Label("Imagen", systemImage: "photo").font(.claude(.caption))
        }
    }
}
