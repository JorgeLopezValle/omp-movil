import AVFoundation
import ImageIO
import PhotosUI
import Speech
import SwiftUI

/// Cuadro de escritura de Claude: cápsula con ⊕, texto, micro y onda de voz (o enviar/detener).
struct Composer<Extra: View>: View {
    @Binding var text: String
    @Binding var images: [Data]
    let placeholder: String
    let busy: Bool
    /// El mensaje está saliendo (p. ej. creando el chat): el botón de enviar muestra un indicador y no responde.
    let sending: Bool
    let onSend: () -> Void
    let onStop: (() -> Void)?
    let extra: () -> Extra

    /// Miniatura de una foto adjunta, creada una sola vez al añadirla.
    private struct Attachment: Identifiable {
        let id = UUID()
        let thumb: UIImage
    }

    /// Estado del botón final; anima el cambio entre enviar, detener, micro y «Hablar».
    private struct TrailState: Equatable {
        var stop: Bool
        var sending: Bool
        var transcribing: Bool
        var send: Bool
        var listening: Bool
    }

    @State private var picks: [PhotosPickerItem] = []
    @State private var pending = 0
    @State private var thumbs: [Attachment] = []
    @State private var showPhotos = false
    @State private var showCamera = false
    @State private var notice: String?
    @State private var dictation = Dictation()
    @State private var sentCount = 0
    @FocusState private var focused: Bool
    @Environment(\.scenePhase) private var scenePhase
    /// Solo para parar el dictado al cambiar de pestaña; no todos los usos tienen store.
    @Environment(AppStore.self) private var store: AppStore?
    private var code = false
    private let maxImages = 8

    init(text: Binding<String>, images: Binding<[Data]>, placeholder: String, busy: Bool = false, sending: Bool = false,
         onSend: @escaping () -> Void, onStop: (() -> Void)? = nil, @ViewBuilder extra: @escaping () -> Extra) {
        _text = text
        _images = images
        self.placeholder = placeholder
        self.busy = busy
        self.sending = sending
        self.onSend = onSend
        self.onStop = onStop
        self.extra = extra
    }

    private var empty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && images.isEmpty }
    private var shouldStop: Bool { busy && empty && onStop != nil }
    private var dictating: Bool { dictation.listening || dictation.transcribing }
    private var trailState: TrailState {
        TrailState(stop: shouldStop, sending: sending, transcribing: dictation.transcribing,
                   send: !empty, listening: dictation.listening)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let notice {
                Text(notice)
                    .font(.claude(size: 13))
                    .foregroundStyle(Color.omp.texto2)
                    .padding(.horizontal, 8)
                    .transition(.opacity)
                    .accessibilityIdentifier("composer-notice")
            }
            if !thumbs.isEmpty || pending > 0 { thumbnails.transition(.scale(scale: 0.9, anchor: .bottomLeading).combined(with: .opacity)) }
            HStack(alignment: .bottom, spacing: 4) {
                plusMenu
                TextField(dictation.listening ? "Escuchando…" : dictation.transcribing ? "Transcribiendo…" : placeholder,
                          text: $text, axis: .vertical)
                    .font(.claude(size: 17))
                    .foregroundStyle(Color.omp.texto)
                    .lineLimit(1...6)
                    .focused($focused)
                    // Mientras se dicta, lo que se teclee sería pisado por el reconocedor.
                    .allowsHitTesting(!dictating)
                    .padding(.vertical, 13)
                    .accessibilityLabel("Mensaje")
                    .accessibilityIdentifier("chat-input")
                trailing
                    .animation(.snappy(duration: 0.2), value: trailState)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .glassEffect(.regular.tint(Color.omp.compositor.opacity(0.3)),
                         in: RoundedRectangle(cornerRadius: 28, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous)
                .strokeBorder(Color.omp.compositorBorde.opacity(0.7), lineWidth: 0.5))
        }
        .animation(.snappy(duration: 0.2), value: thumbs.count)
        .animation(.snappy(duration: 0.2), value: pending)
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 8)
        .photosPicker(isPresented: $showPhotos, selection: $picks,
                      maxSelectionCount: max(1, maxImages - images.count), matching: .images)
        .fullScreenCover(isPresented: $showCamera) {
            CameraPicker { image in
                showCamera = false
                guard let image else { return }
                Task {
                    let jpg = await Task.detached(priority: .userInitiated) { ImageShrink.jpeg(image) }.value
                    if let jpg { append(jpg) } else { show("No se ha podido procesar la foto.") }
                }
            }
            .ignoresSafeArea()
        }
        .task(id: picks) { await loadPicks() }
        .task(id: notice) {
            guard notice != nil else { return }
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled { withAnimation(.snappy(duration: 0.2)) { notice = nil } }
        }
        .onAppear(perform: syncThumbs)
        .onChange(of: images.count) { syncThumbs() }
        .onChange(of: notice) { _, message in
            if let message { AccessibilityNotification.Announcement(message).post() }
        }
        .onChange(of: dictation.error) { _, message in
            guard let message else { return }
            show(message)
            dictation.error = nil
        }
        .onChange(of: dictation.listening) { _, listening in
            if listening { AccessibilityNotification.Announcement("Escuchando").post() }
        }
        // Las pestañas ocultas siguen vivas: el micrófono no puede quedar abierto al salir de la vista.
        .onDisappear { dictation.cancel() }
        .onChange(of: scenePhase) { _, phase in if phase != .active { dictation.cancel() } }
        .onChange(of: store?.tab) { dictation.cancel() }
        .sensoryFeedback(.impact(weight: .light), trigger: dictation.listening)
        .sensoryFeedback(.impact(weight: .light), trigger: sentCount)
    }

    // MARK: piezas

    private var plusMenu: some View {
        Menu {
            Button { showCamera = true } label: { Label("Cámara", systemImage: "camera") }
                .disabled(!UIImagePickerController.isSourceTypeAvailable(.camera))
            Button { showPhotos = true } label: { Label("Fotos", systemImage: "photo.on.rectangle") }
            extra()
        } label: {
            CIcon(.plus, size: 20)
                .foregroundStyle(Color.omp.texto)
                .frame(width: 36, height: 36)
                .background(Color.omp.texto.opacity(0.07), in: Circle())
                .frame(width: 44, height: 44)
                .contentShape(Circle())
        }
        .padding(.vertical, 2)
        .accessibilityLabel("Añadir")
        .accessibilityIdentifier("chat-photos")
    }

    @ViewBuilder private var trailing: some View {
        if shouldStop {
            if code {
                // Code oficial: el micro sigue y el stop es un círculo gris con cuadrado claro.
                HStack(spacing: 0) {
                    circleButton(icon: .mic,
                                 fill: dictation.listening ? Color.omp.marca : Color.omp.texto.opacity(0.07),
                                 glyph: dictation.listening ? .white : Color.omp.texto,
                                 label: dictation.listening ? "Dejar de escuchar" : "Dictar", id: "chat-mic") {
                        toggleDictation(send: false)
                    }
                    circleButton(icon: .stopFill, fill: Color.omp.texto.opacity(0.07), glyph: Color.omp.texto,
                                 label: "Detener", id: "chat-stop") {
                        sentCount += 1
                        onStop?()
                    }
                }
                .transition(.scale.combined(with: .opacity))
            } else {
                circleButton(icon: .stopFill, fill: Color.omp.texto, glyph: Color.omp.fondo, label: "Detener", id: "chat-stop") {
                    sentCount += 1
                    onStop?()
                }
            }
        } else if sending {
            circleButton(icon: .arrowUp, fill: Color.omp.marca, glyph: .white, label: "Enviando", id: "chat-send", spinner: true) {}
        } else if dictation.transcribing {
            circleButton(icon: .mic, fill: Color.omp.texto, glyph: Color.omp.fondo, label: "Transcribiendo", id: "chat-voice", spinner: true) {}
        } else if !empty && !dictation.listening {
            circleButton(icon: .arrowUp, fill: Color.omp.marca, glyph: .white, label: "Enviar", id: "chat-send") {
                submit()
            }
        } else if code {
            // Code oficial: micro en círculo gris y enviar apagado hasta que haya texto.
            HStack(spacing: 0) {
                circleButton(icon: .mic,
                             fill: dictation.listening ? Color.omp.marca : Color.omp.texto.opacity(0.07),
                             glyph: dictation.listening ? .white : Color.omp.texto,
                             label: dictation.listening ? "Dejar de escuchar" : "Dictar", id: "chat-mic") {
                    toggleDictation(send: false)
                }
                circleButton(icon: .arrowUp, fill: Color.omp.texto.opacity(0.05), glyph: Color.omp.texto3,
                             label: "Enviar", id: "chat-send-off") {}
                    .disabled(true)
            }
            .transition(.scale.combined(with: .opacity))
        } else {
            HStack(spacing: 2) {
                if !dictation.listening {
                    Button { toggleDictation(send: false) } label: {
                        CIcon(.mic, size: 22)
                            .foregroundStyle(Color.omp.texto2)
                            .frame(width: 40, height: 40)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Dictar")
                    .accessibilityIdentifier("chat-mic")
                    .transition(.scale.combined(with: .opacity))
                }
                circleButton(icon: dictation.listening ? .stopFill : .voice,
                             fill: dictation.listening ? Color.omp.marca : Color.omp.texto,
                             glyph: dictation.listening ? .white : Color.omp.fondo,
                             label: dictation.listening ? "Dejar de escuchar" : "Hablar",
                             id: "chat-voice") {
                    toggleDictation(send: true)
                }
            }
            .transition(.scale.combined(with: .opacity))
        }
    }

    /// Estilo de la pestaña Code: micro en círculo y botón de enviar fijo.
    func codeStyle(_ on: Bool = true) -> Self {
        var copy = self
        copy.code = on
        return copy
    }

    private func circleButton(icon: CI, fill: Color, glyph: Color, label: String, id: String, spinner: Bool = false,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Group {
                if spinner {
                    ProgressView().controlSize(.small).tint(glyph)
                } else {
                    CIcon(icon, size: 18, weight: .semibold).foregroundStyle(glyph)
                }
            }
            .frame(width: 36, height: 36)
            .background(fill, in: Circle())
            .frame(width: 44, height: 44)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(spinner)
        .padding(.vertical, 2)
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
        .transition(.scale.combined(with: .opacity))
    }

    private var thumbnails: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Array(thumbs.enumerated()), id: \.element.id) { index, item in
                    Image(uiImage: item.thumb).resizable().scaledToFill()
                        .frame(width: 64, height: 64)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .accessibilityLabel("Foto adjunta \(index + 1)")
                        .overlay(alignment: .topTrailing) {
                            Button {
                                guard index < images.count, index < thumbs.count else { return }
                                images.remove(at: index)
                                thumbs.remove(at: index)
                            } label: {
                                CIcon(.xmark, size: 11, weight: .bold)
                                    .foregroundStyle(.white)
                                    .frame(width: 22, height: 22)
                                    .background(.black.opacity(0.75), in: Circle())
                            }
                            .frame(width: 44, height: 44)
                            .offset(x: 12, y: -12)
                            .accessibilityLabel("Quitar foto \(index + 1)")
                            .accessibilityIdentifier("chat-remove-photo-\(index)")
                        }
                        .transition(.scale.combined(with: .opacity))
                }
                ForEach(0..<pending, id: \.self) { _ in
                    ProgressView()
                        .frame(width: 64, height: 64)
                        .background(Color.omp.elevada, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .accessibilityLabel("Cargando foto")
                        .transition(.opacity)
                }
            }
            .padding(.top, 10)
            .padding(.trailing, 12)
        }
        .padding(.horizontal, 6)
    }

    // MARK: acciones

    private func show(_ message: String) {
        withAnimation(.snappy(duration: 0.2)) { notice = message }
    }

    private func submit() {
        notice = nil
        sentCount += 1
        onSend()
    }

    private func toggleDictation(send: Bool) {
        if dictation.listening {
            dictation.stop()
            return
        }
        guard !dictation.transcribing else { return }
        focused = false
        notice = nil
        // El envío espera al resultado final del reconocedor, no a que se pare el micrófono.
        var onFinish: (() -> Void)?
        if send { onFinish = { if !empty { submit() } } }
        Task { await dictation.start(prefix: text, update: { text = $0 }, onFinish: onFinish) }
    }

    /// Añade una foto ya reducida con su miniatura; false si se ha llegado al tope.
    @discardableResult private func append(_ jpg: Data) -> Bool {
        guard images.count < maxImages else {
            show("Máximo \(maxImages) fotos por mensaje.")
            return false
        }
        thumbs.append(Attachment(thumb: ImageShrink.thumbnail(jpg) ?? UIImage()))
        images.append(jpg)
        return true
    }

    /// Reconstruye las miniaturas cuando las fotos cambian desde fuera (envío, borrador restaurado).
    private func syncThumbs() {
        guard thumbs.count != images.count else { return }
        thumbs = images.map { Attachment(thumb: ImageShrink.thumbnail($0) ?? UIImage()) }
    }

    private func loadPicks() async {
        guard !picks.isEmpty else { return }
        pending = picks.count
        for item in picks {
            do {
                guard let data = try await item.loadTransferable(type: Data.self) else {
                    pending = max(0, pending - 1)
                    show("No se ha podido cargar una de las fotos.")
                    continue
                }
                // Reducir y recodificar a tamaño completo bloquearía la interfaz: va fuera del hilo principal.
                let jpg = await Task.detached(priority: .userInitiated) { ImageShrink.jpeg(data: data) }.value
                if Task.isCancelled { return }
                pending = max(0, pending - 1)
                guard let jpg else {
                    show("No se ha podido cargar una de las fotos.")
                    continue
                }
                if !append(jpg) { break }
            } catch {
                if error.isCancellation { return }
                pending = max(0, pending - 1)
                show(error.localizedDescription)
            }
        }
        pending = 0
        picks = []
    }
}

extension Composer where Extra == EmptyView {
    init(text: Binding<String>, images: Binding<[Data]>, placeholder: String, busy: Bool = false, sending: Bool = false,
         onSend: @escaping () -> Void, onStop: (() -> Void)? = nil) {
        self.init(text: text, images: images, placeholder: placeholder, busy: busy, sending: sending,
                  onSend: onSend, onStop: onStop) { EmptyView() }
    }
}

enum ImageShrink {
    /// Lado mayor de las fotos adjuntas: las del iPhone pesan demasiado para mandarlas tal cual.
    private static let maxPixel = 1600

    /// JPEG de 1600 px como mucho a partir de los bytes originales, sin decodificar la foto entera.
    nonisolated static func jpeg(data: Data) -> Data? {
        guard let image = downsample(data, maxPixel: maxPixel) else { return nil }
        let img = UIImage(cgImage: image)
        return encode(img, size: img.size)
    }

    /// Lo mismo para una imagen ya decodificada (la cámara).
    nonisolated static func jpeg(_ img: UIImage) -> Data? {
        let scale = min(1, CGFloat(maxPixel) / max(img.size.width, img.size.height, 1))
        return encode(img, size: CGSize(width: img.size.width * scale, height: img.size.height * scale))
    }

    /// Miniatura para las fotos adjuntas (se muestran a 64 pt).
    nonisolated static func thumbnail(_ data: Data) -> UIImage? {
        downsample(data, maxPixel: 200).map { UIImage(cgImage: $0) }
    }

    nonisolated private static func downsample(_ data: Data, maxPixel: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary)
        else { return nil }
        // Sin esto la miniatura puede salir ampliada si la foto ya es más pequeña que el tope.
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let width = props?[kCGImagePropertyPixelWidth] as? Int ?? maxPixel
        let height = props?[kCGImagePropertyPixelHeight] as? Int ?? maxPixel
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: min(maxPixel, max(width, height, 1)),
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// JPEG sobre fondo blanco: los PNG con transparencia saldrían negros.
    nonisolated private static func encode(_ img: UIImage, size: CGSize) -> Data? {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        format.preferredRange = .standard
        return UIGraphicsImageRenderer(size: size, format: format)
            .image { context in
                UIColor.white.setFill()
                context.fill(CGRect(origin: .zero, size: size))
                img.draw(in: CGRect(origin: .zero, size: size))
            }
            .jpegData(compressionQuality: 0.8)
    }
}

/// Cámara del sistema envuelta para SwiftUI.
struct CameraPicker: UIViewControllerRepresentable {
    /// Foto hecha, o nil si se cancela.
    let onDone: (UIImage?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onDone: onDone) }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}

    @MainActor final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let onDone: (UIImage?) -> Void

        init(onDone: @escaping (UIImage?) -> Void) { self.onDone = onDone }

        func imagePickerController(_ picker: UIImagePickerController,
                                   didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            onDone(info[.originalImage] as? UIImage)
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { onDone(nil) }
    }
}

/// Dictado en castellano con el reconocedor de voz del sistema.
@MainActor @Observable
final class Dictation {
    var listening = false
    /// El micrófono ya está parado y se espera el resultado final del reconocedor.
    var transcribing = false
    var error: String?
    @ObservationIgnored private var starting = false
    /// Cambia al terminar o cancelar: ignora los resultados tardíos de una tarea anterior.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var engine: AVAudioEngine?
    @ObservationIgnored private var request: SFSpeechAudioBufferRecognitionRequest?
    @ObservationIgnored private var task: SFSpeechRecognitionTask?
    /// El reconocedor debe vivir mientras dure la tarea.
    @ObservationIgnored private var recognizer: SFSpeechRecognizer?
    @ObservationIgnored private var fallback: Task<Void, Never>?
    @ObservationIgnored private var completion: (() -> Void)?

    /// `onFinish` se llama una vez, cuando llega el resultado final; no se llama si se cancela.
    func start(prefix: String, update: @escaping @MainActor (String) -> Void, onFinish: (() -> Void)? = nil) async {
        guard !starting, !listening, !transcribing else { return }
        starting = true
        defer { starting = false }
        generation += 1
        let gen = generation
        error = nil
        guard await Self.authorize() else {
            if gen == generation { error = "Permite el micrófono y el reconocimiento de voz en Ajustes para dictar." }
            return
        }
        guard gen == generation else { return }
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "es-ES")), recognizer.isAvailable else {
            error = "El dictado no está disponible ahora mismo."
            return
        }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.record, mode: .measurement, options: .duckOthers)
            try session.setActive(true, options: .notifyOthersOnDeactivation)
            let request = SFSpeechAudioBufferRecognitionRequest()
            request.shouldReportPartialResults = true
            let engine = AVAudioEngine()
            Self.installTap(on: engine, request: request)
            engine.prepare()
            try engine.start()
            self.engine = engine
            self.request = request
            self.recognizer = recognizer
            completion = onFinish
            listening = true
            let head = prefix.isEmpty || prefix.hasSuffix(" ") ? prefix : prefix + " "
            task = recognizer.recognitionTask(with: request, resultHandler: Self.handler { [weak self] text, done in
                Task { @MainActor in
                    guard let self, self.generation == gen else { return }
                    if let text { update(head + text) }
                    if done { self.finish() }
                }
            })
        } catch {
            self.error = error.localizedDescription
            completion = nil
            finish()
        }
    }

    /// Para el micrófono; el reconocedor entrega el último resultado y entonces se llama a `finish`.
    func stop() {
        guard listening else { return }
        teardownAudio()
        listening = false
        transcribing = task != nil
        let gen = generation
        // Sin red el resultado final puede no llegar nunca: no se espera más de unos segundos.
        fallback = Task {
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled, gen == generation { finish() }
        }
    }

    /// Corta el dictado sin enviar nada: la vista se oculta o la app pasa a segundo plano.
    func cancel() {
        completion = nil
        guard listening || transcribing || starting else { return }
        finish()
    }

    private func finish() {
        fallback?.cancel()
        fallback = nil
        teardownAudio()
        task?.cancel()
        task = nil
        recognizer = nil
        listening = false
        transcribing = false
        generation += 1
        let done = completion
        completion = nil
        done?()
    }

    private func teardownAudio() {
        guard engine != nil || request != nil else { return }
        engine?.stop()
        engine?.inputNode.removeTap(onBus: 0)
        engine = nil
        request?.endAudio()
        request = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    // Los cierres que llaman los hilos de audio y de reconocimiento no pueden quedar aislados al hilo principal.
    nonisolated private static func installTap(on engine: AVAudioEngine, request: SFSpeechAudioBufferRecognitionRequest) {
        let input = engine.inputNode
        input.installTap(onBus: 0, bufferSize: 1024, format: input.outputFormat(forBus: 0)) { buffer, _ in
            request.append(buffer)
        }
    }

    nonisolated private static func handler(_ sink: @escaping @Sendable (String?, Bool) -> Void)
        -> (SFSpeechRecognitionResult?, Error?) -> Void {
        { result, error in
            sink(result?.bestTranscription.formattedString, error != nil || (result?.isFinal ?? false))
        }
    }

    nonisolated private static func authorize() async -> Bool {
        let status = await withCheckedContinuation { (c: CheckedContinuation<SFSpeechRecognizerAuthorizationStatus, Never>) in
            SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0) }
        }
        guard status == .authorized else { return false }
        return await AVAudioApplication.requestRecordPermission()
    }
}
