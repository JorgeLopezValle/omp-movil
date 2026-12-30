import Foundation

/// Trozo de una respuesta: Markdown normal o lo que omp añade por encima (`:::nota … :::`, `<img>` y diagramas).
indirect enum RichSegment: Equatable {
    case markdown(String)
    case image(src: String, alt: String)
    case diagram(kind: String, source: String)
    case box(kind: String, title: String, content: [RichSegment])
}

enum RichParser {
    private struct Frame {
        var colons = 0
        var kind = ""
        var title = ""
        var segments: [RichSegment] = []
        var lines: [Substring] = []

        mutating func flush() {
            let text = lines.joined(separator: "\n").trimmingCharacters(in: .newlines)
            if !text.trimmingCharacters(in: .whitespaces).isEmpty { segments.append(.markdown(text)) }
            lines = []
        }
    }

    /// Un bloque sin cerrar (respuesta a medio escribir) se cierra solo al final del texto.
    static func parse(_ text: String) -> [RichSegment] {
        guard text.contains(":::") || text.contains("<img") || text.contains("mermaid") || text.contains("svg")
        else { return [.markdown(text)] }
        var stack = [Frame()]
        var diagram: (kind: String, line: Int)?    // bloque ```mermaid o ```svg abierto y su línea dentro del marco
        var fence: (mark: Character, count: Int)?  // dentro de un bloque de código no se interpreta nada

        func close() {
            var done = stack.removeLast()
            done.flush()
            stack[stack.count - 1].segments.append(.box(kind: done.kind, title: done.title, content: done.segments))
        }

        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let t = line.trimmingCharacters(in: .whitespaces)
            if let mark = t.first, mark == "`" || mark == "~" {
                let count = t.prefix { $0 == mark }.count
                if let open = fence {
                    if open.mark == mark, count >= open.count, t.count == count {
                        fence = nil
                        // solo al cerrarse: a medio escribir no se puede dibujar y se ve como código
                        if let d = diagram {
                            diagram = nil
                            let source = stack[stack.count - 1].lines[(d.line + 1)...].joined(separator: "\n")
                            stack[stack.count - 1].lines.removeSubrange(d.line...)
                            stack[stack.count - 1].flush()
                            stack[stack.count - 1].segments.append(.diagram(kind: d.kind, source: source))
                            continue
                        }
                    }
                } else if count >= 3 {
                    fence = (mark, count)
                    let info = t.dropFirst(count).trimmingCharacters(in: .whitespaces).lowercased()
                    // con sangría va dentro de una lista: sacarlo la partiría
                    if info == "mermaid" || info == "svg", line.first == mark {
                        diagram = (info, stack[stack.count - 1].lines.count)
                    }
                }
            } else if fence == nil {
                let colons = t.prefix { $0 == ":" }.count
                let rest = t.dropFirst(colons).trimmingCharacters(in: .whitespaces)
                if colons >= 3, rest.isEmpty, stack.count > 1 {
                    // cierra el bloque abierto con los mismos dos puntos, y con él los que lleve dentro sin cerrar
                    let target = stack.lastIndex { $0.colons == colons } ?? stack.count - 1
                    while stack.count > target { close() }
                    continue
                }
                if colons >= 3, rest.first?.isLetter == true {
                    stack[stack.count - 1].flush()
                    let name = rest.prefix { $0.isLetter }
                    stack.append(Frame(colons: colons, kind: name.lowercased(),
                                       title: rest.dropFirst(name.count).trimmingCharacters(in: .whitespaces)))
                    continue
                }
                if t.hasPrefix("<img "), t.hasSuffix(">"), let src = attribute("src", in: t) {
                    stack[stack.count - 1].flush()
                    stack[stack.count - 1].segments.append(.image(src: src, alt: attribute("alt", in: t) ?? ""))
                    continue
                }
            }
            stack[stack.count - 1].lines.append(line)
        }
        while stack.count > 1 { close() }
        stack[0].flush()
        return stack[0].segments
    }

    private static func attribute(_ name: String, in tag: String) -> String? {
        guard let start = tag.range(of: " \(name)=\"") else { return nil }
        let value = tag[start.upperBound...].prefix { $0 != "\"" }
        return value.isEmpty ? nil : String(value).replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "&quot;", with: "\"")
    }
}
