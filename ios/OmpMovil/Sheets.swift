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
            VStack(spacing: 4) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(Color.omp.texto2)
                        .accessibilityHidden(true)
                    TextField("Buscar modelo", text: $query)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityLabel("Buscar modelo")
                        .accessibilityIdentifier("model-search")
                }
                .padding(.horizontal, 12)
                .frame(minHeight: 40)
                .background(Color.omp.elevada, in: RoundedRectangle(cornerRadius: 14))
                .padding(.horizontal, 16)

                if loading {
                    Spacer()
                    ProgressView("Cargando modelos")
                        .tint(Color.omp.acento)
                        .foregroundStyle(Color.omp.texto2)
                        .accessibilityIdentifier("model-loading")
                    Spacer()
                } else if all.isEmpty {
                    ContentUnavailableView {
                        Label("Modelos no disponibles", systemImage: "cpu")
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
                        LazyVStack(alignment: .leading, spacing: 18) {
                            ForEach(groups.keys.sorted(), id: \.self) { provider in
                                modelGroup(provider, models: groups[provider] ?? [])
                            }
                        }
                        .padding(16)
                    }
                    .scrollDismissesKeyboard(.interactively)
                }
            }
            .foregroundStyle(Color.omp.texto)
            .background(Color.omp.superficie)
            .navigationTitle("Modelo")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Listo") { dismiss() }
                        .foregroundStyle(Color.omp.acentoTexto)
                        .accessibilityIdentifier("model-done")
                }
            }
            .toolbarBackground(Color.omp.superficie, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .task {
                all = await model.models()
                loading = false
            }
        }
        .tint(Color.omp.acentoTexto)
        .ompSheet()
    }

    private func modelGroup(_ provider: String, models: [ModelInfo]) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(provider)
                .font(.claudeMono(.caption))
                .foregroundStyle(Color.omp.texto3)
                .padding(.horizontal, 16)
                .accessibilityAddTraits(.isHeader)
            VStack(spacing: 0) {
                ForEach(Array(models.enumerated()), id: \.offset) { index, item in
                    let selected = item.id == model.model.id && item.provider == model.model.provider
                    if index > 0 {
                        Rectangle().fill(Color.omp.separador).frame(height: 1).padding(.leading, 16)
                    }
                    Button {
                        Task { await model.setModel(item) }
                        dismiss()
                    } label: {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.name)
                                    .font(.claude(.body).weight(selected ? .semibold : .regular))
                                    .foregroundStyle(Color.omp.texto)
                                Text(item.id)
                                    .font(.claudeMono(.caption))
                                    .foregroundStyle(Color.omp.texto2)
                            }
                            Spacer(minLength: 0)
                            if selected {
                                Image(systemName: "checkmark")
                                    .font(.claude(.body).weight(.semibold))
                                    .foregroundStyle(Color.omp.acentoTexto)
                                    .accessibilityHidden(true)
                            }
                        }
                        .frame(maxWidth: .infinity, minHeight: 42, alignment: .leading)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(item.name), \(item.provider), \(item.id)")
                    .accessibilityAddTraits(selected ? [.isSelected] : [])
                    .accessibilityIdentifier("model-option-\(item.provider)-\(item.id)")
                }
            }
            .background(Color.omp.elevada, in: RoundedRectangle(cornerRadius: 20))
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
                        .padding(16)
                    }
                    .scrollDismissesKeyboard(.interactively)
                }
            }
            .foregroundStyle(Color.omp.texto)
            .background(Color.omp.superficie)
            .navigationTitle(navigationTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancelar") { Task { await model.respond(["cancelled": true]) } }
                        .foregroundStyle(Color.omp.acentoTexto)
                        .accessibilityIdentifier("dialog-cancel")
                }
                if method == "ask" {
                    ToolbarItem(placement: .principal) {
                        VStack(spacing: 1) {
                            Text("El agente pregunta").font(.claude(.headline))
                            Text("\(questions.count) \(questions.count == 1 ? "pregunta" : "preguntas")")
                                .font(.claude(.caption))
                                .foregroundStyle(Color.omp.texto2)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                if ["input", "editor", "ask"].contains(method) {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Enviar") { submit() }
                            .foregroundStyle(Color.omp.acentoTexto)
                            .fontWeight(.semibold)
                            .disabled(!canSubmit)
                            .accessibilityIdentifier(method == "ask" ? "ask-submit-toolbar" : "dialog-submit-toolbar")
                    }
                }
            }
            .toolbarBackground(Color.omp.superficie, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .safeAreaInset(edge: .bottom, spacing: 0) { footer }
        }
        .tint(Color.omp.acentoTexto)
        .ompSheet()
        .presentationDetents(method == "select" || method == "confirm" ? [.medium] : [.large])
        .interactiveDismissDisabled()
        .onAppear(perform: prefill)
    }

    @ViewBuilder private var content: some View {
        if method == "select" || method == "ask",
           let title = req["title"]?.stringValue, !title.isEmpty {
            Text(title)
                .font(.claude(size: 19, weight: .bold))
                .accessibilityAddTraits(.isHeader)
        }
        switch method {
        case "select":
            selectOptions
        case "confirm":
            VStack(spacing: 12) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.claude(size: 24))
                    .foregroundStyle(Color.omp.aviso)
                    .frame(width: 48, height: 48)
                    .background(Color.omp.aviso.opacity(0.16), in: RoundedRectangle(cornerRadius: 16))
                    .accessibilityHidden(true)
                if let title = req["title"]?.stringValue, !title.isEmpty {
                    Text(title).font(.claude(.headline)).accessibilityAddTraits(.isHeader)
                }
                if let message = req["message"]?.stringValue {
                    Text(message).font(.claude(.subheadline)).foregroundStyle(Color.omp.texto2)
                }
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(22)
            .background(Color.omp.elevada, in: RoundedRectangle(cornerRadius: 28))
        case "input", "editor":
            textInput
        case "ask":
            ForEach(Array(questions.enumerated()), id: \.offset) { index, question in
                if index > 0 {
                    Rectangle().fill(Color.omp.separador).frame(height: 1)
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
                        Rectangle().fill(Color.omp.separador).frame(height: 1).padding(.leading, 16)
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
                        .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("dialog-option-\(index)")
                }
            }
            .background(Color.omp.elevada, in: RoundedRectangle(cornerRadius: 20))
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
                .background(Color.omp.elevada, in: RoundedRectangle(cornerRadius: 20))
                Text("\(text.components(separatedBy: .newlines).count) líneas · \(text.count) caracteres")
                    .font(.claudeMono(.caption))
                    .foregroundStyle(Color.omp.texto3)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.horizontal, 8)
            } else {
                TextField(req["placeholder"]?.stringValue ?? "", text: $text, axis: .vertical)
                    .lineLimit(1...6)
                    .padding(16)
                    .background(Color.omp.elevada, in: RoundedRectangle(cornerRadius: 18))
                    .accessibilityLabel(req["title"]?.stringValue ?? "Respuesta")
                    .accessibilityIdentifier("dialog-input")
            }
        }
    }

    private func questionProgress(scrollTo: @escaping (String) -> Void) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(Array(questions.enumerated()), id: \.offset) { index, question in
                    Button { scrollTo(question.id) } label: {
                        HStack(spacing: 5) {
                            Text(question.header ?? "Pregunta \(index + 1)")
                            if answered(question) { Image(systemName: "checkmark").accessibilityHidden(true) }
                        }
                        .font(.claude(.caption).weight(.semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .foregroundStyle(answered(question) ? Color.omp.sobreAcento : Color.omp.acentoTexto)
                        .background(answered(question) ? Color.omp.acento : Color.omp.veloAcento, in: Capsule())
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
                    .font(.claude(.caption).weight(.semibold))
                    .foregroundStyle(Color.omp.acentoTexto)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color.omp.veloAcento, in: Capsule())
            }
            Text(question.question)
                .font(.claude(size: 19, weight: .bold))
                .accessibilityAddTraits(.isHeader)
            Text(question.multi ? "Elige todas las que quieras" : "Elige una")
                .font(.claude(.caption))
                .foregroundStyle(Color.omp.texto3)
                .padding(.bottom, 4)
            ForEach(Array(question.options.enumerated()), id: \.offset) { index, option in
                optionCard(question, index: index, label: option.label, detail: option.detail)
            }
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "pencil")
                    .foregroundStyle(Color.omp.texto3)
                    .padding(.top, 2)
                    .accessibilityHidden(true)
                TextField("Otra respuesta", text: customBinding(question), axis: .vertical)
                    .lineLimit(1...6)
                    .focused($focusedQuestion, equals: question.id)
                    .accessibilityLabel("Otra respuesta: \(question.question)")
                    .accessibilityIdentifier("ask-custom-\(question.id)")
            }
            .padding(14)
            .frame(minHeight: 48)
            .background(Color.omp.elevada, in: RoundedRectangle(cornerRadius: 18))
        }
    }

    private func optionCard(_ question: AskQuestion, index: Int, label: String, detail: String?) -> some View {
        let selected = picked[question.id, default: []].contains(label)
        return Button { toggle(question, label) } label: {
            HStack(alignment: .top, spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: question.multi ? 7 : 11)
                        .fill(selected ? Color.omp.acento : .clear)
                    RoundedRectangle(cornerRadius: question.multi ? 7 : 11)
                        .strokeBorder(selected ? Color.omp.acento : Color.omp.texto3, lineWidth: 2)
                    if selected {
                        if question.multi {
                            Image(systemName: "checkmark")
                                .font(.claude(size: 13, weight: .bold))
                                .foregroundStyle(Color.omp.sobreAcento)
                        } else {
                            Circle().fill(Color.omp.sobreAcento).frame(width: 8, height: 8)
                        }
                    }
                }
                .frame(width: 22, height: 22)
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(label).font(.claude(.body).weight(.semibold))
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
                        Text(detail).font(.claude(.subheadline)).foregroundStyle(Color.omp.texto2)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .foregroundStyle(Color.omp.texto)
            .padding(14)
            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
            .background(selected ? Color.omp.veloAcento : Color.omp.elevada, in: RoundedRectangle(cornerRadius: 18))
            .overlay {
                RoundedRectangle(cornerRadius: 18)
                    .strokeBorder(selected ? Color.omp.acento : .clear, lineWidth: 1.5)
            }
            .contentShape(RoundedRectangle(cornerRadius: 18))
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
            VStack(spacing: 0) {
                Rectangle().fill(Color.omp.separador).frame(height: 1)
                if method == "confirm" {
                    HStack(spacing: 8) {
                        Button { Task { await model.respond(["confirmed": false]) } } label: {
                            Text("No")
                                .font(.claude(.body).weight(.semibold))
                                .frame(maxWidth: .infinity, minHeight: 48)
                                .foregroundStyle(Color.omp.texto)
                                .background(Color.omp.elevada, in: Capsule())
                        }
                        .accessibilityIdentifier("dialog-confirm-no")
                        Button { Task { await model.respond(["confirmed": true]) } } label: {
                            primaryLabel("Sí")
                        }
                        .accessibilityIdentifier("dialog-confirm-yes")
                    }
                    .buttonStyle(.plain)
                    .padding(16)
                } else {
                    Button { submit() } label: {
                        primaryLabel(method == "ask" ? "Enviar respuestas" : "Enviar")
                    }
                    .buttonStyle(.plain)
                    .disabled(!canSubmit)
                    .opacity(canSubmit ? 1 : 0.45)
                    .accessibilityIdentifier(method == "ask" ? "ask-submit" : "dialog-submit")
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                }
            }
            .background(Color.omp.superficie)
        }
    }

    private func primaryLabel(_ title: String) -> some View {
        Text(title)
            .font(.claude(.body).weight(.semibold))
            .frame(maxWidth: .infinity, minHeight: 52)
            .foregroundStyle(Color.omp.sobreAcento)
            .background(Color.omp.acento, in: Capsule())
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
