import MarkdownUI
import SwiftUI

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
    @State private var text = ""
    @State private var images: [Data] = []
    @State private var sending = false
    @State private var failure: String?
    @FocusState private var searchFocused: Bool

    private var filtered: [Artifact] {
        store.artifacts.filter {
            query.isEmpty || "\($0.name) \($0.path) \(cleanTitle($0.sessionTitle ?? ""))".localizedCaseInsensitiveContains(query)
        }.sorted { $0.updated > $1.updated }
    }

    var body: some View {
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
                if store.artifacts.isEmpty, let error = store.artifactsError {
                    errorView(error)
                } else if !store.artifactsLoaded {
                    ProgressView()
                        .tint(.omp.acento)
                        .frame(maxWidth: .infinity, minHeight: 240)
                        .accessibilityLabel("Cargando artefactos")
                } else if filtered.isEmpty {
                    emptyView
                } else {
                    LazyVStack(spacing: 14) {
                        ForEach(filtered) { a in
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
        .safeAreaBar(edge: .bottom, spacing: 0) {
            Composer(text: $text, images: $images, placeholder: "Crea algo", onSend: { Task { await send() } })
        }
        .alert("No se ha podido crear el chat", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("Vale", role: .cancel) {}
        } message: {
            Text(failure ?? "")
        }
        .sensoryFeedback(.error, trigger: failure)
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
                            if searching { searchFocused = true } else { query = ""; searchFocused = false }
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
        HStack(spacing: 8) {
            CIcon(.search, size: 18).foregroundStyle(Color.omp.texto2).accessibilityHidden(true)
            TextField("Buscar", text: $query)
                .font(.claude(.body))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($searchFocused)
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
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
        .transition(.opacity.combined(with: .move(edge: .top)))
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
                Text("Reintentar")
                    .font(.claude(.body).weight(.semibold))
                    .foregroundStyle(Color.omp.sobreAcento)
                    .frame(maxWidth: .infinity, minHeight: 52)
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

    @MainActor private func send() async {
        let draft = Draft(text: text, images: images)
        guard !draft.isEmpty, !sending else { return }
        sending = true
        defer { sending = false }
        do {
            try await store.startChat(draft: draft)
            text = ""
            images = []
        } catch {
            failure = error.localizedDescription
        }
    }
}

/// Extractos de contenido para las vistas previas: una petición por tarjeta, en memoria y acotada.
@MainActor private enum ArtifactPreviewCache {
    private static var excerpts: [String: String] = [:]
    private static let maxFileSize = 512_000
    private static let maxChars = 600
    private static let maxEntries = 200

    static func excerpt(for a: Artifact, api: API) async -> String? {
        let key = "\(a.id)|\(a.updated)"
        if let hit = excerpts[key] { return hit }
        guard a.size <= maxFileSize, let content = try? await api.artifact(a) else { return nil }
        let text = String(content.content.prefix(maxChars))
        if excerpts.count >= maxEntries { excerpts.removeAll() }
        excerpts[key] = text
        return text
    }
}

private struct ArtifactCard: View {
    let artifact: Artifact
    @Environment(AppStore.self) private var store
    @State private var excerpt: String?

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
        .task(id: artifact.id) { excerpt = await ArtifactPreviewCache.excerpt(for: artifact, api: store.api) }
    }
}

// MARK: - Detalle

struct ArtifactDetailView: View {
    let artifact: Artifact
    @Environment(AppStore.self) private var store
    @State private var content: ArtifactContent?
    @State private var error: String?
    @State private var copied = 0

    var body: some View {
        Group {
            if let content {
                if isMarkdown(content.lang ?? artifact.lang) {
                    ScrollView {
                        Markdown(content.content)
                            .markdownTheme(.omp)
                            .textSelection(.enabled)
                            .padding(.horizontal, 20)
                            .padding(.vertical, 12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else {
                    CodeText(text: content.content)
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
                        CIcon(.copy, size: 20).foregroundStyle(Color.omp.texto)
                    }
                    .accessibilityLabel("Copiar")
                    .accessibilityIdentifier("artifact.copy")
                    ShareLink(item: content.content) {
                        CIcon(.share, size: 20).foregroundStyle(Color.omp.texto)
                    }
                    .accessibilityLabel("Compartir")
                    .accessibilityIdentifier("artifact.share")
                }
            }
        }
        .sensoryFeedback(.success, trigger: copied)
        .safeAreaBar(edge: .bottom) { openButton }
        .task(id: artifact.id) { await load() }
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
        }
        .buttonStyle(.plain)
        .glassEffect(.ompButton, in: .capsule)
        .padding(.bottom, 8)
        .accessibilityIdentifier("artifact.openChat")
    }

    @MainActor private func load() async {
        error = nil
        do {
            content = try await store.api.artifact(artifact)
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// Código en mono con números de línea tenues y desplazamiento en ambos ejes.
private struct CodeText: View {
    let text: String

    private var lines: Int {
        var n = text.split(separator: "\n", omittingEmptySubsequences: false).count
        if text.hasSuffix("\n") { n -= 1 }
        return max(n, 1)
    }

    private var trimmed: String { text.hasSuffix("\n") ? String(text.dropLast()) : text }

    var body: some View {
        ScrollView([.horizontal, .vertical]) {
            HStack(alignment: .top, spacing: 14) {
                Text((1...lines).map(String.init).joined(separator: "\n"))
                    .foregroundStyle(Color.omp.texto3)
                    .multilineTextAlignment(.trailing)
                    .accessibilityHidden(true)
                Text(trimmed)
                    .foregroundStyle(Color.omp.texto)
                    .textSelection(.enabled)
                    .accessibilityIdentifier("artifact.content")
            }
            .font(.claudeMono(.footnote))
            .fixedSize(horizontal: true, vertical: true)
            .padding(16)
        }
    }
}
