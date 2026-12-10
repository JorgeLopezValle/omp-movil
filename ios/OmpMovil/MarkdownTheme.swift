import MarkdownUI
import SwiftUI

extension Theme {
    static let omp = Theme()
        .text {
            FontFamily(.custom(Font.serifName))
            ForegroundColor(Color.omp.texto)
            FontSize(16)
        }
        .code {
            FontFamily(.custom(Font.monoName))
            FontSize(.em(0.88))
            ForegroundColor(Color.omp.acentoTexto)
            BackgroundColor(Color.omp.elevada)
        }
        .strong { FontWeight(.semibold) }
        .link { ForegroundColor(Color.omp.acento) }
        .heading1 { configuration in
            configuration.label
                .markdownMargin(top: 20, bottom: 8)
                .markdownTextStyle { FontWeight(.bold); FontSize(.em(1.375)) }
        }
        .heading2 { configuration in
            configuration.label
                .markdownMargin(top: 18, bottom: 8)
                .markdownTextStyle { FontWeight(.bold); FontSize(.em(1.25)) }
        }
        .heading3 { configuration in
            configuration.label
                .markdownMargin(top: 16, bottom: 6)
                .markdownTextStyle { FontWeight(.semibold); FontSize(.em(1.125)) }
        }
        .paragraph { configuration in
            configuration.label
                .relativeLineSpacing(.em(0.5))
                .markdownMargin(top: 0, bottom: 12)
        }
        .listItem { configuration in
            configuration.label.markdownMargin(top: .em(0.25))
        }
        .blockquote { configuration in
            HStack(spacing: 12) {
                Capsule().fill(Color.omp.acento.opacity(0.5)).frame(width: 3)
                configuration.label.markdownTextStyle { ForegroundColor(Color.omp.texto2) }
            }
            .markdownMargin(top: 0, bottom: 12)
        }
        .codeBlock { configuration in
            OmpCodeBlock(configuration: configuration)
        }
        .table { configuration in
            configuration.label
                .markdownTableBorderStyle(.init(color: Color.omp.separador))
                .markdownTableBackgroundStyle(.alternatingRows(Color.omp.superficie, Color.clear))
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .markdownMargin(top: 0, bottom: 14)
        }
        .tableCell { configuration in
            configuration.label
                .markdownTextStyle {
                    if configuration.row == 0 { FontWeight(.semibold) }
                    FontSize(.em(0.875))
                }
                .padding(.vertical, 9)
                .padding(.horizontal, 12)
        }
        .thematicBreak {
            Divider().overlay(Color.omp.separador)
                .markdownMargin(top: 16, bottom: 16)
        }
}

private struct OmpCodeBlock: View {
    let configuration: CodeBlockConfiguration
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(configuration.language ?? "código")
                    .font(.claudeMono(.caption))
                    .foregroundStyle(Color.omp.texto3)
                Spacer()
                Button {
                    UIPasteboard.general.string = configuration.content
                    copied = true
                } label: {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        .font(.claude(size: 13))
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.omp.texto2)
                .accessibilityLabel(copied ? "Código copiado" : "Copiar código")
                .accessibilityIdentifier("copy-code")
            }
            .padding(.leading, 14)
            .padding(.trailing, 6)
            .frame(minHeight: 44)
            Divider().overlay(Color.omp.separador)
            ScrollView(.horizontal) {
                configuration.label
                    .relativeLineSpacing(.em(0.4))
                    .markdownTextStyle {
                        FontFamily(.custom(Font.monoName))
                        FontSize(.em(0.78))
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    .textSelection(.enabled)
                    .padding(14)
            }
        }
        .background(Color.omp.codigoFondo, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.omp.separador)
        }
        .markdownMargin(top: 4, bottom: 14)
        .onChange(of: configuration.content) { copied = false }
    }
}
