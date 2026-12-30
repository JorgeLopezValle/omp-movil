import MarkdownUI
import QuickLook
import SwiftUI

/// De dónde salen las imágenes que una respuesta cita por ruta: la máquina del chat, relativas a su carpeta.
struct ChatFiles {
    let api: API
    let sessionId: String
    let machine: String?  // nil = el servidor
}

extension EnvironmentValues {
    @Entry var chatFiles: ChatFiles?
    /// Una imagen o un diagrama ha cambiado de alto al llegar: el chat se recoloca si estaba al final.
    @Entry var chatMediaLoaded: () -> Void = {}
}

/// Texto de una respuesta: Markdown más los avisos, desplegables, pestañas e imágenes de omp.
struct RichText: View {
    let segments: [RichSegment]

    init(_ text: String) { segments = RichParser.parse(text) }
    fileprivate init(segments: [RichSegment]) { self.segments = segments }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ForEach(Array(segments.enumerated()), id: \.offset) { _, segment in
                switch segment {
                case .markdown(let text):
                    Markdown(text).markdownTheme(.omp).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                case .image(let src, let alt):
                    ChatImage(src: src, alt: alt)
                case .diagram(let kind, let source):
                    DiagramView(kind: kind, source: source)
                case .box(let kind, let title, let content):
                    RichBox(kind: kind, title: title, content: content)
                }
            }
        }
    }
}

private func inline(_ s: String) -> AttributedString {
    (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
}

private struct RichBox: View {
    let kind: String
    let title: String
    let content: [RichSegment]
    @State private var expanded = false
    @State private var tab = 0

    private var callout: (name: String, symbol: String, color: Color)? {
        switch kind {
        case "note": return ("Nota", "info.circle", Color.omp.acentoTexto)
        case "tip": return ("Consejo", "lightbulb", Color.omp.exito)
        case "insight": return ("Idea", "sparkles", Color.omp.acentoTexto)
        case "important": return ("Importante", "exclamationmark.circle", Color.omp.marca)
        case "warning": return ("Atención", "exclamationmark.triangle", Color.omp.aviso)
        case "caution": return ("Cuidado", "exclamationmark.octagon", Color.omp.error)
        default: return nil
        }
    }

    private var tabs: [(title: String, content: [RichSegment])] {
        content.compactMap { segment -> (title: String, content: [RichSegment])? in
            guard case .box("tab", let title, let inner) = segment else { return nil }
            return (title: title, content: inner)
        }
    }

    var body: some View {
        if let callout {
            VStack(alignment: .leading, spacing: 8) {
                Label {
                    Text(title.isEmpty ? AttributedString(callout.name) : inline(title))
                } icon: {
                    Image(systemName: callout.symbol)
                }
                .font(.claude(size: 16, weight: .semibold))
                .foregroundStyle(callout.color)
                RichText(segments: content)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(callout.color.opacity(0.1), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("rich-\(kind)")
        } else if kind == "details" {
            VStack(alignment: .leading, spacing: 8) {
                Button { withAnimation(.snappy) { expanded.toggle() } } label: {
                    HStack(spacing: 8) {
                        CIcon(.chevronRight, size: 14).rotationEffect(.degrees(expanded ? 90 : 0))
                        Text(title.isEmpty ? "Detalles" : inline(title))
                            .font(.claude(size: 16, weight: .medium))
                            .multilineTextAlignment(.leading)
                    }
                    .foregroundStyle(Color.omp.texto2)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityValue(expanded ? "Desplegado" : "Plegado")
                .accessibilityIdentifier("rich-details")
                if expanded { RichText(segments: content).padding(.bottom, 14) }
            }
            .padding(.horizontal, 14)
            .claudeCard(radius: 14)
        } else if kind == "tabs", !tabs.isEmpty {
            let tabs = tabs
            let current = min(tab, tabs.count - 1)
            VStack(alignment: .leading, spacing: 12) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(tabs.indices, id: \.self) { i in
                            Button { tab = i } label: {
                                Text(inline(tabs[i].title))
                                    .font(.claude(size: 15, weight: .medium))
                                    .foregroundStyle(i == current ? Color.omp.sobreAcento : Color.omp.texto2)
                                    .padding(.horizontal, 14)
                                    .frame(minHeight: 36)
                                    .background(i == current ? Color.omp.acento : Color.omp.superficie, in: Capsule())
                                    .frame(minHeight: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(i == current ? .isSelected : [])
                        }
                    }
                }
                RichText(segments: tabs[current].content)
            }
        } else {
            // columnas, tarjetas, pasos, cifras…: en el ancho del móvil van una debajo de otra
            let card = ["card", "column", "tab"].contains(kind)
            VStack(alignment: .leading, spacing: 8) {
                if !title.isEmpty { Text(inline(title)).font(.claude(size: 16, weight: .semibold)) }
                RichText(segments: content)
            }
            .padding(card ? 14 : 0)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(card ? Color.omp.superficie : .clear, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }
}

/// Imagen de una respuesta: del servidor, de una URL o incrustada. Al tocarla se abre a pantalla completa con zoom.
private struct ChatImage: View {
    let src: String
    let alt: String
    @Environment(\.chatFiles) private var files
    @Environment(\.chatMediaLoaded) private var mediaLoaded
    @State private var image: UIImage?
    @State private var failed = false
    @State private var preview: URL?

    private static let cache = NSCache<NSString, UIImage>()

    var body: some View {
        Group {
            if let image {
                Button { open(image) } label: {
                    Image(uiImage: image).resizable().scaledToFit()
                        .frame(maxWidth: min(image.size.width, 600), maxHeight: 420)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("Ver a pantalla completa")
            } else if failed {
                Label(alt.isEmpty ? "Imagen no disponible" : alt, systemImage: "photo")
                    .font(.claude(size: 15))
                    .foregroundStyle(Color.omp.texto2)
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .claudeCard(radius: 14)
            } else {
                RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.omp.superficie)
                    .frame(height: 220)
                    .overlay { ProgressView() }
            }
        }
        .accessibilityLabel(alt.isEmpty ? "Imagen" : alt)
        .accessibilityIdentifier(failed ? "rich-image-failed" : "rich-image")
        .quickLookPreview($preview)
        .task(id: src) { await load() }
    }

    private func load() async {
        let key = "\(files?.sessionId ?? "")|\(src)" as NSString
        if let cached = Self.cache.object(forKey: key) { image = cached; return }
        defer { mediaLoaded() }
        do {
            let data = try await fetch()
            let decoded = await Task.detached(priority: .userInitiated) { UIImage(data: data)?.preparingForDisplay() }.value
            guard let decoded else { failed = true; return }
            Self.cache.setObject(decoded, forKey: key)
            image = decoded
        } catch {
            if !error.isCancellation { failed = true }
        }
    }

    private func fetch() async throws -> Data {
        if src.hasPrefix("data:") {
            guard let comma = src.firstIndex(of: ","), let data = Data(base64Encoded: String(src[src.index(after: comma)...]))
            else { throw APIError(message: "Imagen no válida") }
            return data
        }
        if src.hasPrefix("http://") || src.hasPrefix("https://"), let url = URL(string: src) {
            return try await URLSession.shared.data(from: url).0
        }
        guard let files else { throw APIError(message: "Imagen no disponible") }
        return try await files.api.image(files.sessionId, machine: files.machine, path: src)
    }

    private func open(_ image: UIImage) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("imagen-\(abs(src.hashValue)).png")
        if (try? image.pngData()?.write(to: url)) != nil { preview = url }
    }
}
