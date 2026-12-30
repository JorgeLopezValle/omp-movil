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
    @State private var draftShown = false  // y su burbuja optimista se pinta una sola vez
    @State private var aborting = false
    @State private var sendCount = 0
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
        if let seed { m.adopt(seed) }
        return m
    }

    private var subtitle: String {
        if !model.connected { return model.hasConnected || model.failure != nil ? "Sin conexión" : "Conectando…" }
        if model.model.name.isEmpty { return model.stateLoaded ? "Default" : "Conectando…" }
        return model.model.name
    }

    /// La conversación sigue abierta en alguna pila (p. ej. con un artefacto encima): no hay que cortar la conexión.
    private var stillOpen: Bool {
        store.paths.values.contains { path in
            path.contains { route in
                switch route {
                case .session(let id, _, _): id == model.sessionId
                case .live(let host, _): host.sessionId == model.sessionId
                default: false
                }
            }
        }
    }

    var body: some View {
        MessagesList(model: model)
        .environment(\.chatFiles, ChatFiles(api: model.api, sessionId: model.sessionId, machine: model.host?.machine))
        .safeAreaBar(edge: .bottom, spacing: 0) { bottomBar }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.claude(size: 17, weight: .semibold))
                        .foregroundStyle(Color.omp.texto)
                        .contentTransition(.opacity)
                        .animation(.easeInOut(duration: 0.2), value: title)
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
        .sheet(isPresented: $showModels) { ModelPicker(model: model) }
        .sheet(item: Binding(get: { model.dialog.map(UIRequest.init) }, set: {
            // cerrar deslizando también contesta: omp no se queda esperando
            if $0 == nil { Task { await model.respond(["cancelled": true]) } }
        })) {
            DialogSheet(req: $0.json, model: model)
        }
        .alert("omp", isPresented: Binding(get: { model.notice != nil }, set: { if !$0 { model.noticeDismissed() } })) {
            Button("OK") {}
        } message: {
            Text(model.notice ?? "")
        }
        .task { if !store.artifactsLoaded { await store.refreshArtifacts() } }
        .onAppear {
            if !closing { model.start() }
            if input.isEmpty { input = UserDefaults.standard.string(forKey: draftKey) ?? "" }
            // la burbuja del borrador sale desde el primer fotograma, sin esperar a la conexión
            if !draftShown, !draftSent, let d = initialDraft, !d.isEmpty {
                draftShown = true
                model.addPending(d.text)
            }
        }
        .onDisappear {
            saveDraft()
            // un artefacto o una pantalla encima no cierra la conversación; salir de la pila sí
            guard !stillOpen else { return }
            model.stop()
            Speaker.shared.stop()
        }
        .onChange(of: phase) { _, new in
            // iOS corta el SSE en segundo plano: se vuelve a abrir al volver. Bajar el Centro de Control no lo toca.
            if new == .background { saveDraft(); model.stop() }
            else if new == .active && !closing && !model.connected { model.stop(); model.start() }
        }
        .onChange(of: model.connected) { old, new in
            sendDraftIfNeeded()
            if model.hasConnected, old != new { AccessibilityNotification.Announcement(new ? "Conexión recuperada" : "Sin conexión").post() }
        }
        .onChange(of: model.busy) { old, new in
            if !new { Task { await store.refreshArtifacts() } }  // el turno puede haber creado artefactos
            if old && !new { AccessibilityNotification.Announcement("Respuesta terminada").post() }
        }
        .onChange(of: model.notice) { _, new in
            if let new { AccessibilityNotification.Announcement(new).post() }
        }
        .sensoryFeedback(.impact(weight: .light), trigger: sendCount)
        .sensoryFeedback(.impact, trigger: aborting) { _, new in new }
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
            connectionBar
            toastBar
            queueView
            artifactsCapsule
            Composer(text: $input, images: $images,
                     placeholder: model.busy ? "Encola un mensaje" : (model.host == nil ? "Responde a Claude" : "Usa / para comandos"),
                     busy: model.busy,
                     onSend: { send() },
                     onStop: { stop() })
            .codeStyle(model.host != nil)
        }
        .animation(.snappy, value: model.connected)
        .animation(.snappy, value: model.queued)
        .animation(.snappy, value: model.toast)
    }

    /// Sin conexión tras haberla tenido (o con un error): dice qué pasa y deja reintentar.
    @ViewBuilder private var connectionBar: some View {
        if !model.connected && (model.hasConnected || model.failure != nil) {
            Button { model.retry() } label: {
                HStack(spacing: 8) {
                    if model.failure == nil { ProgressView().controlSize(.small) }
                    Text(model.failure ?? "Reconectando…")
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                    Text("Reintentar").fontWeight(.semibold)
                }
                .font(.claude(size: 14))
                .foregroundStyle(Color.omp.texto2)
                .padding(.horizontal, 14)
                .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 20))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 16)
            .transition(.opacity.combined(with: .move(edge: .bottom)))
            .accessibilityIdentifier("chat-retry")
        }
    }

    /// Aviso informativo de una extensión: no tapa nada y se va solo.
    @ViewBuilder private var toastBar: some View {
        if let toast = model.toast {
            Text(toast)
                .font(.claude(size: 14))
                .foregroundStyle(Color.omp.texto2)
                .lineLimit(3)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .glassEffect(.regular, in: .rect(cornerRadius: 18))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
                .accessibilityIdentifier("chat-toast")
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

    private var draftKey: String { "draft.\(model.sessionId)" }

    /// Lo escrito sin enviar sigue ahí al volver a la conversación.
    private func saveDraft() {
        UserDefaults.standard.set(input.isEmpty ? nil : input, forKey: draftKey)
    }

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
        saveDraft()
        sendCount += 1
        Task {
            // si no salió, el mensaje y las fotos vuelven al compositor (sin pisar lo que se haya escrito mientras)
            guard !(await model.send(text, images: imgs)) else { return }
            input = input.isEmpty ? text : text + "\n\n" + input
            images = imgs + images
        }
    }

    /// Detener: el texto que estaba en cola vuelve al compositor sin borrar lo que se esté escribiendo.
    private func stop() {
        guard !aborting else { return }
        aborting = true
        Task {
            let restored = await model.abort()
            aborting = false
            if !restored.isEmpty { input = input.isEmpty ? restored : restored + "\n\n" + input }
        }
    }

    private func sendDraftIfNeeded() {
        guard model.connected, !draftSent, let d = initialDraft, !d.isEmpty else { return }
        draftSent = true
        Task {
            guard !(await model.send(d.text, images: d.images)) else { return }
            // no salió: queda en el compositor para mandarlo a mano (reenviarlo solo podría duplicarlo)
            if input.isEmpty { input = d.text }
            if images.isEmpty { images = d.images }
        }
    }
}

struct UIRequest: Identifiable {
    let json: JSON
    var id: String { json["id"]?.stringValue ?? "" }
}

/// Lista de mensajes: es la única parte de la pantalla que depende de `messages`, así que cada token
/// no reevalúa la barra superior ni el compositor.
private struct MessagesList: View {
    let model: ChatModel
    @State private var atBottom = true
    @State private var phase = ScrollPhase.idle
    @State private var loadingEarlier = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct Metrics: Equatable {
        var height: CGFloat
        var viewport: CGFloat
        var distance: CGFloat
    }

    /// Entra el eco optimista: sube desde el compositor (el primero de la conversación, desde más abajo) y,
    /// al llegar el real, se va sin transición para no duplicarse. Con Reduce Motion, solo opacidad.
    private var pendingTransition: AnyTransition {
        if reduceMotion { return .opacity }
        return .asymmetric(insertion: .offset(y: model.messages.isEmpty ? 160 : 16).combined(with: .opacity), removal: .identity)
    }

    private var pendingAnimation: Animation {
        if reduceMotion { return .easeOut(duration: 0.2) }
        return model.messages.isEmpty ? .spring(duration: 0.3, bounce: 0) : .easeOut(duration: 0.28)
    }

    var body: some View {
        let items = model.display
        ScrollViewReader { proxy in
            ScrollView {
                // Sin Lazy: estimaba la altura de respuestas larguísimas y la vista saltaba al corregirla.
                // El modelo solo pinta el tramo final de la conversación.
                VStack(alignment: .leading, spacing: 22) {
                    if model.earlierCount > 0 {
                        Button { showEarlier(proxy, from: items.first?.id) } label: {
                            HStack(spacing: 6) {
                                if loadingEarlier { ProgressView().controlSize(.mini) } else { Image(systemName: "arrow.up") }
                                Text("Mostrar mensajes anteriores")
                            }
                            .font(.claude(size: 14, weight: .medium))
                            .foregroundStyle(Color.omp.texto2)
                            .padding(.horizontal, 16)
                            .frame(minHeight: 36)
                            .background(Color.omp.superficie, in: Capsule())
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(loadingEarlier)
                        .accessibilityIdentifier("chat-earlier")
                    }
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, m in
                        if !m.isBlank {
                            row(m, index: index, isLast: index == items.count - 1)
                        }
                    }
                    ForEach(model.pending) { m in
                        MessageView(msg: m, tools: [:])
                            .transition(pendingTransition)
                    }
                    if model.busy && model.connected {
                        StatusLine(activity: model.activity, start: model.turnStart)
                            .transition(.opacity)
                    } else if !model.busy, model.host == nil, items.last?.role == "assistant" {
                        Text("Claude es una IA y puede cometer errores.")
                            .font(.claude(size: 13))
                            .foregroundStyle(Color.omp.texto3)
                            .accessibilityIdentifier("chat-disclaimer")
                            .transition(.opacity)
                    }
                    Color.clear.frame(height: 1).id("fondo")
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
                .animation(.snappy, value: model.busy)
                .animation(pendingAnimation, value: model.pending.count)
            }
            .defaultScrollAnchor(.bottom)
            // Una conversación corta empieza arriba y crece hacia abajo; pegada al final, cada línea la empujaba.
            .defaultScrollAnchor(.top, for: .alignment)
            .scrollEdgeEffectStyle(.soft, for: .top)
            .scrollDismissesKeyboard(.interactively)
            .onScrollPhaseChange { _, new in phase = new }
            .onScrollGeometryChange(for: Metrics.self) { g in
                Metrics(height: g.contentSize.height, viewport: g.containerSize.height - g.contentInsets.bottom,
                        distance: g.contentSize.height - g.visibleRect.maxY)
            } action: { old, new in
                // solo el dedo saca de «seguir el final»; el contenido que crece y las animaciones propias no
                let byHand = phase == .tracking || phase == .interacting || phase == .decelerating
                if new.distance < 80 { atBottom = true } else if byHand { atBottom = false }
                guard atBottom, phase == .idle else { return }
                // crece la respuesta (texto o herramientas), o la barra de abajo o el teclado tapan el final
                if new.viewport != old.viewport || (model.busy && new.height != old.height) {
                    proxy.scrollTo("fondo", anchor: .bottom)
                }
            }
            .overlay {
                if model.messages.isEmpty && !model.connected && model.failure == nil {
                    ProgressView().accessibilityLabel("Conectando")
                }
            }
            .overlay(alignment: .bottomTrailing) {
                ZStack {
                    if !atBottom {
                        Button {
                            atBottom = true
                            withAnimation(.snappy) { proxy.scrollTo("fondo", anchor: .bottom) }
                        } label: {
                            Image(systemName: "arrow.down")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(Color.omp.texto)
                                .frame(width: 40, height: 40)
                                .glassEffect(.regular.interactive(), in: .circle)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .padding(.trailing, 16)
                        .padding(.bottom, 10)
                        .transition(.scale.combined(with: .opacity))
                        .accessibilityLabel("Ir al final")
                        .accessibilityIdentifier("chat-scroll-bottom")
                    }
                }
                .animation(.snappy, value: atBottom)
            }
            .environment(\.chatMediaLoaded) { if atBottom { settle(proxy) } }
            .onAppear { settle(proxy) }
            .onChange(of: model.messages.count) { old, new in
                // un mensaje propio recién enviado lleva siempre al final; cargar el historial no se anima
                if atBottom || (new == old + 1 && model.messages.last?.role == "user") {
                    atBottom = true
                    settle(proxy, animated: old > 0 && new - old <= 2)
                }
            }
            .onChange(of: model.pending.count) {
                // el eco optimista de un envío propio lleva al final; al quitarse no hace falta moverse
                guard !model.pending.isEmpty else { return }
                atBottom = true
                settle(proxy, animated: true)
            }
            .onChange(of: model.busy) { if atBottom { settle(proxy) } }
        }
    }

    /// Añade el tramo anterior por arriba y deja a la vista el mensaje que se estaba leyendo.
    private func showEarlier(_ proxy: ScrollViewProxy, from id: String?) {
        guard !loadingEarlier else { return }
        loadingEarlier = true
        atBottom = false
        Task {
            await model.showEarlier()
            loadingEarlier = false
            guard let id else { return }
            proxy.scrollTo(id, anchor: .top)
            try? await Task.sleep(for: .milliseconds(60))
            proxy.scrollTo(id, anchor: .top)
        }
    }

    /// Al medir el Markdown y las imágenes la altura aún cambia: un único scrollTo podía quedarse
    /// pasado del final o corto. Se repite tras medir.
    private func settle(_ proxy: ScrollViewProxy, animated: Bool = false) {
        // con animación, las correcciones esperan a que termine para no cortarla
        if animated && !reduceMotion {
            withAnimation(.easeInOut(duration: 0.35)) { proxy.scrollTo("fondo", anchor: .bottom) }
        } else {
            proxy.scrollTo("fondo", anchor: .bottom)
        }
        Task {
            for ms in animated && !reduceMotion ? [400, 800] : [120, 400] {
                try? await Task.sleep(for: .milliseconds(ms))
                guard atBottom else { return }
                proxy.scrollTo("fondo", anchor: .bottom)
            }
        }
    }

    /// Solo los estados de las herramientas de la fila: un `tool_execution_update` no reevalúa las demás.
    private func tools(of m: Msg) -> [String: ToolState] {
        var result: [String: ToolState] = [:]
        for block in m.blocks {
            if let id = block.toolId, let state = model.tools[id] { result[id] = state }
        }
        return result
    }

    @ViewBuilder private func row(_ m: Msg, index: Int, isLast: Bool) -> some View {
        let finished = m.role == "assistant" && !(isLast && model.busy)
        let copyText = m.blocks.filter { $0.kind == .text }.map(\.text).joined(separator: "\n\n")
        let live = m.role == "assistant" && isLast && model.busy
        VStack(alignment: .leading, spacing: 6) {
            MessageView(msg: m, tools: tools(of: m), streaming: live && m.blocks.last?.kind == .text,
                        start: live ? model.turnStart : nil).equatable()
            if finished && !copyText.isEmpty {
                MessageActions(text: copyText, index: index)
                    .transition(.opacity)
            }
        }
        // el eco real sustituye al optimista en el mismo sitio: sin fundido que lo delate
        .transition(m.role == "user" ? .identity : .opacity)
    }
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
        guard !wasSpeaking else { return deactivate() }
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio, options: .duckOthers)
        try? AVAudioSession.sharedInstance().setActive(true)
        let utterance = AVSpeechUtterance(string: Self.spoken(text))
        utterance.voice = AVSpeechSynthesisVoice(language: "es-ES")
        current = utterance
        speakingId = id
        synth.speak(utterance)
    }

    func stop() {
        synth.stopSpeaking(at: .immediate)
        current = nil
        if speakingId != nil { deactivate() }
        speakingId = nil
    }

    private func finished(_ utterance: AVSpeechUtterance) {
        guard utterance === current else { return }
        current = nil
        speakingId = nil
        deactivate()
    }

    /// Devuelve el audio a la música o el podcast que estuviera sonando.
    private func deactivate() {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    /// Sin los signos de Markdown, que el sintetizador leería uno a uno.
    private static func spoken(_ text: String) -> String {
        text.replacingOccurrences(of: #"(?m)^\s*(:{3,}\s*[a-z]*|<img .*>\s*$)"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\[([^\]]*)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: #"(?m)^\s{0,3}(#{1,6}|>|[-*+])\s+"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"[*`]+"#, with: "", options: .regularExpression)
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
    @State private var showCheck = false

    private var speaking: Bool { Speaker.shared.speakingId == index }

    var body: some View {
        HStack(spacing: 0) {
            Button {
                UIPasteboard.general.string = text
                copied += 1
                showCheck = true
            } label: {
                CIcon(showCheck ? .check : .copy, size: 20)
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
        .task(id: copied) {
            guard showCheck else { return }
            try? await Task.sleep(for: .seconds(1.5))
            showCheck = false
        }
    }
}

struct MessageView: View, Equatable {
    let msg: Msg
    let tools: [String: ToolState]
    /// El último bloque (de texto) se está escribiendo ahora mismo.
    var streaming = false
    /// Inicio del turno en curso, para el contador de la herramienta que corre.
    var start: Date?

    /// Bloques seguidos de herramientas van juntos; el texto o razonamiento vacío (recién empezado) no se pinta.
    private var blockRuns: [Range<Int>] {
        var runs: [Range<Int>] = []
        var index = 0
        while index < msg.blocks.count {
            let start = index
            index += 1
            if msg.blocks[start].kind == .tool {
                while index < msg.blocks.count && msg.blocks[index].kind == .tool { index += 1 }
            } else if msg.blocks[start].kind != .image && msg.blocks[start].text.isEmpty {
                continue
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
                    .lineSpacing(1.5)
                    .foregroundStyle(Color.omp.texto)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .background(Color.omp.burbujaUsuario, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("Tú: " + texts.map(\.text).joined(separator: " "))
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
                        }, start: run.upperBound == msg.blocks.count ? start : nil)
                    } else {
                        BlockView(block: msg.blocks[run.lowerBound], tool: nil,
                                  streaming: streaming && run.lowerBound == msg.blocks.count - 1).equatable()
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
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Claude")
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

struct BlockView: View, Equatable {
    let block: Block
    let tool: ToolState?
    /// Texto que se está escribiendo: su último párrafo entra con fundido.
    var streaming = false
    var start: Date?
    @State private var thinkingExpanded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static func == (l: BlockView, r: BlockView) -> Bool {
        l.block == r.block && l.tool == r.tool && l.streaming == r.streaming && l.start == r.start
    }

    /// Separa el último párrafo si es texto plano; con listas, tablas, citas, encabezados o código abierto
    /// devuelve nil y el bloque se pinta entero, sin fundido.
    private static func splitTail(_ text: String) -> (head: String, tail: String)? {
        let s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let cut = s.range(of: "\n\n", options: .backwards)
        let head = cut.map { String(s[..<$0.lowerBound]) } ?? ""
        let tail = cut.map { String(s[$0.upperBound...]) } ?? s
        // con un bloque `:::` por medio el último párrafo puede ir dentro de él: se pinta entero
        guard !tail.isEmpty, !s.contains(":::"), !tail.contains("<img"), !tail.contains("```"), !tail.contains("~~~"),
              head.components(separatedBy: "```").count % 2 == 1 else { return nil }
        for line in tail.split(separator: "\n", omittingEmptySubsequences: true) {
            guard let first = line.first, !first.isWhitespace, !"-*+>|#".contains(first) else { return nil }
            if first.isNumber, line.drop(while: \.isNumber).first.map({ ".)".contains($0) }) == true { return nil }
        }
        return (head, tail)
    }

    var body: some View {
        switch block.kind {
        case .text:
            if streaming, !reduceMotion, let (head, tail) = Self.splitTail(block.text) {
                VStack(alignment: .leading, spacing: 16) {  // el margen entre párrafos del tema
                    if !head.isEmpty { RichText(head) }
                    FadingParagraph(text: tail)
                        .id(head.count)  // párrafo nuevo: el fundido empieza de cero
                }
            } else {
                RichText(block.text)
            }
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
            ToolGroupView(entries: [ToolEntry(id: block.toolId ?? "tool", block: block, state: tool)], start: start)
        case .image:
            Base64Image(data: block.text)
        }
    }
}

/// Último párrafo de una respuesta en curso: cada trozo nuevo se funde en ~0,6 s.
private struct FadingParagraph: View {
    let text: String
    @State private var shown = 0.0

    var body: some View {
        Markdown(text).markdownTheme(.omp)
            .textRenderer(TailFade(revealed: shown))
            .frame(maxWidth: .infinity, alignment: .leading)
            .onChange(of: text, initial: true) {
                withAnimation(.easeOut(duration: 0.6)) { shown = Double(plainCount(text)) }
            }
    }
}

/// Imagen adjunta en base64. Se decodifica fuera del hilo principal y en miniatura, y se recuerda.
struct Base64Image: View {
    let data: String
    @State private var image: UIImage?
    @State private var failed = false

    private static let cache = NSCache<NSNumber, UIImage>()

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFit().frame(maxWidth: 240, maxHeight: 240)
                    .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .accessibilityLabel("Imagen adjunta")
            } else if failed {
                Label("Imagen", systemImage: "photo").font(.claude(.caption))
            } else {
                RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color.omp.superficie)
                    .frame(width: 120, height: 120)
                    .accessibilityHidden(true)
            }
        }
        .task(id: data.count) {
            let key = NSNumber(value: data.hashValue)
            if let cached = Self.cache.object(forKey: key) { image = cached; return }
            let source = data
            let decoded = await Task.detached(priority: .userInitiated) { () -> UIImage? in
                guard let d = Data(base64Encoded: source), let ui = UIImage(data: d) else { return nil }
                return ui.preparingThumbnail(of: CGSize(width: 720, height: 720)) ?? ui  // 240 pt a 3x
            }.value
            if let decoded {
                Self.cache.setObject(decoded, forKey: key)
                image = decoded
            } else {
                failed = true
            }
        }
    }
}
