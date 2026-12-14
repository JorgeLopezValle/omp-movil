import Foundation

/// Valor JSON genérico: los frames RPC de omp son demasiado variados para Codable fijo.
enum JSON: Encodable, Hashable {
    case null, bool(Bool), number(Double), string(String), array([JSON]), object([String: JSON])

    /// Convierte lo que devuelve `JSONSerialization`; los booleanos se distinguen de los números por su tipo CF.
    private init(any o: Any) {
        switch o {
        case let s as String: self = .string(s)
        case let n as NSNumber:
            self = CFGetTypeID(n) == CFBooleanGetTypeID() ? .bool(n.boolValue) : .number(n.doubleValue)
        case let a as [Any]: self = .array(a.map(JSON.init(any:)))
        case let d as [String: Any]: self = .object(d.mapValues(JSON.init(any:)))
        default: self = .null
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let b): try c.encode(b)
        case .number(let n): try c.encode(n)
        case .string(let s): try c.encode(s)
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        }
    }

    subscript(key: String) -> JSON? {
        if case .object(let o) = self { return o[key] }
        return nil
    }

    var stringValue: String? { if case .string(let s) = self { return s }; return nil }
    var boolValue: Bool? { if case .bool(let b) = self { return b }; return nil }
    var doubleValue: Double? { if case .number(let n) = self { return n }; return nil }
    var intValue: Int? { doubleValue.flatMap { Int(exactly: $0.rounded(.towardZero)) } }
    var arrayValue: [JSON]? { if case .array(let a) = self { return a }; return nil }

    var pretty: String {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return (try? String(data: enc.encode(self), encoding: .utf8)) ?? ""
    }

    static func parse(_ data: Data) -> JSON? {
        (try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)).map(JSON.init(any:))
    }
}

extension JSON: ExpressibleByStringLiteral, ExpressibleByBooleanLiteral, ExpressibleByIntegerLiteral,
    ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral, ExpressibleByNilLiteral {
    init(stringLiteral v: String) { self = .string(v) }
    init(booleanLiteral v: Bool) { self = .bool(v) }
    init(integerLiteral v: Int) { self = .number(Double(v)) }
    init(arrayLiteral elements: JSON...) { self = .array(elements) }
    init(dictionaryLiteral elements: (String, JSON)...) { self = .object(Dictionary(elements) { $1 }) }
    init(nilLiteral: ()) { self = .null }
}

/// Texto de un `content` de omp (string o lista de bloques).
func textOf(_ content: JSON?) -> String {
    if let s = content?.stringValue { return s }
    return (content?.arrayValue ?? []).compactMap { $0["type"]?.stringValue == "text" ? $0["text"]?.stringValue : nil }
        .joined(separator: "\n")
}

/// Quita los iconos de Nerd Font (uso privado) que omp pone en los títulos.
func cleanTitle(_ s: String) -> String {
    let kept = s.unicodeScalars.filter { !(0xE000...0xF8FF).contains($0.value) && $0.value < 0xF0000 }
    return String(String.UnicodeScalarView(kept)).trimmingCharacters(in: .whitespaces)
}

/// Separa la etiqueta corta que omp pone delante del título: «DV: Arreglar…» → ("DV", "Arreglar…").
func splitTag(_ s: String) -> (tag: String?, text: String) {
    guard let r = s.range(of: ": "), !s[r.upperBound...].isEmpty,
          (2...8).contains(s.distance(from: s.startIndex, to: r.lowerBound)),
          s[..<r.lowerBound].allSatisfy({ $0.isUppercase || $0.isNumber }) else { return (nil, s) }
    return (String(s[..<r.lowerBound]), String(s[r.upperBound...]))
}
