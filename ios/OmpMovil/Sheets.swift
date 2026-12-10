import SwiftUI

struct ModelPicker: View {
    let model: ChatModel
    @State private var all: [ModelInfo] = []
    @State private var query = ""
    @State private var loading = true
    @Environment(\.dismiss) private var dismiss

    private var groups: [String: [ModelInfo]] {
        let hits = all.filter { query.isEmpty || "\($0.name) \($0.id) \($0.provider)".localizedCaseInsensitiveContains(query) }
        return Dictionary(grouping: hits, by: \.provider)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 8) {
                HStack(spacing: 10) {
                    CIcon(.search, size: 17)
                        .foregroundStyle(Color.omp.texto3)
                    TextField("Buscar modelo", text: $query)
                        .font(.claude(.body))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityLabel("Buscar modelo")
                        .accessibilityIdentifier("model-search")
                    if !query.isEmpty {
                        Button { query = "" } label: {
                            CIcon(.xmark, size: 13, weight: .semibold)
                                .foregroundStyle(Color.omp.texto3)
                                .frame(width: 32, height: 32)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Borrar búsqueda")
                    }
                }
                .padding(.leading, 14)
                .padding(.trailing, query.isEmpty ? 14 : 6)
                .frame(minHeight: 46)
                .background(Color.omp.elevada, in: Capsule())
                .padding(.horizontal, 16)
                .padding(.top, 4)

                if loading {
                    Spacer()
                    ProgressView("Cargando modelos")
                        .tint(Color.omp.texto2)
                        .foregroundStyle(Color.omp.texto2)
                        .accessibilityIdentifier("model-loading")
                    Spacer()
                } else if all.isEmpty {
                    ContentUnavailableView {
                        Label {
                            Text("Modelos no disponibles")
                        } icon: {
                            CIcon(.brain, size: 34)
                        }
                    } description: {
                        Text("No hay modelos disponibles o no se ha podido obtener la lista.")
                    }
                    .foregroundStyle(Color.omp.texto2)
                    .accessibilityIdentifier("model-unavailable")
                } else if groups.isEmpty {
                    ContentUnavailableView.search(text: query)
                        .foregroundStyle(Color.omp.texto2)
                        .accessibilityIdentifier("model-no-results")
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 8) {
                            ForEach(groups.keys.sorted(), id: \.self) { provider in
                                modelGroup(provider, models: groups[provider] ?? [])
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.bottom, 24)
                    }
                    .scrollDismissesKeyboard(.interactively)
                }
            }
            .foregroundStyle(Color.omp.texto)
            .navigationTitle("Modelo")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button { dismiss() } label: {
                        CIcon(.check, size: 18, weight: .semibold).foregroundStyle(Color.omp.texto)
                    }
                    .accessibilityLabel("Listo")
                    .accessibilityIdentifier("model-done")
                }
            }
            .task {
                all = await model.models()
                loading = false
            }
        }
        .tint(Color.omp.texto)
        .ompSheet()
    }

    private func modelGroup(_ provider: String, models: [ModelInfo]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(provider)
                .font(.claude(size: 14, weight: .medium))
                .foregroundStyle(Color.omp.texto3)
                .padding(.horizontal, 6)
                .padding(.top, 14)
                .padding(.bottom, 6)
                .accessibilityAddTraits(.isHeader)
            VStack(spacing: 0) {
                ForEach(Array(models.enumerated()), id: \.offset) { index, item in
                    let selected = item.id == model.model.id && item.provider == model.model.provider
                    if index > 0 {
                        Rectangle().fill(Color.omp.separador).frame(height: 0.5).padding(.leading, 16)
                    }
                    Button {
                        Task { await model.setModel(item) }
                        dismiss()
                    } label: {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.name)
                                    .font(.claude(size: 17, weight: selected ? .semibold : .regular))
                                    .foregroundStyle(Color.omp.texto)
                                Text(item.id)
                                    .font(.claudeMono(size: 12))
                                    .foregroundStyle(Color.omp.texto3)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 0)
                            if selected {
                                CIcon(.check, size: 18, weight: .semibold)
                                    .foregroundStyle(Color.omp.texto)
                                    .accessibilityHidden(true)
                            }
                        }
                        .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
                        .padding(.horizontal, 16)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(item.name), \(item.provider), \(item.id)")
                    .accessibilityAddTraits(selected ? [.isSelected] : [])
                    .accessibilityIdentifier("model-option-\(item.provider)-\(item.id)")
                }
            }
            .background(Color.omp.elevada, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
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
    @State private var initialized = false
    @FocusState private var focusedQuestion: String?

    private var method: String { req["method"]?.stringValue ?? "" }
    private var questions: [AskQuestion] { (req["questions"]?.arrayValue ?? []).map(AskQuestion.init) }
    private var canSubmit: Bool { method != "ask" || questions.allSatisfy(answered) }
    private var navigationTitle: String {
        switch method {
        case "ask": return "El agente pregunta"
        case "select": return "Elige una"
        case "confirm": return "Confirmar"
        default: return req["title"]?.stringValue ?? "omp"
        }
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                VStack(spacing: 0) {
                    if method == "ask" {
                        questionProgress { id in
                            focusedQuestion = nil
                            withAnimation { proxy.scrollTo(id, anchor: .top) }
                        }
                    }
                    ScrollView {
                        VStack(alignment: .leading, spacing: 20) {
                            content
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16)
                        .padding(.top, 8)
                        .padding(.bottom, 16)
                    }
                    .scrollDismissesKeyboard(.interactively)
                }
            }
            .foregroundStyle(Color.omp.texto)
            .navigationTitle(navigationTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { Task { await model.respond(["cancelled": true]) } } label: {
                        CIcon(.xmark, size: 18, weight: .semibold).foregroundStyle(Color.omp.texto)
                    }
                    .accessibilityLabel("Cancelar")
                    .accessibilityIdentifier("dialog-cancel")
                }
                if method == "ask" {
                    ToolbarItem(placement: .principal) {
                        VStack(spacing: 1) {
                            Text("El agente pregunta").font(.claude(size: 17, weight: .semibold))
                            Text("\(questions.count) \(questions.count == 1 ? "pregunta" : "preguntas")")
                                .font(.claude(.caption))
                                .foregroundStyle(Color.omp.texto2)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                if ["input", "editor", "ask"].contains(method) {
                    ToolbarItem(placement: .confirmationAction) {
                        Button { submit() } label: {
                            CIcon(.arrowUp, size: 18, weight: .semibold).foregroundStyle(Color.omp.texto)
                        }
                        .disabled(!canSubmit)
                        .accessibilityLabel("Enviar")
                        .accessibilityIdentifier(method == "ask" ? "ask-submit-toolbar" : "dialog-submit-toolbar")
                    }
                }
            }
            .safeAreaBar(edge: .bottom, spacing: 0) { footer }
        }
        .tint(Color.omp.texto)
        .ompSheet(glass: method == "select" || method == "confirm")
        .presentationDetents(method == "select" || method == "confirm" ? [.medium] : [.large])
        .interactiveDismissDisabled()
        .onAppear(perform: prefill)
    }

    @ViewBuilder private var content: some View {
        if method == "select" || method == "ask",
           let title = req["title"]?.stringValue, !title.isEmpty {
            Text(title)
                .font(.claude(size: 22, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
        }
        switch method {
        case "select":
            selectOptions
        case "confirm":
            VStack(spacing: 12) {
                CIcon(.shield, size: 24)
                    .foregroundStyle(Color.omp.aviso)
                    .frame(width: 52, height: 52)
                    .background(Color.omp.aviso.opacity(0.16), in: Circle())
                    .accessibilityHidden(true)
                if let title = req["title"]?.stringValue, !title.isEmpty {
                    Text(title).font(.claude(size: 19, weight: .semibold)).accessibilityAddTraits(.isHeader)
                }
                if let message = req["message"]?.stringValue {
                    Text(message).font(.claude(.subheadline)).foregroundStyle(Color.omp.texto2)
                }
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(22)
            .background(Color.omp.elevada, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        case "input", "editor":
            textInput
        case "ask":
            ForEach(Array(questions.enumerated()), id: \.offset) { index, question in
                if index > 0 {
                    Rectangle().fill(Color.omp.separador).frame(height: 0.5)
                }
                questionCard(question)
                    .id(question.id)
            }
        default:
            EmptyView()
        }
    }

    private var selectOptions: some View {
        let options = req["options"]?.arrayValue?.compactMap(\.stringValue) ?? []
        let details = req["optionDetails"]?.arrayValue ?? []
        return VStack(alignment: .leading, spacing: 10) {
            VStack(spacing: 0) {
                ForEach(Array(options.enumerated()), id: \.offset) { index, option in
                    if index > 0 {
                        Rectangle().fill(Color.omp.separador).frame(height: 0.5).padding(.leading, 16)
                    }
                    Button { Task { await model.respond(["value": .string(option)]) } } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(option)
                                .font(.claudeMono(.body))
                                .foregroundStyle(Color.omp.texto)
                            if index < details.count, let detail = details[index]["description"]?.stringValue {
                                Text(detail).font(.claude(.caption)).foregroundStyle(Color.omp.texto2)
                            }
                        }
                        .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("dialog-option-\(index)")
                }
            }
            .background(Color.omp.elevada, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            Text("Tocar una opción la envía al momento.")
                .font(.claude(.caption))
                .foregroundStyle(Color.omp.texto3)
                .padding(.horizontal, 16)
        }
    }

    private var textInput: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let message = req["message"]?.stringValue, !message.isEmpty {
                Text(message).font(.claude(.subheadline)).foregroundStyle(Color.omp.texto2)
            }
            if method == "editor" {
                ZStack(alignment: .topLeading) {
                    if text.isEmpty {
                        Text(req["placeholder"]?.stringValue ?? "")
                            .foregroundStyle(Color.omp.texto3)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 8)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                    TextEditor(text: $text)
                        .scrollContentBackground(.hidden)
                        .frame(minHeight: 220)
                        .accessibilityLabel(req["title"]?.stringValue ?? "Texto")
                        .accessibilityIdentifier("dialog-editor")
                }
                .font(.claudeMono(.subheadline))
                .padding(12)
                .background(Color.omp.elevada, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                Text("\(text.components(separatedBy: .newlines).count) líneas · \(text.count) caracteres")
                    .font(.claudeMono(.caption))
                    .foregroundStyle(Color.omp.texto3)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.horizontal, 8)
            } else {
                TextField(req["placeholder"]?.stringValue ?? "", text: $text, axis: .vertical)
                    .lineLimit(1...6)
                    .padding(16)
                    .background(Color.omp.elevada, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .accessibilityLabel(req["title"]?.stringValue ?? "Respuesta")
                    .accessibilityIdentifier("dialog-input")
            }
        }
    }

    private func questionProgress(scrollTo: @escaping (String) -> Void) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Array(questions.enumerated()), id: \.offset) { index, question in
                    Button { scrollTo(question.id) } label: {
                        HStack(spacing: 6) {
                            Text(question.header ?? "Pregunta \(index + 1)")
                            if answered(question) { CIcon(.check, size: 12, weight: .semibold) }
                        }
                        .font(.claude(size: 14, weight: .medium))
                        .padding(.horizontal, 14)
                        .frame(minHeight: 36)
                        .foregroundStyle(answered(question) ? Color.omp.fondo : Color.omp.texto)
                        .background(answered(question) ? Color.omp.texto : Color.omp.elevada, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(question.header ?? "Pregunta \(index + 1)")
                    .accessibilityValue(answered(question) ? "Respondida" : "Sin responder")
                    .accessibilityIdentifier("ask-question-\(question.id)")
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
    }

    private func questionCard(_ question: AskQuestion) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let header = question.header, !header.isEmpty {
                Text(header)
                    .font(.claude(size: 13, weight: .medium))
                    .foregroundStyle(Color.omp.texto2)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Color.omp.elevada, in: Capsule())
            }
            Text(question.question)
                .font(.claude(size: 20, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            Text(question.multi ? "Elige todas las que quieras" : "Elige una")
                .font(.claude(size: 14))
                .foregroundStyle(Color.omp.texto3)
                .padding(.bottom, 4)
            ForEach(Array(question.options.enumerated()), id: \.offset) { index, option in
                optionCard(question, index: index, label: option.label, detail: option.detail)
            }
            HStack(alignment: .top, spacing: 10) {
                CIcon(.pencil, size: 16)
                    .foregroundStyle(Color.omp.texto3)
                    .padding(.top, 1)
                TextField("Otra respuesta", text: customBinding(question), axis: .vertical)
                    .lineLimit(1...6)
                    .focused($focusedQuestion, equals: question.id)
                    .accessibilityLabel("Otra respuesta: \(question.question)")
                    .accessibilityIdentifier("ask-custom-\(question.id)")
            }
            .padding(14)
            .frame(minHeight: 52)
            .background(Color.omp.elevada, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }

    private func optionCard(_ question: AskQuestion, index: Int, label: String, detail: String?) -> some View {
        let selected = picked[question.id, default: []].contains(label)
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        return Button { withAnimation(.snappy(duration: 0.2)) { toggle(question, label) } } label: {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(label).font(.claude(size: 17, weight: .medium))
                        if question.recommended == index {
                            Text("Recomendada")
                                .font(.claude(size: 11, weight: .semibold))
                                .foregroundStyle(Color.omp.exito)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color.omp.exito.opacity(0.16), in: Capsule())
                        }
                    }
                    if let detail, !detail.isEmpty {
                        Text(detail).font(.claude(size: 15)).foregroundStyle(Color.omp.texto2)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                ZStack {
                    if selected {
                        CIcon(.check, size: 18, weight: .semibold).foregroundStyle(Color.omp.texto)
                    }
                }
                .frame(width: 24, height: 24)
                .accessibilityHidden(true)
            }
            .foregroundStyle(Color.omp.texto)
            .padding(14)
            .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
            .background(Color.omp.elevada, in: shape)
            .overlay {
                shape.strokeBorder(selected ? Color.omp.texto : .clear, lineWidth: 1.5)
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityLabel([label, detail, question.recommended == index ? "Recomendada" : nil].compactMap { $0 }.joined(separator: ". "))
        .accessibilityValue(selected ? "Seleccionada" : "No seleccionada")
        .accessibilityHint(question.multi ? "Permite seleccionar varias opciones" : "Selecciona una sola opción")
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .accessibilityIdentifier("ask-option-\(question.id)-\(index)")
    }

    @ViewBuilder private var footer: some View {
        if ["ask", "input", "editor", "confirm"].contains(method) {
            Group {
                if method == "confirm" {
                    HStack(spacing: 10) {
                        Button { Task { await model.respond(["confirmed": false]) } } label: {
                            Text("No")
                                .font(.claude(size: 17, weight: .semibold))
                                .frame(maxWidth: .infinity, minHeight: 52)
                                .foregroundStyle(Color.omp.texto)
                                .glassEffect(.ompButton, in: .capsule)
                                .contentShape(Capsule())
                        }
                        .accessibilityIdentifier("dialog-confirm-no")
                        Button { Task { await model.respond(["confirmed": true]) } } label: {
                            primaryLabel("Sí")
                        }
                        .accessibilityIdentifier("dialog-confirm-yes")
                    }
                    .buttonStyle(.plain)
                } else {
                    Button { submit() } label: {
                        primaryLabel(method == "ask" ? "Enviar respuestas" : "Enviar")
                    }
                    .buttonStyle(.plain)
                    .disabled(!canSubmit)
                    .opacity(canSubmit ? 1 : 0.45)
                    .accessibilityIdentifier(method == "ask" ? "ask-submit" : "dialog-submit")
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 8)
        }
    }

    /// Cápsula primaria naranja de Claude.
    private func primaryLabel(_ title: String) -> some View {
        Text(title)
            .font(.claude(size: 17, weight: .semibold))
            .frame(maxWidth: .infinity, minHeight: 52)
            .foregroundStyle(Color.white)
            .glassEffect(.regular.tint(Color.omp.marca).interactive(), in: .capsule)
            .contentShape(Capsule())
    }

    private func answered(_ question: AskQuestion) -> Bool {
        !picked[question.id, default: []].isEmpty ||
        !(custom[question.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func customBinding(_ question: AskQuestion) -> Binding<String> {
        Binding(get: { custom[question.id] ?? "" }, set: { value in
            custom[question.id] = value
            if !question.multi, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                picked[question.id] = []
            }
        })
    }

    private func prefill() {
        guard !initialized else { return }
        initialized = true
        text = req["prefill"]?.stringValue ?? ""
        for question in questions where !question.multi {
            if let recommended = question.recommended, recommended >= 0, recommended < question.options.count {
                picked[question.id] = [question.options[recommended].label]
            }
        }
    }

    private func toggle(_ question: AskQuestion, _ label: String) {
        var set = picked[question.id, default: []]
        if question.multi {
            if set.contains(label) { set.remove(label) } else { set.insert(label) }
        } else {
            set = [label]
            custom[question.id] = ""
        }
        picked[question.id] = set
    }

    private func submit() {
        guard canSubmit else { return }
        if method != "ask" {
            Task { await model.respond(["value": .string(text)]) }
            return
        }
        // omp exige una respuesta por pregunta, en orden; en las de una opción, o opción o texto libre.
        let answers: [JSON] = questions.map { question in
            let free = (custom[question.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let chosen = question.options.map(\.label).filter { picked[question.id, default: []].contains($0) }
            var answer: [String: JSON] = ["id": .string(question.id)]
            answer["selectedOptions"] = .array(question.multi || free.isEmpty ? chosen.map { .string($0) } : [])
            if !free.isEmpty { answer["customInput"] = .string(free) }
            return .object(answer)
        }
        Task { await model.respond(["answers": .array(answers)]) }
    }
}
