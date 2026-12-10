import MarkdownUI
import SwiftUI

/// Tema de las respuestas del agente: misma tipografía y ritmo que el texto de la app de Claude.
extension Theme {
    static let omp = Theme()
        .text {
            FontFamily(.custom(Font.sansName))
            ForegroundColor(Color.omp.texto)
            FontSize(17)
        }
        .code {
            FontFamily(.custom(Font.monoName))
            FontSize(.em(0.86))
            ForegroundColor(Color.omp.texto)
            BackgroundColor(Color.omp.elevada)
        }
        .strong { FontWeight(.semibold) }
        .link { ForegroundColor(Color.omp.acento) }
        .heading1 { configuration in
            configuration.label
                .relativeLineSpacing(.em(0.2))
                .markdownMargin(top: 22, bottom: 8)
                .markdownTextStyle { FontWeight(.semibold); FontSize(.em(1.3)) }
        }
        .heading2 { configuration in
            configuration.label
                .relativeLineSpacing(.em(0.2))
                .markdownMargin(top: 20, bottom: 8)
                .markdownTextStyle { FontWeight(.semibold); FontSize(.em(1.18)) }
        }
        .heading3 { configuration in
            configuration.label
                .relativeLineSpacing(.em(0.2))
                .markdownMargin(top: 16, bottom: 6)
                .markdownTextStyle { FontWeight(.semibold); FontSize(.em(1.06)) }
        }
        .heading4 { configuration in
            configuration.label
                .markdownMargin(top: 14, bottom: 6)
                .markdownTextStyle { FontWeight(.semibold) }
        }
        .paragraph { configuration in
            configuration.label
                .relativeLineSpacing(.em(0.3))
                .markdownMargin(top: 0, bottom: 14)
        }
        .list { configuration in
            configuration.label.markdownMargin(top: 0, bottom: 6)
        }
        .listItem { configuration in
            configuration.label.markdownMargin(top: .em(0.3))
        }
        .blockquote { configuration in
            HStack(spacing: 14) {
                Capsule().fill(Color.omp.texto3.opacity(0.55)).frame(width: 3)
                configuration.label.markdownTextStyle { ForegroundColor(Color.omp.texto2) }
            }
            .fixedSize(horizontal: false, vertical: true)
            .markdownMargin(top: 0, bottom: 14)
        }
        .codeBlock { configuration in
            OmpCodeBlock(configuration: configuration)
        }
        // Como en la app de Claude: filas separadas por una línea fina, sin rayas ni marco.
        .table { configuration in
            configuration.label
                .markdownTableBorderStyle(.init(.insideHorizontalBorders, color: Color.omp.separador, width: 1))
                .markdownTableBackgroundStyle(.clear)
                .markdownMargin(top: 0, bottom: 16)
        }
        .tableCell { configuration in
            configuration.label
                .markdownTextStyle {
                    if configuration.row == 0 { FontWeight(.semibold) }
                    FontSize(.em(0.94))
                }
                .padding(.vertical, 10)
                .padding(.trailing, 12)
        }
        .thematicBreak {
            Divider().overlay(Color.omp.separador)
                .markdownMargin(top: 18, bottom: 18)
        }
}

private struct OmpCodeBlock: View {
    let configuration: CodeBlockConfiguration
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(configuration.language ?? "código")
                    .font(.claudeMono(size: 12))
                    .foregroundStyle(Color.omp.texto3)
                Spacer(minLength: 0)
                Button {
                    UIPasteboard.general.string = configuration.content
                    copied = true
                } label: {
                    HStack(spacing: 4) {
                        CIcon(copied ? .check : .copy, size: 14)
                        Text(copied ? "Copiado" : "Copiar")
                            .font(.claude(size: 12, weight: .medium))
                    }
                    .foregroundStyle(Color.omp.texto2)
                    .padding(.horizontal, 8)
                    .frame(minHeight: 36)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(copied ? "Código copiado" : "Copiar código")
                .accessibilityIdentifier("copy-code")
            }
            .padding(.leading, 14)
            .padding(.trailing, 6)
            .frame(minHeight: 36)
            ScrollView(.horizontal, showsIndicators: false) {
                configuration.label
                    .relativeLineSpacing(.em(0.35))
                    .markdownTextStyle {
                        FontFamily(.custom(Font.monoName))
                        FontSize(.em(0.8))
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    .textSelection(.enabled)
                    .padding(.horizontal, 14)
                    .padding(.top, 2)
                    .padding(.bottom, 14)
            }
        }
        .background(Color.omp.codigoFondo, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.omp.separador.opacity(0.6))
        }
        .markdownMargin(top: 4, bottom: 16)
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(1.6))
            copied = false
        }
        .sensoryFeedback(.success, trigger: copied) { _, new in new }
        .onChange(of: configuration.content) { copied = false }
    }
}
