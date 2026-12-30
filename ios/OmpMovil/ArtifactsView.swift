import MarkdownUI
import SwiftUI
import UniformTypeIdentifiers

/// Por encima de este tamaño el detalle muestra solo el principio: un único `Text` gigante bloquea la interfaz.
private let maxDetailChars = 200_000

private func isMarkdown(_ lang: String?) -> Bool {
    guard let lang = lang?.lowercased() else { return false }
    return lang == "md" || lang == "markdown"
}

private func icon(for lang: String?) -> CI {
    switch lang?.lowercased() ?? "" {
    case "md", "markdown", "txt", "text", "rtf": return .document
    case "", "plain", "bin": return .file
    default: return .code
    }
}

// MARK: - Lista

/// Raíz de la pestaña Artefactos: tarjetas con vista previa de los ficheros que omp ha escrito.
struct ArtifactsView: View {
    @Environment(AppStore.self) private var store
    @State private var query = ""
    @State private var searching = false
    @State private var loading = false
    @FocusState private var searchFocused: Bool

    private var filtered: [Artifact] {
        store.artifacts.filter {
            query.isEmpty || "\($0.name) \($0.path) \(cleanTitle($0.sessionTitle ?? ""))".localizedCaseInsensitiveContains(query)
        }.sorted { $0.updated > $1.updated }
    }

    var body: some View {
        let items = filtered
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("Artefactos")
                    .font(.claude(size: 28, weight: .bold))
                    .foregroundStyle(Color.omp.texto)
                    .padding(.horizontal, 20)
                    .padding(.top, 8)
                    .padding(.bottom, 12)
                    .accessibilityAddTraits(.isHeader)
                if searching { searchField }
                if !store.artifacts.isEmpty, store.artifactsError != nil {
                    Label("No se ha podido actualizar", systemImage: "exclamationmark.circle")
                        .font(.claude(size: 13))
                        .foregroundStyle(Color.omp.texto2)
                        .padding(.horizontal, 20)
                        .padding(.bottom, 8)
                        .accessibilityIdentifier("artifacts.refreshError")
                }
                if store.artifacts.isEmpty, let error = store.artifactsError {
                    errorView(error)
                } else if !store.artifactsLoaded {
                    ProgressView()
                        .tint(.omp.acento)
                        .frame(maxWidth: .infinity, minHeight: 240)
                        .accessibilityLabel("Cargando artefactos")
                } else if items.isEmpty {
                    emptyView
                } else {
                    LazyVStack(spacing: 14) {
                        ForEach(items) { a in
                            Button { store.open(.artifact(a)) } label: { ArtifactCard(artifact: a) }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("artifact.\(a.id)")
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 4)
                }
            }
            .padding(.bottom, 20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollDismissesKeyboard(.interactively)
        .refreshable { await store.refreshArtifacts() }
        .ompScreen()
        .toolbar(.hidden, for: .navigationBar)
        .safeAreaBar(edge: .top, spacing: 0) { topBar }
        .safeAreaBar(edge: .bottom, spacing: 0) { ArtifactsComposer() }
        .sensoryFeedback(.error, trigger: store.artifactsError) { old, new in new != nil && !store.artifacts.isEmpty }
        // Al entrar en la pestaña se reintenta si la carga del arranque falló.
        .task(id: store.tab == .artifacts) {
            if !store.artifactsLoaded || store.artifactsError != nil { await store.refreshArtifacts() }
        }
    }

    // MARK: barra superior

    private var topBar: some View {
        GlassEffectContainer(spacing: 16) {
            HStack {
                GlassIconButton(icon: .menu, label: "Chats", id: "artifacts.menu") { store.openDrawer() }
                Spacer()
                HStack(spacing: 0) {
                    Button {
                        withAnimation(.snappy) {
                            searching.toggle()
                            if !searching { query = ""; searchFocused = false }
                        }
                    } label: {
                        CIcon(.search, size: 20)
                            .foregroundStyle(Color.omp.texto)
                            .frame(width: 52, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Buscar")
                    .accessibilityAddTraits(searching ? .isSelected : [])
                    .accessibilityIdentifier("artifacts.searchToggle")
                    Menu {
                        Button("Actualizar") { Task { await store.refreshArtifacts() } }
                        Button("Ajustes") { store.sheet = .settings }
                    } label: {
                        CIcon(.ellipsis, size: 20)
                            .foregroundStyle(Color.omp.texto)
                            .frame(width: 52, height: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("Más")
                    .accessibilityIdentifier("artifacts.more")
                }
                .glassEffect(.ompButton, in: .capsule)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .padding(.bottom, 4)
    }

    private var searchField: some View {
        GlassEffectContainer {
            searchContent
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
        .transition(.opacity.combined(with: .move(edge: .top)))
    }

    private var searchContent: some View {
        HStack(spacing: 8) {
            CIcon(.search, size: 18).foregroundStyle(Color.omp.texto2).accessibilityHidden(true)
            TextField("Buscar", text: $query)
                .font(.claude(.body))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($searchFocused)
                // Asignar el foco en la misma transacción que inserta el campo no llega a aplicarse.
                .onAppear { searchFocused = true }
                .accessibilityLabel("Buscar artefactos")
                .accessibilityIdentifier("artifacts.search")
            if !query.isEmpty {
                Button { query = "" } label: {
                    CIcon(.xmark, size: 16).frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.omp.texto2)
                .accessibilityLabel("Borrar búsqueda")
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, query.isEmpty ? 14 : 0)
        .frame(minHeight: 48)
        .glassEffect(.regular, in: .capsule)
    }

    private var emptyView: some View {
        VStack(spacing: 12) {
            CIcon(query.isEmpty ? .artifacts : .search, size: 34)
                .foregroundStyle(Color.omp.texto2)
                .accessibilityHidden(true)
            Text(query.isEmpty ? "Aún no hay artefactos" : "Sin resultados")
                .font(.claude(.title3).weight(.semibold))
                .foregroundStyle(Color.omp.texto)
            Text(query.isEmpty ? "Los ficheros que omp escriba en tus conversaciones aparecerán aquí." : "Prueba con otro nombre o conversación.")
                .font(.claude(.subheadline))
                .foregroundStyle(Color.omp.texto2)
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 24)
        .padding(.vertical, 60)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("artifacts.empty")
    }

    private func errorView(_ message: String) -> some View {
        VStack(spacing: 12) {
            Text("No se han podido cargar los artefactos")
                .font(.claude(.title3).weight(.semibold))
                .foregroundStyle(Color.omp.texto)
            Text(message)
                .font(.claude(.subheadline))
                .foregroundStyle(Color.omp.texto2)
            Button {
                Task {
                    loading = true
                    await store.refreshArtifacts()
                    loading = false
                }
            } label: {
                HStack(spacing: 8) {
                    if loading { ProgressView().tint(Color.omp.sobreAcento) }
                    Text("Reintentar")
                }
                .font(.claude(.body).weight(.semibold))
                .foregroundStyle(Color.omp.sobreAcento)
                .frame(maxWidth: .infinity, minHeight: 52)
                .contentShape(Capsule())
                .glassEffect(.regular.tint(Color.omp.acento).interactive(), in: .capsule)
            }
            .buttonStyle(.plain)
            .disabled(loading)
            .padding(.top, 8)
            .accessibilityIdentifier("artifacts.retry")
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 20)
        .padding(.vertical, 60)
        .frame(maxWidth: .infinity)
    }
}

/// Compositor de la pestaña: con su propio estado para que teclear no recalcule la lista de tarjetas.
private struct ArtifactsComposer: View {
    @Environment(AppStore.self) private var store
    @State private var text = ""
    @State private var images: [Data] = []
    @State private var sending = false
    @State private var failure: String?

    var body: some View {
        Composer(text: $text, images: $images, placeholder: "Crea algo", sending: sending, onSend: { Task { await send() } })
            .alert("No se ha podido crear el chat", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
                Button("Vale", role: .cancel) {}
            } message: {
                Text(failure ?? "")
            }
            .sensoryFeedback(.error, trigger: failure)
    }

    /// El borrador se vacía antes de esperar (lo que se escriba mientras tanto no se pierde) y vuelve si falla.
    @MainActor private func send() async {
        let draft = Draft(text: text, images: images)
        guard !draft.isEmpty, !sending else { return }
        sending = true
        text = ""
        images = []
        defer { sending = false }
        do {
            try await store.startChat(draft: draft)
        } catch {
            text = text.isEmpty ? draft.text : draft.text + "\n" + text
            images = draft.images + images
            failure = error.localizedDescription
        }
    }
}

/// Extractos de contenido para las vistas previas: una petición por tarjeta, en memoria y acotada.
/// Guarda también los ficheros sin contenido (404) para no volver a pedirlos cada vez que la tarjeta aparece.
@MainActor private enum ArtifactPreviewCache {
    private static var excerpts: [String: String?] = [:]
    private static var order: [String] = []
    private static let maxFileSize = 512_000
    private static let maxChars = 600
    private static let maxEntries = 200

    private static func cacheKey(_ a: Artifact) -> String { "\(a.id)|\(a.updated)" }

    /// Respuesta inmediata si ya se conoce, para que la tarjeta no parpadee al volver a aparecer.
    static func cached(_ a: Artifact) -> String? {
        excerpts[cacheKey(a)] ?? nil
    }

    static func excerpt(for a: Artifact, api: API) async -> String? {
        let key = cacheKey(a)
        if let hit = excerpts[key] {
            order.removeAll { $0 == key }
            order.append(key)
            return hit
        }
        guard a.size <= maxFileSize else { return nil }
        let text: String?
        do {
            text = String(try await api.artifact(a).content.prefix(maxChars))
        } catch let e as APIError where e.status == 404 {
            text = nil
        } catch {
            return nil  // fallo pasajero: se vuelve a intentar la próxima vez
        }
        if excerpts.count >= maxEntries, !order.isEmpty { excerpts[order.removeFirst()] = nil }
        excerpts[key] = .some(text)
        order.append(key)
        return text
    }
}

private struct ArtifactCard: View {
    let artifact: Artifact
    @Environment(AppStore.self) private var store
    @State private var excerpt: String?

    init(artifact: Artifact) {
        self.artifact = artifact
        _excerpt = State(initialValue: ArtifactPreviewCache.cached(artifact))
    }

    private var session: String { cleanTitle(artifact.sessionTitle ?? "") }
    private var date: String {
        artifact.date.formatted(Calendar.current.isDateInToday(artifact.date)
            ? .dateTime.hour().minute() : .dateTime.day().month(.abbreviated))
    }
    private var kind: String {
        if isMarkdown(artifact.lang) { return "Markdown" }
        guard let lang = artifact.lang, !lang.isEmpty else { return "Archivo" }
        return lang.uppercased()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            preview
            VStack(alignment: .leading, spacing: 3) {
                Text(artifact.name)
                    .font(.claude(size: 18, weight: .semibold))
                    .foregroundStyle(Color.omp.texto)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text("\(kind) · \(date)")
                    .font(.claude(size: 15))
                    .foregroundStyle(Color.omp.texto2)
                    .lineLimit(1)
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 6)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.omp.elevada, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(Color.omp.separador, lineWidth: 1))
        .contentShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(artifact.name), \(session.isEmpty ? "" : session + ", ")\(date)")
        .accessibilityHint("Abrir artefacto")
    }

    private var preview: some View {
        ZStack(alignment: .topLeading) {
            Color.omp.fondo
            if let excerpt {
                Text(excerpt)
                    .font(.claudeMono(size: 9))
                    .foregroundStyle(Color.omp.texto2)
                    .lineLimit(14)
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
            } else {
                CIcon(icon(for: artifact.lang), size: 30)
                    .foregroundStyle(Color.omp.texto3)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(height: 180)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .animation(.easeOut(duration: 0.2), value: excerpt)
        // `updated` en la clave: si el agente reescribe el archivo, la vista previa se renueva.
        .task(id: "\(artifact.id)|\(artifact.updated)") {
            if let text = await ArtifactPreviewCache.excerpt(for: artifact, api: store.api), text != excerpt { excerpt = text }
        }
    }
}

/// Lo que se comparte: un archivo con su nombre (y como texto en los destinos que solo lo admiten).
private struct ArtifactFile: Transferable {
    let name: String
    let content: String

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .data) { file in
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let url = dir.appendingPathComponent(file.name)
            try Data(file.content.utf8).write(to: url)
            return SentTransferredFile(url)
        }
        ProxyRepresentation(exporting: \.content)
    }
}

// MARK: - Detalle

struct ArtifactDetailView: View {
    let artifact: Artifact
    @Environment(AppStore.self) private var store
    @State private var content: ArtifactContent?
    /// El texto que se pinta: el principio del archivo si es enorme.
    @State private var shown = ""
    @State private var truncated = false
    @State private var error: String?
    @State private var copied = 0
    @State private var copiedFlash = false

    var body: some View {
        Group {
            if let content {
                VStack(spacing: 0) {
                    if truncated {
                        Text("Se muestra solo el principio del archivo. Compártelo para verlo entero.")
                            .font(.claude(size: 13))
                            .foregroundStyle(Color.omp.texto2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 20)
                            .padding(.vertical, 8)
                            .accessibilityIdentifier("artifact.truncated")
                    }
                    if isMarkdown(content.lang ?? artifact.lang) {
                        ScrollView {
                            Markdown(shown)
                                .markdownTheme(.omp)
                                .textSelection(.enabled)
                                .padding(.horizontal, 20)
                                .padding(.vertical, 12)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    } else {
                        CodeText(text: shown)
                    }
                }
            } else if let error {
                VStack(spacing: 12) {
                    Text("No se ha podido abrir el artefacto")
                        .font(.claude(.title3).weight(.semibold))
                        .foregroundStyle(Color.omp.texto)
                    Text(error).font(.claude(.subheadline)).foregroundStyle(Color.omp.texto2)
                    Button("Reintentar") { Task { await load() } }
                        .font(.claude(.body).weight(.semibold))
                        .foregroundStyle(Color.omp.acentoTexto)
                        .frame(minHeight: 44)
                        .accessibilityIdentifier("artifact.retry")
                }
                .multilineTextAlignment(.center)
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView()
                    .tint(.omp.acento)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityLabel("Cargando artefacto")
            }
        }
        .ompScreen()
        .navigationTitle(artifact.name)
        .navigationSubtitle(shortPath(artifact.path))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let content {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        UIPasteboard.general.string = content.content
                        copied += 1
                    } label: {
                        CIcon(copiedFlash ? .check : .copy, size: 20).foregroundStyle(Color.omp.texto)
                    }
                    .accessibilityLabel(copiedFlash ? "Copiado" : "Copiar")
                    .accessibilityIdentifier("artifact.copy")
                    ShareLink(item: ArtifactFile(name: artifact.name, content: content.content),
                              preview: SharePreview(artifact.name)) {
                        CIcon(.share, size: 20).foregroundStyle(Color.omp.texto)
                    }
                    .accessibilityLabel("Compartir")
                    .accessibilityIdentifier("artifact.share")
                }
            }
        }
        .sensoryFeedback(.success, trigger: copied)
        .animation(.snappy(duration: 0.2), value: copiedFlash)
        .safeAreaBar(edge: .bottom) { openButton }
        .task(id: artifact.id) { await load() }
        .task(id: copied) {
            guard copied > 0 else { return }
            copiedFlash = true
            try? await Task.sleep(for: .seconds(1.5))
            if !Task.isCancelled { copiedFlash = false }
        }
    }

    private var openButton: some View {
        Button {
            store.open(.session(id: artifact.sessionId, title: cleanTitle(artifact.sessionTitle ?? ""), draft: nil))
        } label: {
            HStack(spacing: 8) {
                CIcon(.bubble, size: 18)
                Text("Abrir conversación").font(.claude(.body).weight(.semibold))
            }
            .foregroundStyle(Color.omp.texto)
            .padding(.horizontal, 20)
            .frame(minHeight: 48)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .glassEffect(.ompButton, in: .capsule)
        .padding(.bottom, 8)
        .accessibilityIdentifier("artifact.openChat")
    }

    @MainActor private func load() async {
        error = nil
        do {
            let loaded = try await store.api.artifact(artifact)
            let big = loaded.content.count > maxDetailChars
            shown = big ? String(loaded.content.prefix(maxDetailChars)) : loaded.content
            truncated = big
            content = loaded
        } catch {
            // Salir de la pantalla cancela la petición: no es un fallo que enseñar.
            if error.isCancellation { return }
            self.error = error.localizedDescription
        }
    }
}

/// Código en mono con números de línea tenues y desplazamiento en ambos ejes.
/// Se parte en bloques de líneas dentro de un `LazyVStack`: solo se pintan los visibles.
private struct CodeText: View {
    private struct Chunk: Identifiable {
        let id: Int
        let numbers: String
        let code: String
    }

    private static let linesPerChunk = 150
    private let chunks: [Chunk]

    init(text: String) {
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        if text.hasSuffix("\n") { lines.removeLast() }
        // Los números van rellenos con espacios (fuente mono) para alinearse igual en todos los bloques.
        let width = String(max(lines.count, 1)).count
        chunks = stride(from: 0, to: max(lines.count, 1), by: Self.linesPerChunk).map { start in
            let slice = lines[start..<min(start + Self.linesPerChunk, lines.count)]
            let numbers = (start + 1..<start + 1 + max(slice.count, 1)).map {
                String(repeating: " ", count: width - String($0).count) + String($0)
            }
            return Chunk(id: start, numbers: numbers.joined(separator: "\n"), code: slice.joined(separator: "\n"))
        }
    }

    var body: some View {
        ScrollView([.horizontal, .vertical]) {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(chunks) { chunk in
                    HStack(alignment: .top, spacing: 14) {
                        Text(chunk.numbers)
                            .foregroundStyle(Color.omp.texto3)
                            .accessibilityHidden(true)
                        Text(chunk.code)
                            .foregroundStyle(Color.omp.texto)
                            .textSelection(.enabled)
                            .accessibilityIdentifier("artifact.content")
                    }
                    .font(.claudeMono(.footnote))
                    .fixedSize(horizontal: true, vertical: true)
                }
            }
            .padding(16)
        }
        // Un fichero corto, si no, queda centrado en vertical en mitad de la pantalla.
        .defaultScrollAnchor(.topLeading)
    }
}
