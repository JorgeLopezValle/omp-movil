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
}

struct ToolGroupView: View {
    let entries: [ToolEntry]
    @State private var expanded = false
    @State private var open: Set<String> = []  // filas desplegadas; viven aquí para no perderse al pasar de una herramienta a un grupo

    private var running: Bool { entries.contains { $0.state?.running == true } }
    private var errors: Int { entries.filter { $0.state?.isError == true }.count }
    private var succeeded: Bool {
        entries.allSatisfy { entry in
            guard let state = entry.state else { return false }
            return !state.running && !state.isError
        }
    }
    private var visible: [ToolEntry] {
        expanded || entries.count == 1 ? entries : entries.filter { $0.state?.running == true || $0.state?.isError == true }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if entries.count > 1 {
                Button { withAnimation(.snappy(duration: 0.3)) { expanded.toggle() } } label: {
                    HStack(spacing: 10) {
                        if running {
                            ProgressView().controlSize(.small).frame(width: 20, height: 20)
                        } else {
                            CIcon(errors > 0 ? .xmark : .squares, size: 16)
                                .foregroundStyle(errors > 0 ? Color.omp.error : Color.omp.texto3)
                        }
                        Text("\(entries.count) herramientas")
                            .font(.claude(size: 15, weight: .medium))
                            .foregroundStyle(Color.omp.texto2)
                            .fixedSize(horizontal: true, vertical: false)
                        if errors > 0 {
                            Text("\(errors) con error")
                                .font(.claude(size: 13))
                                .foregroundStyle(Color.omp.error)
                                .lineLimit(1)
                        } else if !expanded {
                            Text(entries.map(\.name).joined(separator: " · "))
                                .font(.claude(size: 14))
                                .foregroundStyle(Color.omp.texto3)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        if succeeded {
                            CIcon(.check, size: 14)
                                .foregroundStyle(Color.omp.exito)
                        }
                        CIcon(.chevronRight, size: 12, weight: .semibold)
                            .foregroundStyle(Color.omp.texto3)
                            .rotationEffect(.degrees(expanded ? 90 : 0))
                    }
                    .padding(.horizontal, 12)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .background(Color.omp.superficie, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(entries.count) herramientas")
                .accessibilityValue(groupStatus)
                .accessibilityHint(expanded ? "Plegar herramientas" : "Desplegar herramientas")
                .accessibilityIdentifier("tools-group-\(entries.first?.id ?? "empty")")
            }
            ForEach(visible) { entry in
                ToolRow(entry: entry, expanded: Binding(
                    get: { open.contains(entry.id) },
                    set: { if $0 { open.insert(entry.id) } else { open.remove(entry.id) } }
                ))
                .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .top)))
            }
        }
        .animation(.snappy(duration: 0.3), value: expanded)
        .animation(.snappy(duration: 0.3), value: visible.map(\.id))
        .onChange(of: entries.count) { old, new in
            // la herramienta suelta que se estaba mirando no desaparece al convertirse en grupo
            if old == 1, new > 1, !open.isEmpty { expanded = true }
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

/// Fila compacta de una herramienta: icono, nombre y resumen de una línea; al tocarla se despliega en una tarjeta.
private struct ToolRow: View {
    let entry: ToolEntry
    @Binding var expanded: Bool

    private var failed: Bool { entry.state?.isError == true }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { withAnimation(.snappy(duration: 0.3)) { expanded.toggle() } } label: {
                HStack(spacing: 10) {
                    statusIcon.frame(width: 20, height: 20)
                    Text(entry.name)
                        .font(.claude(size: 15, weight: .medium))
                        .foregroundStyle(failed ? Color.omp.error : Color.omp.texto2)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                    if let summary = entry.summary {
                        Text(summary)
                            .font(.claude(size: 15))
                            .foregroundStyle(Color.omp.texto3)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    Spacer(minLength: 0)
                    CIcon(.chevronRight, size: 12, weight: .semibold)
                        .foregroundStyle(Color.omp.texto3)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                }
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(entry.name), \(entry.summary ?? "Herramienta")")
            .accessibilityValue("\(entry.status), \(expanded ? "desplegada" : "plegada")")
            .accessibilityHint("Mostrar u ocultar argumentos y salida")
            .accessibilityIdentifier("tool-\(entry.id)")
            if expanded {
                VStack(alignment: .leading, spacing: 12) {
                    ToolTextPreview(title: "Argumentos", text: entry.block.args?.pretty ?? entry.block.text)
                    if let state = entry.state {
                        if !state.output.isEmpty {
                            ToolTextPreview(title: "Salida", text: state.output, isError: state.isError)
                        } else {
                            Text(state.running ? "Esperando salida…" : "Sin salida")
                                .font(.claude(.footnote))
                                .foregroundStyle(Color.omp.texto3)
                        }
                    } else {
                        Text("Sin resultado disponible")
                            .font(.claude(.footnote))
                            .foregroundStyle(Color.omp.texto3)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 12)
                .transition(.opacity)
            } else if failed, let output = entry.state?.output, !output.isEmpty {
                // Los errores se ven sin desplegar.
                Text(output)
                    .font(.claudeMono(size: 12))
                    .foregroundStyle(Color.omp.error)
                    .lineLimit(3)
                    .padding(.leading, 42)
                    .padding(.trailing, 12)
                    .padding(.bottom, 10)
            }
        }
        .background(
            expanded ? Color.omp.superficie : (failed ? Color.omp.error.opacity(0.08) : Color.omp.superficie.opacity(0.7)),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    @ViewBuilder private var statusIcon: some View {
        if let state = entry.state, state.running {
            ProgressView().controlSize(.small).tint(Color.omp.texto2)
        } else if failed {
            CIcon(.xmark, size: 16, weight: .semibold).foregroundStyle(Color.omp.error)
        } else {
            CIcon(entry.icon, size: 16).foregroundStyle(Color.omp.texto3)
        }
    }
}

private struct ToolTextPreview: View {
    let title: String
    let text: String
    var isError = false
    @State private var showFull = false
    private let head: String     // las 12 primeras líneas
    private let lineCount: Int

    /// Se corta una sola vez: la salida de una herramienta en marcha puede ser enorme.
    init(title: String, text: String, isError: Bool = false) {
        self.title = title
        self.text = text
        self.isError = isError
        head = text.split(separator: "\n", maxSplits: 12, omittingEmptySubsequences: false).prefix(12).joined(separator: "\n")
        lineCount = text.utf8.reduce(1) { $1 == 10 ? $0 + 1 : $0 }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.claude(size: 13, weight: .medium))
                .foregroundStyle(Color.omp.texto3)
            ScrollView(.horizontal, showsIndicators: false) {
                Text(head)
                    .font(.claudeMono(size: 12))
                    .foregroundStyle(isError ? Color.omp.error : Color.omp.texto2)
                    .fixedSize(horizontal: true, vertical: true)
                    .textSelection(.enabled)
                    .padding(12)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.omp.codigoFondo, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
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
