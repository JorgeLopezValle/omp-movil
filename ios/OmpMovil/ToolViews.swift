import SwiftUI

struct ToolEntry: Identifiable {
    let id: String
    let block: Block
    let state: ToolState?

    var name: String { block.name ?? "herramienta" }
    var summary: String? {
        block.intent ?? block.args?["command"]?.stringValue ?? block.args?["path"]?.stringValue ?? block.args?["pattern"]?.stringValue
    }
    /// Icono de la fuente de Claude según la herramienta (bash, read, edit, grep, fetch…).
    var icon: CI {
        let n = name.lowercased()
        if n.contains("bash") || n.contains("shell") || n.contains("exec") || n.contains("python") || n.contains("eval") { return .terminal }
        if n.contains("web") || n.contains("fetch") || n.contains("browser") || n.contains("http") || n.contains("url") { return .globe }
        if n.contains("grep") || n.contains("find") || n.contains("glob") || n.contains("search") || n.contains("recall") { return .search }
        if n.contains("todo") { return .check }
        if n.contains("edit") || n.contains("write") || n.contains("patch") || n.contains("replace") { return .pencil }
        if n.contains("read") { return .file }
        if n == "ls" || n.contains("dir") { return .folder }
        if n.contains("task") || n.contains("agent") { return .code }
        return .wrench
    }
    var status: String {
        guard let state else { return "Sin resultado" }
        if state.running { return "En ejecución" }
        return state.isError ? "Con error" : "Correcta"
    }

    /// Frase de la fila mientras corre («Ejecutando git status…»).
    var runningLabel: String { label(["Ejecutando", "Leyendo", "Buscando", "Editando", "Consultando"]) }
    /// Frase de la fila ya terminada («Ejecutó git status»).
    var doneLabel: String { label(["Ejecutó", "Leyó", "Buscó", "Editó", "Consultó"]) }

    /// La descripción de la herramienta si la trae; si no, «<verbo> <argumento principal>» (verbos: comando, lectura, búsqueda, edición, web).
    private func label(_ verbs: [String]) -> String {
        if let intent = block.intent, !intent.isEmpty { return intent }
        let arg = block.args?["command"]?.stringValue ?? block.args?["path"]?.stringValue ?? block.args?["pattern"]?.stringValue ?? ""
        let verb: String? = switch icon {
        case .terminal: verbs[0]
        case .file: verbs[1]
        case .search: verbs[2]
        case .pencil: verbs[3]
        case .globe: verbs[4]
        default: nil
        }
        let shown = icon == .file || icon == .pencil ? (arg as NSString).lastPathComponent : arg
        return [verb ?? name, shown].filter { !$0.isEmpty }.joined(separator: " ")
    }
}

/// Resumen en una frase de un grupo de herramientas («Ejecutó un comando, leyó 2 archivos»).
private enum ToolGroupSummary {
    static func text(_ entries: [ToolEntry]) -> String {
        var order: [CI] = []
        var counts: [CI: Int] = [:]
        for entry in entries {
            if counts[entry.icon] == nil { order.append(entry.icon) }
            counts[entry.icon, default: 0] += 1
        }
        let text = order.map { phrase($0, counts[$0] ?? 0) }.joined(separator: ", ")
        return text.prefix(1).uppercased() + text.dropFirst()
    }

    private static func phrase(_ icon: CI, _ n: Int) -> String {
        let one = n == 1
        switch icon {
        case .terminal: return one ? "ejecutó un comando" : "ejecutó \(n) comandos"
        case .file: return one ? "leyó un archivo" : "leyó \(n) archivos"
        case .search: return one ? "buscó en un sitio" : "buscó en \(n) sitios"
        case .pencil: return one ? "editó un archivo" : "editó \(n) archivos"
        case .globe: return one ? "consultó una página" : "consultó \(n) páginas"
        case .folder: return one ? "listó una carpeta" : "listó \(n) carpetas"
        case .code: return one ? "lanzó una tarea" : "lanzó \(n) tareas"
        case .check: return "actualizó la lista de tareas"
        default: return one ? "usó una herramienta" : "usó \(n) herramientas"
        }
    }
}

/// `start`: inicio del turno en curso; alimenta el contador de la fila en marcha.
struct ToolGroupView: View {
    let entries: [ToolEntry]
    var start: Date?
    @State private var expanded = false
    // La hoja guarda id e índice para leer la herramienta actualizada (salida en vivo, fin de ejecución) en cada refresco.
    // El id cambia cuando `toolcall_end` lo rellena o el mensaje `live-…` se sustituye: entonces cae al índice y, en último caso, a la última copia.
    @State private var detailId: String?
    @State private var detailIndex = 0
    @State private var detailSnapshot: ToolEntry?
    @State private var showDetail = false
    @State private var detent = PresentationDetent.medium

    /// En el grupo vivo, la última herramienta sin estado aún (argumentos llegando o reload en un comando largo) cuenta como en marcha.
    private var liveId: String? { start == nil ? nil : entries.last(where: { $0.state == nil })?.id }
    private func isRunning(_ entry: ToolEntry) -> Bool { entry.state?.running == true || entry.id == liveId }
    private var detailEntry: ToolEntry? {
        entries.first(where: { $0.id == detailId })
            ?? (entries.indices.contains(detailIndex) ? entries[detailIndex] : detailSnapshot)
    }

    private var running: Bool { entries.contains(where: isRunning) }
    private var errors: Int { entries.filter { $0.state?.isError == true }.count }
    private var succeeded: Bool {
        entries.allSatisfy { entry in
            guard let state = entry.state else { return false }
            return !state.running && !state.isError
        }
    }
    private var visible: [ToolEntry] {
        if expanded || entries.count == 1 { return entries }
        // en el grupo vivo la última se queda aunque acabe: quitarla y poner la siguiente hacía saltar el chat
        let lastId = start == nil ? nil : entries.last?.id
        return entries.filter { isRunning($0) || $0.state?.isError == true || $0.id == lastId }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if entries.count > 1 {
                Button { withAnimation(.snappy(duration: 0.3)) { expanded.toggle() } } label: {
                    HStack(spacing: 8) {
                        Text(ToolGroupSummary.text(entries))
                            .font(.claude(size: 16))
                            .foregroundStyle(Color.omp.texto2)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        if errors > 0 {
                            Text("\(errors) con error")
                                .font(.claude(size: 14))
                                .foregroundStyle(Color.omp.error)
                                .lineLimit(1)
                                .fixedSize()
                        }
                        CIcon(.chevronRight, size: 12, weight: .semibold)
                            .foregroundStyle(Color.omp.texto3)
                            .rotationEffect(.degrees(expanded ? 90 : 0))
                            .fixedSize()
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(entries.count) herramientas")
                .accessibilityValue(groupStatus)
                .accessibilityHint(expanded ? "Plegar herramientas" : "Desplegar herramientas")
                .accessibilityIdentifier("tools-group-\(entries.first?.id ?? "empty")")
            }
            ForEach(visible) { entry in
                ToolRow(entry: entry, start: start, live: entry.id == liveId) {
                    detailId = entry.id
                    detailIndex = entries.firstIndex(where: { $0.id == entry.id }) ?? 0
                    detailSnapshot = entry
                    detent = entry.state?.isError == true ? .large : .medium
                    showDetail = true
                }
                .transition(.opacity)
            }
        }
        .animation(.snappy(duration: 0.3), value: expanded)
        .animation(.snappy(duration: 0.3), value: visible.map(\.id))
        .sheet(isPresented: $showDetail) {
            if let entry = detailEntry {
                ToolDetailSheet(entry: entry)
                    .ompSheet(glass: true)
                    .presentationBackground(Color.omp.elevada)
                    .presentationDetents([.medium, .large], selection: $detent)
            }
        }
    }

    private var groupStatus: String {
        var parts = [expanded ? "Desplegado" : "Plegado"]
        if running { parts.append("En ejecución") }
        if errors > 0 { parts.append("\(errors) con error") }
        if succeeded { parts.append("Todas correctas") }
        if !running && errors == 0 && !succeeded { parts.append("Sin resultado confirmado") }
        return parts.joined(separator: ", ")
    }
}

/// Fila plana de una herramienta; al tocarla se abre su hoja de detalle. Solo un error conserva recuadro (y su salida a la vista).
private struct ToolRow: View {
    let entry: ToolEntry
    let start: Date?
    /// Herramienta viva que todavía no tiene estado: se pinta en marcha.
    let live: Bool
    let onOpen: () -> Void

    private var failed: Bool { entry.state?.isError == true }
    /// Primeras líneas con texto del error; las vacías dejaban un hueco en el recuadro.
    private var errorText: String {
        guard failed, let output = entry.state?.output else { return "" }
        return output.prefix(2000).split(whereSeparator: \.isNewline)
            .filter { !$0.allSatisfy(\.isWhitespace) }.prefix(3).joined(separator: "\n")
    }
    private var running: Bool { live || entry.state?.running == true }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: onOpen) {
                HStack(spacing: 12) {
                    if running { ThinkingDots(color: Color.omp.marca).frame(width: 24, height: 24) }
                    HStack(spacing: 8) {
                        Text(running ? entry.runningLabel : entry.doneLabel)
                            .font(.claude(size: 16))
                            .foregroundStyle(failed ? Color.omp.error : Color.omp.texto2)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .shimmer(running)
                        if running, let start {
                            TurnClock(start: start)
                                .font(.claude(size: 15))
                                .foregroundStyle(Color.omp.texto3)
                                .fixedSize()
                        }
                        CIcon(.chevronRight, size: 12, weight: .semibold)
                            .foregroundStyle(Color.omp.texto3)
                            .fixedSize()
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(entry.name), \(entry.summary ?? "Herramienta")")
            .accessibilityValue(entry.status)
            .accessibilityHint("Mostrar argumentos y salida")
            .accessibilityIdentifier("tool-\(entry.id)")
            if !errorText.isEmpty {
                Text(errorText)
                    .font(.claudeMono(size: 12))
                    .foregroundStyle(Color.omp.error)
                    .lineLimit(3)
                    .padding(.bottom, 10)
            }
        }
        .padding(.horizontal, failed ? 12 : 0)
        .background(Color.omp.error.opacity(failed ? 0.08 : 0), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

/// Hoja de detalle: descripción, comando (o argumentos) y salida, que sigue en vivo mientras la herramienta corre.
private struct ToolDetailSheet: View {
    let entry: ToolEntry
    @Environment(\.dismiss) private var dismiss

    private var title: String { entry.name.prefix(1).uppercased() + entry.name.dropFirst() }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Text(title)
                    .font(.claude(size: 17, weight: .semibold))
                    .lineLimit(1)
                    .padding(.horizontal, 60)
                    .accessibilityAddTraits(.isHeader)
                HStack {
                    GlassIconButton(icon: .xmark, label: "Cerrar detalle", id: "tool-detail-close") { dismiss() }
                    Spacer(minLength: 0)
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 14)
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if let intent = entry.block.intent, !intent.isEmpty {
                        Text(intent)
                            .font(.claude(size: 17, weight: .medium))
                            .padding(.bottom, 8)
                    }
                    if let command = entry.block.args?["command"]?.stringValue, !command.isEmpty {
                        ToolTextPreview(title: "Comando", text: command, mono: 13, copyId: "tool-detail-copy-command")
                    } else if !argsText.isEmpty {
                        ToolTextPreview(title: "Argumentos", text: argsText, mono: 13)
                    }
                    ToolTextPreview(title: "Salida", text: entry.state?.output ?? "", isError: entry.state?.isError == true,
                                    placeholder: placeholder, mono: 12, copyId: "tool-detail-copy-output")
                }
                .padding(.horizontal, 18)
                .padding(.top, 12)
                .padding(.bottom, 24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var argsText: String { entry.block.args?.pretty ?? entry.block.text }

    private var placeholder: String {
        guard let state = entry.state else { return "Sin resultado disponible" }
        return state.running ? "Ejecutando…" : "Sin salida"
    }
}

private struct ToolTextPreview: View {
    let title: String
    let text: String
    var isError = false
    var placeholder = ""
    var mono: CGFloat = 12
    var copyId: String?
    @State private var showFull = false
    @State private var copied = false
    private let head: String     // las 12 primeras líneas
    private let lineCount: Int

    /// Se corta una sola vez: la salida de una herramienta en marcha puede ser enorme.
    init(title: String, text: String, isError: Bool = false, placeholder: String = "", mono: CGFloat = 12, copyId: String? = nil) {
        self.title = title
        self.text = text
        self.isError = isError
        self.placeholder = placeholder
        self.mono = mono
        self.copyId = copyId
        head = text.split(separator: "\n", maxSplits: 12, omittingEmptySubsequences: false).prefix(12).joined(separator: "\n")
        lineCount = text.utf8.reduce(1) { $1 == 10 ? $0 + 1 : $0 }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                Text(title)
                    .font(.claude(size: 15))
                    .foregroundStyle(Color.omp.texto2)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                if let copyId, !text.isEmpty {
                    Button {
                        UIPasteboard.general.string = text
                        copied = true
                    } label: {
                        CIcon(copied ? .check : .copy, size: 18)
                            .foregroundStyle(copied ? Color.omp.exito : Color.omp.texto3)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(copied ? "Copiado" : "Copiar \(title.lowercased())")
                    .accessibilityIdentifier(copyId)
                }
            }
            .frame(minHeight: 44)
            Group {
                if text.isEmpty {
                    Text(placeholder)
                        .font(.claude(size: 16))
                        .foregroundStyle(Color.omp.texto2)
                } else {
                    Text(head)
                        .font(.claudeMono(size: mono))
                        .foregroundStyle(isError ? Color.omp.error : Color.omp.texto)
                        .textSelection(.enabled)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.omp.codigoFondo, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            if lineCount > 12 {
                Button { showFull = true } label: {
                    Text("Ver todo (\(lineCount) líneas)")
                        .font(.claude(size: 14, weight: .medium))
                        .foregroundStyle(Color.omp.texto)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Ver salida completa de \(title.lowercased()), \(lineCount) líneas")
                .accessibilityIdentifier("tool-show-full-\(title.lowercased())")
            }
        }
        .fullScreenCover(isPresented: $showFull) {
            ToolFullOutput(title: title, text: text)
                .ompSheet()
        }
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(1.5))
            copied = false
        }
    }
}

private struct ToolFullOutput: View {
    let title: String
    let text: String
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false

    var body: some View {
        NavigationStack {
            ScrollView([.horizontal, .vertical]) {
                Text(text)
                    .font(.claudeMono(size: 13))
                    .foregroundStyle(Color.omp.texto)
                    .fixedSize(horizontal: true, vertical: true)
                    .textSelection(.enabled)
                    .padding(20)
                    .accessibilityIdentifier("full-output-text")
            }
            // Una salida estrecha, si no, queda centrada en horizontal.
            .defaultScrollAnchor(.topLeading)
            .accessibilityIdentifier("full-output")
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { dismiss() } label: {
                        CIcon(.xmark, size: 18).foregroundStyle(Color.omp.texto)
                    }
                    .accessibilityLabel("Cerrar")
                    .accessibilityIdentifier("full-output-close")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        UIPasteboard.general.string = text
                        copied = true
                    } label: {
                        CIcon(copied ? .check : .copy, size: 18).foregroundStyle(Color.omp.texto)
                    }
                    .accessibilityLabel(copied ? "Contenido copiado" : "Copiar todo el contenido")
                    .accessibilityIdentifier("full-output-copy")
                }
            }
            .ompScreen()
        }
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(1.5))
            copied = false
        }
        .sensoryFeedback(.success, trigger: copied) { _, new in new }
    }
}
