import SwiftUI

struct ModelPicker: View {
    let model: ChatModel
    @State private var all: [ModelInfo] = []
    @State private var query = ""
    @Environment(\.dismiss) private var dismiss

    private var groups: [String: [ModelInfo]] {
        let hits = all.filter { query.isEmpty || "\($0.name) \($0.id) \($0.provider)".localizedCaseInsensitiveContains(query) }
        return Dictionary(grouping: hits, by: \.provider)
    }

    var body: some View {
        NavigationStack {
            List {
                ForEach(groups.keys.sorted(), id: \.self) { provider in
                    Section(provider) {
                        ForEach(groups[provider] ?? []) { m in
                            Button {
                                Task { await model.setModel(m) }
                                dismiss()
                            } label: {
                                HStack {
                                    VStack(alignment: .leading) {
                                        Text(m.name)
                                        Text(m.id).font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if m.id == model.model.id && m.provider == model.model.provider {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                            .foregroundStyle(.primary)
                        }
                    }
                }
            }
            .overlay { if all.isEmpty { ProgressView() } }
            .searchable(text: $query)
            .navigationTitle("Modelo")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Cerrar") { dismiss() } }
            .task { all = await model.models() }
        }
    }
}

struct AskQuestion: Identifiable {
    let id: String
    let question: String
    let header: String?
    let options: [(label: String, detail: String?)]
    let multi: Bool
    let recommended: Int?

    init(_ j: JSON) {
        id = j["id"]?.stringValue ?? ""
        question = j["question"]?.stringValue ?? ""
        header = j["header"]?.stringValue
        options = (j["options"]?.arrayValue ?? []).map { (label: $0["label"]?.stringValue ?? "", detail: $0["description"]?.stringValue) }
        multi = j["multi"]?.boolValue ?? false
        recommended = j["recommended"]?.intValue
    }
}

/// Diálogos que omp pide a la app: select, confirm, input, editor y ask.
struct DialogSheet: View {
    let req: JSON
    let model: ChatModel
    @State private var text = ""
    @State private var picked: [String: Set<String>] = [:]
    @State private var custom: [String: String] = [:]

    private var method: String { req["method"]?.stringValue ?? "" }
    private var questions: [AskQuestion] { (req["questions"]?.arrayValue ?? []).map(AskQuestion.init) }

    var body: some View {
        NavigationStack {
            Form { content }
                .navigationTitle(method == "ask" ? "omp pregunta" : "omp")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancelar") { Task { await model.respond(["cancelled": true]) } }
                    }
                    if ["input", "editor", "ask"].contains(method) {
                        ToolbarItem(placement: .confirmationAction) { Button("Enviar") { submit() } }
                    }
                }
        }
        .interactiveDismissDisabled()
        .onAppear(perform: prefill)
    }

    @ViewBuilder private var content: some View {
        if let title = req["title"]?.stringValue, !title.isEmpty {
            Section { Text(title).font(.headline) }
        }
        switch method {
        case "select":
            let options = req["options"]?.arrayValue?.compactMap(\.stringValue) ?? []
            let details = req["optionDetails"]?.arrayValue ?? []
            Section {
                ForEach(Array(options.enumerated()), id: \.offset) { i, o in
                    Button { Task { await model.respond(["value": .string(o)]) } } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(o).foregroundStyle(.primary)
                            if i < details.count, let d = details[i]["description"]?.stringValue {
                                Text(d).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        case "confirm":
            if let m = req["message"]?.stringValue { Section { Text(m) } }
            Section {
                Button("Sí") { Task { await model.respond(["confirmed": true]) } }
                Button("No", role: .destructive) { Task { await model.respond(["confirmed": false]) } }
            }
        case "input", "editor":
            Section {
                TextField(req["placeholder"]?.stringValue ?? "", text: $text, axis: .vertical)
                    .lineLimit(method == "editor" ? 6...20 : 1...6)
            }
        case "ask":
            ForEach(questions) { q in
                Section {
                    Text(q.question).font(.headline)
                    ForEach(Array(q.options.enumerated()), id: \.offset) { _, o in
                        Button { toggle(q, o.label) } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(o.label).foregroundStyle(.primary)
                                    if let d = o.detail { Text(d).font(.caption).foregroundStyle(.secondary) }
                                }
                                Spacer()
                                if picked[q.id, default: []].contains(o.label) {
                                    Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                                }
                            }
                        }
                    }
                    TextField("Otra respuesta", text: Binding(get: { custom[q.id] ?? "" }, set: { custom[q.id] = $0 }),
                              axis: .vertical)
                } header: {
                    if let h = q.header { Text(h) }
                } footer: {
                    if q.multi { Text("Puedes marcar varias.") }
                }
            }
        default:
            EmptyView()
        }
    }

    private func prefill() {
        text = req["prefill"]?.stringValue ?? ""
        for q in questions where !q.multi {
            if let r = q.recommended, r < q.options.count { picked[q.id] = [q.options[r].label] }
        }
    }

    private func toggle(_ q: AskQuestion, _ label: String) {
        var set = picked[q.id, default: []]
        if q.multi {
            if set.contains(label) { set.remove(label) } else { set.insert(label) }
        } else {
            set = [label]
            custom[q.id] = ""
        }
        picked[q.id] = set
    }

    private func submit() {
        if method != "ask" {
            Task { await model.respond(["value": .string(text)]) }
            return
        }
        // omp exige una respuesta por pregunta, en orden; en las de una opción, o opción o texto libre.
        let answers: [JSON] = questions.map { q in
            let free = (custom[q.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let chosen = q.options.map(\.label).filter { picked[q.id, default: []].contains($0) }
            var a: [String: JSON] = ["id": .string(q.id)]
            a["selectedOptions"] = .array(q.multi || free.isEmpty ? chosen.map { .string($0) } : [])
            if !free.isEmpty { a["customInput"] = .string(free) }
            return .object(a)
        }
        Task { await model.respond(["answers": .array(answers)]) }
    }
}
