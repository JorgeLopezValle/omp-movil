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

/// Raíz de la pestaña Artefactos: ficheros que omp ha escrito, agrupados por fecha.
struct ArtifactsView: View {
    @Environment(AppStore.self) private var store
    @State private var query = ""
    @State private var loading = false

    private var filtered: [Artifact] {
        store.artifacts.filter {
            query.isEmpty || "\($0.name) \($0.path) \(cleanTitle($0.sessionTitle ?? ""))".localizedCaseInsensitiveContains(query)
        }.sorted { $0.updated > $1.updated }
    }

    private var groups: [(title: String, items: [Artifact])] {
        let calendar = Calendar.current
        let weekStart = calendar.dateInterval(of: .weekOfYear, for: Date())?.start ?? calendar.startOfDay(for: Date())
        var today: [Artifact] = []
        var week: [Artifact] = []
        var older: [Artifact] = []
        for a in filtered {
            if calendar.isDateInToday(a.date) { today.append(a) }
            else if a.date >= weekStart { week.append(a) }
            else { older.append(a) }
        }
        return [("Hoy", today), ("Esta semana", week), ("Anteriores", older)].filter { !$0.1.isEmpty }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                if !store.artifacts.isEmpty { searchField }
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
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(groups, id: \.title) { group in
                            Text(group.title)
                                .font(.claude(size: 15, weight: .medium))
                                .foregroundStyle(Color.omp.texto2)
                                .padding(.horizontal, 4)
                                .padding(.top, 16)
                                .padding(.bottom, 2)
                                .accessibilityAddTraits(.isHeader)
                            ForEach(group.items) { a in
                                Button { store.open(.artifact(a)) } label: { ArtifactRow(artifact: a) }
                                    .buttonStyle(.plain)
                                    .accessibilityIdentifier("artifact.\(a.id)")
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollDismissesKeyboard(.interactively)
        .refreshable { await store.refreshArtifacts() }
        .navigationTitle("Artefactos")
        .navigationBarTitleDisplayMode(.large)
        .ompScreen()
        .task { if !store.artifactsLoaded { await store.refreshArtifacts() } }
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            CIcon(.search, size: 18).foregroundStyle(Color.omp.texto2).accessibilityHidden(true)
            TextField("Buscar", text: $query)
                .font(.claude(.body))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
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
}

private struct ArtifactRow: View {
    let artifact: Artifact

    private var session: String { cleanTitle(artifact.sessionTitle ?? "") }
    private var date: String { artifact.date.formatted(.relative(presentation: .named)) }

    var body: some View {
        HStack(spacing: 14) {
            CIcon(icon(for: artifact.lang), size: 22)
                .foregroundStyle(Color.omp.texto2)
                .frame(width: 40, height: 40)
                .background(Color.omp.elevada, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(artifact.name)
                    .font(.claude(.callout).weight(.semibold))
                    .foregroundStyle(Color.omp.texto)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(session.isEmpty ? date : "\(session) · \(date)")
                    .font(.claude(.footnote))
                    .foregroundStyle(Color.omp.texto2)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            CIcon(.chevronRight, size: 14)
                .foregroundStyle(Color.omp.texto3)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(minHeight: 64)
        .claudeCard(radius: 16)
        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(artifact.name), \(session.isEmpty ? "" : session + ", ")\(date)")
        .accessibilityHint("Abrir artefacto")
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
