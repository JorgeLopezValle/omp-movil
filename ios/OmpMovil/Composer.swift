import AVFoundation
import PhotosUI
import Speech
import SwiftUI

/// Cuadro de escritura de Claude: cápsula con ⊕, texto, micro y onda de voz (o enviar/detener).
struct Composer<Extra: View>: View {
    @Binding var text: String
    @Binding var images: [Data]
    let placeholder: String
    let busy: Bool
    let onSend: () -> Void
    let onStop: (() -> Void)?
    let extra: () -> Extra

    @State private var picks: [PhotosPickerItem] = []
    @State private var showPhotos = false
    @State private var showCamera = false
    @State private var notice: String?
    @State private var dictation = Dictation()
    @State private var sendWhenDone = false
    @FocusState private var focused: Bool
    private var code = false

    init(text: Binding<String>, images: Binding<[Data]>, placeholder: String, busy: Bool = false,
         onSend: @escaping () -> Void, onStop: (() -> Void)? = nil, @ViewBuilder extra: @escaping () -> Extra) {
        _text = text
        _images = images
        self.placeholder = placeholder
        self.busy = busy
        self.onSend = onSend
        self.onStop = onStop
        self.extra = extra
    }

    private var empty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && images.isEmpty }
    private var shouldStop: Bool { busy && empty && onStop != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let message = notice ?? dictation.error {
                Text(message)
                    .font(.claude(size: 13))
                    .foregroundStyle(Color.omp.texto2)
                    .padding(.horizontal, 8)
                    .accessibilityIdentifier("composer-notice")
            }
            if !images.isEmpty { thumbnails }
            HStack(alignment: .bottom, spacing: 4) {
                plusMenu
                TextField(dictation.listening ? "Escuchando…" : placeholder, text: $text, axis: .vertical)
                    .font(.claude(size: 17))
                    .foregroundStyle(Color.omp.texto)
                    .lineLimit(1...6)
                    .focused($focused)
                    .padding(.vertical, 13)
                    .accessibilityLabel("Mensaje")
                    .accessibilityIdentifier("chat-input")
                trailing
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .glassEffect(.regular.tint(Color.omp.compositor.opacity(0.3)),
                         in: RoundedRectangle(cornerRadius: 28, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous)
                .strokeBorder(Color.omp.compositorBorde.opacity(0.7), lineWidth: 0.5))
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 8)
        .photosPicker(isPresented: $showPhotos, selection: $picks, maxSelectionCount: 6, matching: .images)
        .fullScreenCover(isPresented: $showCamera) {
            CameraPicker { image in
                if let image, let jpg = ImageShrink.jpeg(image) { images.append(jpg) }
                showCamera = false
            }
            .ignoresSafeArea()
        }
        .task(id: picks) { await loadPicks() }
        .onChange(of: dictation.listening) { _, listening in
            guard !listening, sendWhenDone else { return }
            sendWhenDone = false
            if !empty { onSend() }
        }
        .sensoryFeedback(.impact(weight: .light), trigger: dictation.listening)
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
            circleButton(icon: .stopFill, fill: Color.omp.texto, glyph: Color.omp.fondo, label: "Detener", id: "chat-stop") {
                onStop?()
            }
        } else if !empty && !dictation.listening {
            circleButton(icon: .arrowUp, fill: Color.omp.marca, glyph: .white, label: "Enviar", id: "chat-send") {
                onSend()
            }
        } else if code {
            // Code oficial: micro en círculo gris y enviar apagado hasta que haya texto.
            HStack(spacing: 0) {
                circleButton(icon: dictation.listening ? .stopFill : .mic,
                             fill: dictation.listening ? Color.omp.marca : Color.omp.texto.opacity(0.07),
                             glyph: dictation.listening ? .white : Color.omp.texto,
                             label: dictation.listening ? "Dejar de escuchar" : "Dictar", id: "chat-mic") {
                    toggleDictation(send: false)
                }
                circleButton(icon: .arrowUp, fill: Color.omp.texto.opacity(0.05), glyph: Color.omp.texto3,
                             label: "Enviar", id: "chat-send-off") {}
                    .disabled(true)
            }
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
                }
                circleButton(icon: dictation.listening ? .stopFill : .voice,
                             fill: dictation.listening ? Color.omp.marca : Color.omp.texto,
                             glyph: dictation.listening ? .white : Color.omp.fondo,
                             label: dictation.listening ? "Dejar de escuchar" : "Hablar",
                             id: "chat-voice") {
                    toggleDictation(send: true)
                }
            }
        }
    }

    /// Estilo de la pestaña Code: micro en círculo y botón de enviar fijo.
    func codeStyle(_ on: Bool = true) -> Self {
        var copy = self
        copy.code = on
        return copy
    }

    private func circleButton(icon: CI, fill: Color, glyph: Color, label: String, id: String,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) {
            CIcon(icon, size: 18, weight: .semibold)
                .foregroundStyle(glyph)
                .frame(width: 36, height: 36)
                .background(fill, in: Circle())
                .frame(width: 44, height: 44)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .padding(.vertical, 2)
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }

    private var thumbnails: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Array(images.enumerated()), id: \.offset) { index, data in
                    if let image = UIImage(data: data) {
                        Image(uiImage: image).resizable().scaledToFill()
                            .frame(width: 64, height: 64)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .accessibilityLabel("Foto adjunta \(index + 1)")
                            .overlay(alignment: .topTrailing) {
                                Button { images.remove(at: index) } label: {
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
                    }
                }
            }
            .padding(.top, 10)
            .padding(.trailing, 12)
        }
        .padding(.horizontal, 6)
    }

    // MARK: acciones

    private func toggleDictation(send: Bool) {
        if dictation.listening {
            dictation.stop()
            return
        }
        sendWhenDone = send
        focused = false
        Task { await dictation.start(prefix: text) { text = $0 } }
    }

    private func loadPicks() async {
        guard !picks.isEmpty else { return }
        for item in picks {
            do {
                guard let data = try await item.loadTransferable(type: Data.self),
                      let image = UIImage(data: data), let jpg = ImageShrink.jpeg(image) else {
                    notice = "No se ha podido cargar una de las fotos."
                    continue
                }
                images.append(jpg)
            } catch {
                notice = error.localizedDescription
            }
        }
        picks = []
    }
}

extension Composer where Extra == EmptyView {
    init(text: Binding<String>, images: Binding<[Data]>, placeholder: String, busy: Bool = false,
         onSend: @escaping () -> Void, onStop: (() -> Void)? = nil) {
        self.init(text: text, images: images, placeholder: placeholder, busy: busy,
                  onSend: onSend, onStop: onStop) { EmptyView() }
    }
}

enum ImageShrink {
    /// JPEG de 1600 px como mucho: las fotos del iPhone pesan demasiado para mandarlas tal cual.
    static func jpeg(_ img: UIImage) -> Data? {
        let scale = min(1, 1600 / max(img.size.width, img.size.height, 1))
        let size = CGSize(width: img.size.width * scale, height: img.size.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format)
            .image { _ in img.draw(in: CGRect(origin: .zero, size: size)) }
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
    var error: String?
    private var engine: AVAudioEngine?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?

    func start(prefix: String, update: @escaping @MainActor (String) -> Void) async {
        guard !listening else { return }
        error = nil
        guard await Self.authorize() else {
            error = "Permite el micrófono y el reconocimiento de voz en Ajustes para dictar."
            return
        }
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
            listening = true
            let head = prefix.isEmpty || prefix.hasSuffix(" ") ? prefix : prefix + " "
            task = recognizer.recognitionTask(with: request, resultHandler: Self.handler { [weak self] text, done in
                Task { @MainActor in
                    if let text { update(head + text) }
                    if done { self?.finish() }
                }
            })
        } catch {
            self.error = error.localizedDescription
            finish()
        }
    }

    /// Deja de escuchar; el reconocedor entrega el último resultado y luego llama a `finish`.
    func stop() {
        engine?.stop()
        engine?.inputNode.removeTap(onBus: 0)
        engine = nil
        request?.endAudio()
        request = nil
        listening = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func finish() {
        stop()
        task = nil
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
