import SwiftUI

struct ToolEntry: Identifiable {
    let id: String
    let block: Block
    let state: ToolState?

    var name: String { block.name ?? "herramienta" }
    var summary: String? {
        block.intent ?? block.args?["command"]?.stringValue ?? block.args?["path"]?.stringValue ?? block.args?["pattern"]?.stringValue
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
        VStack(alignment: .leading, spacing: 0) {
            if entries.count > 1 {
                Button { withAnimation(.snappy) { expanded.toggle() } } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "terminal")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Color.omp.acento)
                            .frame(width: 26, height: 26)
                            .background(Color.omp.veloAcento, in: Circle())
                        Text("\(entries.count) herramientas")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Color.omp.texto)
                            .fixedSize(horizontal: true, vertical: false)
                        if errors > 0 {
                            Text("\(errors) con error")
                                .font(.system(size: 12))
                                .foregroundStyle(Color.omp.error)
                                .lineLimit(1)
                        } else if !expanded {
                            Text(entries.map(\.name).joined(separator: " · "))
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundStyle(Color.omp.texto3)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        if succeeded {
                            Image(systemName: "checkmark")
                                .foregroundStyle(Color.omp.exito)
                        }
                        Image(systemName: "chevron.right")
                            .rotationEffect(.degrees(expanded ? 90 : 0))
                            .foregroundStyle(Color.omp.texto3)
                    }
                    .font(.system(size: 13, weight: .semibold))
                    .padding(.horizontal, 12)
                    .frame(minHeight: 46)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(entries.count) herramientas")
                .accessibilityValue(groupStatus)
                .accessibilityHint(expanded ? "Plegar herramientas" : "Desplegar herramientas")
                .accessibilityIdentifier("tools-group-\(entries.first?.id ?? "empty")")
            }
            ForEach(visible) { entry in
                if entries.count > 1 {
                    Divider().overlay(Color.omp.separador).padding(.horizontal, 12)
                }
                ToolRow(entry: entry)
            }
        }
        .background(Color.omp.superficie, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(running ? Color.omp.acento.opacity(0.3) : Color.omp.separador.opacity(0.55))
                .allowsHitTesting(false)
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

private struct ToolRow: View {
    let entry: ToolEntry
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { withAnimation(.snappy) { expanded.toggle() } } label: {
                HStack(spacing: 10) {
                    statusIcon.frame(width: 16)
                    Text(entry.name)
                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Color.omp.acentoTexto)
                    if let summary = entry.summary {
                        Text(summary)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(Color.omp.texto2)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                        .foregroundStyle(Color.omp.texto3)
                }
                .padding(.horizontal, 12)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(entry.name), \(entry.summary ?? "Herramienta")")
            .accessibilityValue("\(entry.status), \(expanded ? "desplegada" : "plegada")")
            .accessibilityHint("Mostrar u ocultar argumentos y salida")
            .accessibilityIdentifier("tool-\(entry.id)")
            if expanded {
                VStack(alignment: .leading, spacing: 10) {
                    ToolTextPreview(title: "Argumentos", text: entry.block.args?.pretty ?? entry.block.text)
                    if let state = entry.state {
                        if !state.output.isEmpty {
                            ToolTextPreview(title: "Salida", text: state.output, isError: state.isError)
                        } else {
                            Text(state.running ? "Esperando salida…" : "Sin salida")
                                .font(.caption)
                                .foregroundStyle(Color.omp.texto3)
                        }
                    } else {
                        Text("Sin resultado disponible")
                            .font(.caption)
                            .foregroundStyle(Color.omp.texto3)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 12)
            } else if entry.state?.isError == true, let output = entry.state?.output, !output.isEmpty {
                Text(output)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(Color.omp.error)
                    .lineLimit(2)
                    .padding(.leading, 38)
                    .padding(.trailing, 12)
                    .padding(.bottom, 10)
            }
        }
    }

    @ViewBuilder private var statusIcon: some View {
        if let state = entry.state {
            if state.running {
                ProgressView().controlSize(.small).tint(Color.omp.acento)
            } else {
                Image(systemName: state.isError ? "exclamationmark.circle" : "checkmark")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(state.isError ? Color.omp.error : Color.omp.exito)
            }
        } else {
            Image(systemName: "wrench.and.screwdriver")
                .font(.system(size: 12))
                .foregroundStyle(Color.omp.texto3)
        }
    }
}

private struct ToolTextPreview: View {
    let title: String
    let text: String
    var isError = false
    @State private var showFull = false

    private var lines: [Substring] { text.split(separator: "\n", omittingEmptySubsequences: false) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title.uppercased())
                .font(.system(size: 11, weight: .semibold))
                .tracking(0.4)
                .foregroundStyle(Color.omp.texto3)
            ScrollView(.horizontal) {
                Text(lines.prefix(12).joined(separator: "\n"))
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(isError ? Color.omp.error : Color.omp.texto2)
                    .fixedSize(horizontal: true, vertical: true)
                    .textSelection(.enabled)
                    .padding(12)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.omp.codigoFondo, in: RoundedRectangle(cornerRadius: 12))
            if lines.count > 12 {
                Button { showFull = true } label: {
                    Text("Ver todo (\(lines.count) líneas)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.omp.acento)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Ver salida completa de \(title.lowercased()), \(lines.count) líneas")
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
                    .font(.system(size: 13, design: .monospaced))
                    .foregroundStyle(Color.omp.texto)
                    .fixedSize(horizontal: true, vertical: true)
                    .textSelection(.enabled)
                    .padding(20)
                    .accessibilityIdentifier("full-output-text")
            }
            .accessibilityIdentifier("full-output")
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cerrar") { dismiss() }
                        .accessibilityIdentifier("full-output-close")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        UIPasteboard.general.string = text
                        copied = true
                    } label: {
                        Label(copied ? "Copiado" : "Copiar todo", systemImage: copied ? "checkmark" : "doc.on.doc")
                    }
                    .accessibilityLabel(copied ? "Contenido copiado" : "Copiar todo el contenido")
                    .accessibilityIdentifier("full-output-copy")
                }
            }
            .ompScreen()
        }
    }
}
