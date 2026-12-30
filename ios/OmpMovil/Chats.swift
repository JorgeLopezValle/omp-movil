import SwiftUI

// MARK: - Piezas comunes de este fichero

private extension View {
    /// Aviso simple con un único botón para errores de red.
    func failureAlert(_ title: String, message: Binding<String?>) -> some View {
        alert(title, isPresented: Binding(get: { message.wrappedValue != nil },
                                          set: { if !$0 { message.wrappedValue = nil } })) {
            Button("Vale", role: .cancel) {}
        } message: {
            Text(message.wrappedValue ?? "")
        }
    }
}

private func relativeDate(_ date: Date) -> String {
    date.formatted(.relative(presentation: .named))
}

private struct ChatsSearchField: View {
    @Binding var text: String
    let prompt: String
    let id: String

    var body: some View {
        HStack(spacing: 8) {
            CIcon(.search, size: 18).foregroundStyle(Color.omp.texto2).accessibilityHidden(true)
            TextField(prompt, text: $text)
                .font(.claude(size: 17))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .accessibilityIdentifier(id)
            if !text.isEmpty {
                Button { text = "" } label: {
                    CIcon(.xmark, size: 14).foregroundStyle(Color.omp.texto2).frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Borrar búsqueda")
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, text.isEmpty ? 14 : 0)
        .frame(minHeight: 44)
        .glassEffect(.regular, in: .capsule)
    }
}

// MARK: - Inicio (pestaña Chat)

struct HomeView: View {
    @Environment(AppStore.self) private var store
    @State private var text = ""
    @State private var images: [Data] = []
    @State private var sending = false
    @State private var failure: String?

    private var greeting: String {
        let hour = Calendar.current.component(.hour, from: Date())
        switch hour {
        case 6...13: return "Buenos días, Jorge"
        case 14...20: return "Buenas tardes, Jorge"
        default: return "Buenas noches, Jorge"
        }
    }

    /// La pasarela ya manda las conversaciones por fecha, de más reciente a más antigua.
    private var recents: [SessionInfo] { Array(store.sessions.prefix(3)) }

    var body: some View {
        ViewThatFits(in: .vertical) {
            center(showRecents: !recents.isEmpty)
            center(showRecents: false)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Inicio no tiene lista que arrastrar y Return mete un salto de línea: sin esto el teclado no
        // se podía cerrar. Un toque en el hueco o deslizar hacia abajo lo ocultan; los recientes siguen
        // respondiendo porque sus botones tienen prioridad sobre el toque del fondo.
        .contentShape(Rectangle())
        .onTapGesture { hideKeyboard() }
        .simultaneousGesture(DragGesture(minimumDistance: 20).onEnded {
            if $0.translation.height > 40 { hideKeyboard() }
        })
        .ompScreen()
        .safeAreaBar(edge: .bottom, spacing: 0) {
            Composer(text: $text, images: $images, placeholder: "Pregunta a Claude", sending: sending, onSend: { Task { await send() } })
                .padding(.horizontal, 12)
                .padding(.bottom, 4)
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                GlassIconButton(icon: .menu, label: "Chats", id: "home.chats") { store.openDrawer() }
            }
            .sharedBackgroundVisibility(.hidden)
            ToolbarItem(placement: .topBarTrailing) {
                GlassIconButton(icon: .gear, label: "Ajustes", id: "home.settings") { store.sheet = .settings }
            }
            .sharedBackgroundVisibility(.hidden)
        }
        .failureAlert("No se ha podido crear el chat", message: $failure)
        .sensoryFeedback(.error, trigger: failure) { _, new in new != nil }
    }

    private func center(showRecents: Bool) -> some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            VStack(spacing: 18) {
                SparkMark(size: 56)
                Text(greeting)
                    .font(.claudeSerif(size: 32))
                    .foregroundStyle(Color.omp.texto)
                    .multilineTextAlignment(.center)
                    .accessibilityIdentifier("home.greeting")
            }
            if showRecents {
                VStack(spacing: 8) {
                    ForEach(recents) { s in
                        Button {
                            store.open(.session(id: s.id, title: s.displayTitle, draft: nil))
                        } label: {
                            HStack(spacing: 8) {
                                TaggedTitle(title: s.displayTitle, size: 15, weight: .medium)
                                Spacer(minLength: 8)
                                Text(relativeDate(s.date))
                                    .font(.claude(size: 13))
                                    .foregroundStyle(Color.omp.texto3)
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 16)
                            .frame(minHeight: 44)
                            .contentShape(Capsule())
                            .glassEffect(.regular.interactive(), in: .capsule)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("home.recent.\(s.id)")
                    }
                }
                .padding(.horizontal, 24)
                .padding(.top, 28)
            }
            Spacer(minLength: 0)
        }
    }

    private func hideKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    @MainActor private func send() async {
        let draft = Draft(text: text, images: images)
        guard !draft.isEmpty, !sending else { return }
        sending = true
        // El compositor se vacía al enviar para poder seguir escribiendo; si falla, vuelve lo enviado.
        text = ""
        images = []
        defer { sending = false }
        do {
            try await store.startChat(draft: draft)
        } catch {
            text = text.isEmpty ? draft.text : draft.text + "\n" + text
            images = draft.images + images
            if !error.isCancellation { failure = error.localizedDescription }
        }
    }
}

// MARK: - Cajón lateral de chats

/// Cajón que abre el ☰ de Inicio y de Code: la pantalla principal se desplaza a la derecha (ver `MainView`).
struct ChatsDrawer: View {
    @Environment(AppStore.self) private var store
    @State private var query = ""
    @State private var expanded = false
    @State private var retrying = false
    @State private var failure: String?
    /// Chat que se va a cerrar, pendiente de confirmar.
    @State private var closing: SessionInfo?
    @State private var closed = 0
    @FocusState private var searching: Bool

    private static let collapsedCount = 9
    private let margin: CGFloat = 24

    private var filtered: [SessionInfo] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return store.sessions.filter {
            q.isEmpty || "\($0.displayTitle) \($0.preview ?? "") \($0.cwd ?? "")".localizedStandardContains(q)
        }.sorted { $0.updated > $1.updated }
    }

    /// Chat abierto ahora en la pestaña visible: encabeza el cajón y no se repite en «Recientes».
    private var current: (id: String, title: String)? {
        guard case .session(let id, let title, _)? = store.path(store.tab).last else { return nil }
        return (id, title)
    }

    private var recentSource: [SessionInfo] {
        query.isEmpty ? filtered.filter { $0.id != current?.id } : filtered
    }

    private var recents: [SessionInfo] {
        expanded || !query.isEmpty ? recentSource : Array(recentSource.prefix(Self.collapsedCount))
    }

    var body: some View {
        VStack(spacing: 0) {
            Text("Claude")
                .font(.claudeSerif(size: 34))
                .foregroundStyle(Color.omp.texto)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, margin)
                .padding(.top, 12)
                .padding(.bottom, 8)
                .accessibilityAddTraits(.isHeader)
            content
            bottomBar
        }
        .frame(maxHeight: .infinity)
        .ompScreen()
        .failureAlert("No se ha podido cerrar el chat", message: $failure)
        .confirmationDialog("¿Cerrar la sesión?", isPresented: Binding(get: { closing != nil }, set: { if !$0 { closing = nil } }),
                            titleVisibility: .visible, presenting: closing) { s in
            Button("Cerrar", role: .destructive) { Task { await close(s) } }
        } message: { Text($0.displayTitle) }
        .sensoryFeedback(.success, trigger: closed)
    }

    @ViewBuilder private var content: some View {
        if !store.sessionsLoaded {
            ProgressView("Cargando chats…")
                .tint(.omp.acento)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if store.sessions.isEmpty, let error = store.sessionsError {
            ScrollView { offlineView(error) }
                .refreshable { await store.refreshSessions() }
        } else {
            list
        }
    }

    private var list: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if let error = store.sessionsError {
                    connectionBanner(error)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 8)
                }
                if query.isEmpty, let current {
                    navRow("drawer.current", action: { store.drawerOpen = false }) {
                        CIcon(.bubble, size: 22).frame(width: 24)
                        Text(current.title).lineLimit(1)
                    }
                }
                sectionTitle("Recientes")
                if recents.isEmpty && (!query.isEmpty || current == nil) {
                    Text(query.isEmpty ? "Sin chats" : "No hay resultados para “\(query)”")
                        .font(.claude(size: 17))
                        .foregroundStyle(Color.omp.texto3)
                        .padding(.horizontal, margin)
                        .padding(.vertical, 12)
                }
                ForEach(recents) { sessionRow($0) }
                if query.isEmpty && recentSource.count > Self.collapsedCount {
                    // Sin animar: insertar de golpe cientos de filas animadas congelaba el cajón.
                    Button {
                        expanded.toggle()
                    } label: {
                        Text(expanded ? "Mostrar menos" : "Mostrar más")
                            .font(.claude(size: 17))
                            .foregroundStyle(Color.omp.texto2)
                            .padding(.horizontal, margin)
                            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("drawer.more")
                }
                if query.isEmpty {
                    sectionTitle("Más")
                    tabRow(.projects, icon: .projectsOutline)
                    tabRow(.code, icon: .code)
                    tabRow(.artifacts, icon: .artifacts)
                }
            }
            .padding(.bottom, 16)
            // Solo las primeras filas: al expandir cambia el resto, pero ese cambio no se anima.
            .animation(.snappy, value: recents.prefix(Self.collapsedCount).map(\.id))
        }
        .scrollDismissesKeyboard(.interactively)
        .refreshable { await store.refreshSessions() }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.claude(size: 17, weight: .medium))
            .foregroundStyle(Color.omp.texto2)
            .padding(.horizontal, margin)
            .padding(.top, 28)
            .padding(.bottom, 4)
            .accessibilityAddTraits(.isHeader)
    }

    /// Fila de 48 pt con título de 19 pt; el icono es opcional y deja el texto alineado con el resto.
    private func navRow<Label: View>(_ id: String, action: @escaping () -> Void, @ViewBuilder label: () -> Label) -> some View {
        Button(action: action) {
            HStack(spacing: 16) { label() }
                .font(.claude(size: 19))
                .foregroundStyle(Color.omp.texto)
                .padding(.horizontal, margin)
                .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }

    private func tabRow(_ tab: AppTab, icon: CI) -> some View {
        navRow("drawer.tab.\(tab.rawValue)", action: { store.showRoot(tab) }) {
            CIcon(icon, size: 22).frame(width: 24)
            Text(tab.label)
        }
    }

    private func sessionRow(_ s: SessionInfo) -> some View {
        let note: String? = s.busy ? "Trabajando" : s.host?.inputRequired == true ? "Esperando respuesta" : nil
        return navRow("session.\(s.id)", action: { store.open(.session(id: s.id, title: s.displayTitle, draft: nil)) }) {
            TaggedTitle(title: s.displayTitle, size: 19)
            Spacer(minLength: 8)
            if s.busy {
                SparkMark(size: 16, working: true)
            } else if note != nil {
                Circle().fill(Color.omp.aviso).frame(width: 8, height: 8)
            }
        }
        .accessibilityLabel(note.map { "\(s.displayTitle), \($0)" } ?? s.displayTitle)
        .accessibilityHint("Abrir chat")
        .contextMenu {
            // Cerrar solo tiene efecto si hay un proceso: el agente RPC del servidor o un terminal de Herdr.
            if s.host?.closable == true || (s.host == nil && s.live) {
                Button(role: .destructive) { closing = s } label: {
                    Label("Cerrar", systemImage: "xmark")
                }
            }
        }
    }

    private var bottomBar: some View {
        let fill = Color.omp.texto.opacity(0.14)
        return HStack(spacing: 12) {
            Button { store.sheet = .settings } label: {
                CIcon(.gear, size: 22)
                    .foregroundStyle(Color.omp.texto)
                    .frame(width: 52, height: 52)
                    .background(fill, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Ajustes")
            .accessibilityIdentifier("sessions.settings")
            HStack(spacing: 0) {
                TextField("Buscar", text: $query, prompt: Text("Buscar").foregroundStyle(Color.omp.texto3))
                    .font(.claude(size: 19))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .focused($searching)
                    .accessibilityIdentifier("sessions.search")
                if !query.isEmpty {
                    Button { query = "" } label: {
                        CIcon(.xmark, size: 14).foregroundStyle(Color.omp.texto2).frame(width: 44, height: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Borrar búsqueda")
                }
            }
            .padding(.leading, 20)
            .padding(.trailing, query.isEmpty ? 20 : 4)
            .frame(height: 52)
            .background(fill, in: Capsule())
            Button { store.showRoot(.chat) } label: {
                CIcon(.pencil, size: 22)
                    .foregroundStyle(Color.omp.fondo)
                    .frame(width: 52, height: 52)
                    .background(Color.omp.texto, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Nuevo chat")
            .accessibilityIdentifier("sessions.new")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private func offlineView(_ message: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "wifi.slash")
                .font(.claude(size: 36))
                .foregroundStyle(Color.omp.texto2)
                .frame(width: 88, height: 88)
                .background(Color.omp.superficie, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
                .padding(.bottom, 8)
                .accessibilityHidden(true)
            Text("Estás sin conexión").font(.claude(size: 22, weight: .semibold))
            Text("No llego a tu servidor. Conéctate al wifi de casa o activa la VPN y vuelve a intentarlo.")
                .font(.claude(.subheadline)).foregroundStyle(Color.omp.texto2)
            Text(store.api.base.absoluteString)
                .font(.claudeMono(.caption)).foregroundStyle(Color.omp.texto2)
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(Color.omp.superficie, in: Capsule())
            Text(message).font(.claude(.footnote)).foregroundStyle(Color.omp.texto3)
                .textSelection(.enabled)
            Button {
                Task {
                    retrying = true
                    await store.refreshSessions()
                    retrying = false
                }
            } label: {
                HStack(spacing: 8) {
                    if retrying { ProgressView().tint(.omp.sobreAcento) }
                    else { CIcon(.retry, size: 18) }
                    Text(retrying ? "Conectando…" : "Reintentar")
                }
                .font(.claude(.body).weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 52)
                .foregroundStyle(Color.omp.sobreAcento)
                .contentShape(Capsule()).glassEffect(.regular.tint(Color.omp.acento).interactive(), in: .capsule)
            }
            .buttonStyle(.plain)
            .disabled(retrying)
            .accessibilityIdentifier("sessions.retry")
            .padding(.top, 12)
            Button { store.sheet = .settings } label: {
                Text("Ajustes del servidor").font(.claude(.body).weight(.semibold))
                    .foregroundStyle(Color.omp.texto)
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .contentShape(Capsule())
                    .glassEffect(.regular.interactive(), in: .capsule)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("sessions.offlineSettings")
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 20)
        .padding(.vertical, 24)
        .frame(maxWidth: .infinity)
    }

    private func connectionBanner(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Sin conexión · mostrando la última lista", systemImage: "wifi.slash")
                .font(.claude(.footnote).weight(.semibold)).foregroundStyle(Color.omp.aviso)
            Text(message).font(.claude(.footnote)).foregroundStyle(Color.omp.texto2)
            HStack {
                Button("Reintentar") { Task { await store.refreshSessions() } }
                Spacer()
                Button("Ajustes") { store.sheet = .settings }
            }
            .frame(minHeight: 44)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .claudeCard(radius: 16)
    }

    @MainActor private func close(_ s: SessionInfo) async {
        do {
            if let host = s.host { try await store.api.closeLive(host) } else { try await store.api.close(s.id) }
            closed += 1
            async let sessions: Void = store.refreshSessions()
            async let live: Void = store.refreshLive()
            _ = await (sessions, live)
        } catch {
            if !error.isCancellation { failure = error.localizedDescription }
        }
    }
}

/// Fila de chat: etiqueta, título, estado (trabajando, esperando, abierta en Herdr…), carpeta y fecha.
struct SessionRow: View {
    let s: SessionInfo

    private var status: String {
        if s.busy { return "Trabajando" }
        if s.host?.inputRequired == true { return "Esperando respuesta" }
        if let h = s.host { return "Abierta en Herdr · \(h.machine)" }
        if s.external { return "Abierta en otra terminal" }
        return s.live ? "Abierta aquí" : ""
    }

    private var statusColor: Color {
        if s.busy { return Color.omp.acentoTexto }
        if s.host?.inputRequired == true || s.external { return Color.omp.aviso }
        return Color.omp.exito
    }

    private var subtitle: String {
        [s.folder, relativeDate(s.date)].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                TaggedTitle(title: s.displayTitle, size: 17, weight: .medium, lines: 2)
                if !status.isEmpty {
                    Text(status)
                        .font(.claude(size: 14, weight: .medium))
                        .foregroundStyle(statusColor)
                        .lineLimit(1)
                }
                Text(subtitle)
                    .font(.claude(size: 14))
                    .foregroundStyle(Color.omp.texto2)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            marker
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(minHeight: 56)
        .background(s.busy ? Color.omp.veloAcento.opacity(0.35) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(s.displayTitle), \(subtitle)\(status.isEmpty ? "" : ", \(status)")")
        .accessibilityHint("Abrir chat")
    }

    @ViewBuilder private var marker: some View {
        if s.busy {
            SparkMark(size: 20, working: true)
        } else if s.host?.inputRequired == true {
            Circle().fill(Color.omp.aviso).frame(width: 8, height: 8)
        } else if s.host != nil || s.external {
            CIcon(.laptop, size: 18).foregroundStyle(s.external ? Color.omp.aviso : Color.omp.exito)
        } else if s.live {
            Circle().fill(Color.omp.exito).frame(width: 8, height: 8)
        }
    }
}

/// Título con la etiqueta de omp («DV:», «HA:») como cápsula delante del texto.
struct TaggedTitle: View {
    let title: String
    var size: CGFloat = 17
    var weight: Font.Weight = .regular
    var lines: Int? = 1

    var body: some View {
        let (tag, text) = splitTag(title)
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if let tag {
                Text(tag)
                    .font(.claude(size: 11, weight: .semibold))
                    .tracking(0.5)
                    .foregroundStyle(Color.omp.acentoTexto)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.omp.veloAcento, in: Capsule())
                    .fixedSize()
            }
            Text(text)
                .font(.claude(size: size, weight: weight))
                .foregroundStyle(Color.omp.texto)
                .lineLimit(lines)
                .multilineTextAlignment(.leading)
        }
    }
}

// MARK: - Proyectos (pestaña)

struct ProjectsView: View {
    @Environment(AppStore.self) private var store
    @State private var query = ""
    @State private var retrying = false

    private var filtered: [Project] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return store.projects.filter {
            q.isEmpty || "\($0.name) \($0.cwd)".localizedStandardContains(q)
        }
    }

    var body: some View {
        content
            .ompScreen()
            .navigationTitle("Proyectos")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { store.sheet = .newProject } label: {
                        CIcon(.plus, size: 20).foregroundStyle(Color.omp.texto)
                    }
                    .accessibilityLabel("Nuevo proyecto")
                    .accessibilityIdentifier("projects.new")
                }
            }
    }

    @ViewBuilder private var content: some View {
        if !store.sessionsLoaded {
            ProgressView("Cargando proyectos…")
                .tint(.omp.acento)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            let rows = filtered
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 12) {
                        if store.projects.isEmpty {
                            if let error = store.sessionsError { errorView(error) } else { emptyView }
                        } else {
                            ChatsSearchField(text: $query, prompt: "Buscar", id: "projects.search").id("top")
                            if rows.isEmpty {
                                Text("No hay resultados para “\(query)”")
                                    .font(.claude(.subheadline)).foregroundStyle(Color.omp.texto2)
                                    .padding(.top, 40)
                            }
                            ForEach(rows) { project in card(project) }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 20)
                    .animation(.snappy, value: rows.map(\.id))
                }
                .scrollDismissesKeyboard(.interactively)
                .refreshable { await store.refreshSessions() }
                // Tocar otra vez la pestaña Proyectos estando en su raíz sube la lista, como en iOS.
                .onChange(of: store.topTicks[.projects]) { withAnimation(.snappy) { proxy.scrollTo("top", anchor: .top) } }
            }
        }
    }

    private func card(_ p: Project) -> some View {
        Button { store.open(.project(p.cwd)) } label: {
            HStack(spacing: 14) {
                CIcon(.folder, size: 22)
                    .foregroundStyle(Color.omp.acentoTexto)
                    .frame(width: 44, height: 44)
                    .background(Color.omp.veloAcento, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(p.name)
                        .font(.claude(size: 17, weight: .medium))
                        .foregroundStyle(Color.omp.texto)
                        .lineLimit(1)
                    Text(shortPath(p.cwd))
                        .font(.claudeMono(size: 12))
                        .foregroundStyle(Color.omp.texto2)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text("\(p.sessions.count == 1 ? "1 chat" : "\(p.sessions.count) chats") · \(relativeDate(p.date))")
                        .font(.claude(size: 13))
                        .foregroundStyle(Color.omp.texto3)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                CIcon(.chevronRight, size: 14).foregroundStyle(Color.omp.texto3).accessibilityHidden(true)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .claudeCard(radius: 16)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("project.\(p.cwd)")
    }

    private var emptyView: some View {
        VStack(spacing: 12) {
            CIcon(.projectsOutline, size: 40).foregroundStyle(Color.omp.texto3).accessibilityHidden(true)
            Text("Sin proyectos").font(.claude(size: 20, weight: .semibold))
            Text("Los proyectos agrupan tus chats por carpeta de trabajo.")
                .font(.claude(.subheadline)).foregroundStyle(Color.omp.texto2)
            Button { store.sheet = .newProject } label: {
                Text("Nuevo proyecto")
                    .font(.claude(.body).weight(.semibold))
                    .foregroundStyle(Color.omp.sobreAcento)
                    .padding(.horizontal, 24)
                    .frame(minHeight: 48)
                    .contentShape(Capsule()).glassEffect(.regular.tint(Color.omp.acento).interactive(), in: .capsule)
            }
            .buttonStyle(.plain)
            .padding(.top, 4)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.top, 100)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("projects.empty")
    }

    private func errorView(_ message: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "wifi.slash").font(.claude(size: 36)).foregroundStyle(Color.omp.texto2)
                .accessibilityHidden(true)
            Text("No se han podido cargar los proyectos").font(.claude(size: 20, weight: .semibold))
            Text(message).font(.claude(.footnote)).foregroundStyle(Color.omp.texto3)
                .textSelection(.enabled)
            Button {
                Task {
                    retrying = true
                    await store.refreshSessions()
                    retrying = false
                }
            } label: {
                HStack(spacing: 8) {
                    if retrying { ProgressView().tint(.omp.sobreAcento) }
                    Text(retrying ? "Conectando…" : "Reintentar")
                }
                .font(.claude(.body).weight(.semibold))
                .foregroundStyle(Color.omp.sobreAcento)
                .padding(.horizontal, 24)
                .frame(minHeight: 48)
                .contentShape(Capsule()).glassEffect(.regular.tint(Color.omp.acento).interactive(), in: .capsule)
            }
            .buttonStyle(.plain)
            .disabled(retrying)
            .padding(.top, 4)
            .accessibilityIdentifier("projects.retry")
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.top, 100)
    }
}

// MARK: - Proyecto

struct ProjectView: View {
    let cwd: String
    @Environment(AppStore.self) private var store
    @State private var text = ""
    @State private var images: [Data] = []
    @State private var sending = false
    @State private var failure: String?

    private var name: String {
        let n = (cwd as NSString).lastPathComponent
        return n.isEmpty ? cwd : n
    }

    private var chats: [SessionInfo] {
        store.sessions.filter { $0.cwd == cwd }.sorted { $0.updated > $1.updated }
    }

    var body: some View {
        let rows = chats
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if rows.isEmpty {
                    Text("Aún no hay chats en este proyecto. Escribe abajo para empezar uno.")
                        .font(.claude(.subheadline))
                        .foregroundStyle(Color.omp.texto2)
                        .padding(.horizontal, 20)
                        .padding(.top, 24)
                } else {
                    SectionHeader("Chats")
                    ForEach(rows) { s in
                        Button {
                            store.open(.session(id: s.id, title: s.displayTitle, draft: nil), in: .projects)
                        } label: {
                            SessionRow(s: s)
                        }
                        .buttonStyle(.plain)
                        .padding(.horizontal, 4)
                        .accessibilityIdentifier("session.\(s.id)")
                    }
                }
            }
            .padding(.bottom, 12)
            .animation(.snappy, value: rows.map(\.id))
        }
        .scrollDismissesKeyboard(.interactively)
        .refreshable { await store.refreshSessions() }
        .ompScreen()
        .safeAreaBar(edge: .bottom, spacing: 0) {
            Composer(text: $text, images: $images, placeholder: "Escribe a Claude…", sending: sending, onSend: { Task { await send() } })
                .padding(.horizontal, 12)
                .padding(.bottom, 4)
        }
        .navigationTitle(name)
        .navigationSubtitle(shortPath(cwd))
        .navigationBarTitleDisplayMode(.inline)
        .failureAlert("No se ha podido crear el chat", message: $failure)
        .sensoryFeedback(.error, trigger: failure) { _, new in new != nil }
    }

    @MainActor private func send() async {
        let draft = Draft(text: text, images: images)
        guard !draft.isEmpty, !sending else { return }
        sending = true
        // El compositor se vacía al enviar para poder seguir escribiendo; si falla, vuelve lo enviado.
        text = ""
        images = []
        defer { sending = false }
        do {
            try await store.startChat(cwd: cwd, draft: draft, in: .projects)
        } catch {
            text = text.isEmpty ? draft.text : draft.text + "\n" + text
            images = draft.images + images
            if !error.isCancellation { failure = error.localizedDescription }
        }
    }
}

// MARK: - Nuevo proyecto / chat en una carpeta

struct NewSessionView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var cwd = chatFolder
    @State private var creating = false
    @State private var error: String?
    @FocusState private var folderFocused: Bool

    private var recent: [String] {
        var seen = Set<String>()
        return store.sessions.sorted { $0.updated > $1.updated }.compactMap(\.cwd)
            .filter { !$0.isEmpty && seen.insert($0).inserted }.prefix(15).map { $0 }
    }

    private var trimmed: String { cwd.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Carpeta de trabajo")
                        .font(.claude(size: 15, weight: .medium)).foregroundStyle(Color.omp.texto2)
                        .padding(.horizontal, 16).padding(.top, 16)
                        .accessibilityAddTraits(.isHeader)
                    HStack(spacing: 10) {
                        CIcon(.folder, size: 20).foregroundStyle(Color.omp.acentoTexto).accessibilityHidden(true)
                        TextField("Ruta en el servidor", text: $cwd, axis: .vertical)
                            .font(.claudeMono(.subheadline))
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .focused($folderFocused)
                            .accessibilityLabel("Carpeta de trabajo en el servidor")
                            .accessibilityIdentifier("newSession.folder")
                        if !cwd.isEmpty {
                            Button { cwd = ""; folderFocused = true } label: {
                                CIcon(.xmark, size: 14).foregroundStyle(Color.omp.texto3)
                                    .frame(width: 44, height: 44)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Borrar carpeta")
                            .accessibilityIdentifier("newSession.clearFolder")
                        }
                    }
                    .padding(.leading, 14).padding(.trailing, 4).padding(.vertical, 5)
                    .frame(minHeight: 54)
                    .background(Color.omp.elevada, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(folderFocused ? Color.omp.acento : Color.omp.separador, lineWidth: 1.5)
                    }
                    .disabled(creating)
                    Text("Ruta en el servidor. omp se abre en esa carpeta y el agente trabaja dentro de ella.")
                        .font(.claude(.footnote)).foregroundStyle(Color.omp.texto3).padding(.horizontal, 16)

                    if !recent.isEmpty {
                        Text("Recientes").font(.claude(size: 15, weight: .medium)).foregroundStyle(Color.omp.texto2)
                            .padding(.horizontal, 16).padding(.top, 16)
                            .accessibilityAddTraits(.isHeader)
                        VStack(spacing: 0) {
                            ForEach(recent, id: \.self) { folder in
                                if folder != recent.first {
                                    Divider().overlay(Color.omp.separador).padding(.leading, 62)
                                }
                                Button { cwd = folder; folderFocused = false } label: {
                                    HStack(spacing: 12) {
                                        CIcon(.folder, size: 18)
                                            .foregroundStyle(Color.omp.acentoTexto)
                                            .frame(width: 34, height: 34)
                                            .background(Color.omp.veloAcento, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                                            .accessibilityHidden(true)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text((folder as NSString).lastPathComponent)
                                                .font(.claude(.callout).weight(.semibold)).foregroundStyle(Color.omp.texto)
                                            Text(folder).font(.claudeMono(.caption)).foregroundStyle(Color.omp.texto2)
                                                .fixedSize(horizontal: false, vertical: true)
                                        }
                                        Spacer(minLength: 0)
                                        if folder == cwd {
                                            CIcon(.check, size: 18).foregroundStyle(Color.omp.acento).accessibilityHidden(true)
                                        }
                                    }
                                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                    .padding(.horizontal, 16).padding(.vertical, 8)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .disabled(creating)
                                .accessibilityLabel(folder)
                                .accessibilityHint("Usar como carpeta del proyecto")
                                .accessibilityAddTraits(folder == cwd ? .isSelected : [])
                            }
                        }
                        .background(Color.omp.elevada, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                    if let error {
                        Label(error, systemImage: "exclamationmark.circle")
                            .font(.claude(.footnote)).foregroundStyle(Color.omp.error)
                            .padding(.top, 12)
                            .accessibilityIdentifier("newSession.error")
                    }
                }
                .padding(.horizontal, 16).padding(.bottom, 16)
            }
            .scrollDismissesKeyboard(.interactively)
            .safeAreaBar(edge: .bottom) {
                Button { Task { await create() } } label: {
                    HStack(spacing: 8) {
                        if creating { ProgressView().tint(.omp.sobreAcento) }
                        Text(creating ? "Creando…" : "Crear proyecto")
                    }
                    .font(.claude(.body).weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .foregroundStyle(Color.omp.sobreAcento)
                    .contentShape(Capsule()).glassEffect(.regular.tint(Color.omp.acento).interactive(), in: .capsule)
                }
                .buttonStyle(.plain)
                .disabled(creating || trimmed.isEmpty)
                .opacity(trimmed.isEmpty ? 0.5 : 1)
                .accessibilityIdentifier("newSession.create")
                .padding(16)
            }
            .navigationTitle("Nuevo proyecto")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancelar") { dismiss() }
                        .foregroundStyle(Color.omp.texto)
                        .disabled(creating)
                        .accessibilityIdentifier("newSession.cancel")
                }
            }
        }
        .ompSheet()
        .interactiveDismissDisabled(creating)
    }

    @MainActor private func create() async {
        let folder = trimmed
        guard !creating, !folder.isEmpty else { return }
        folderFocused = false
        creating = true
        error = nil
        defer { creating = false }
        do {
            // En Herdr se abre un terminal ya con la carpeta: crear un agente RPC y luego reabrirlo en Herdr lo arrancaba dos veces.
            let n = (folder as NSString).lastPathComponent
            try await store.startChat(cwd: folder, draft: nil, title: n.isEmpty ? folder : n, in: .projects)
            dismiss()
            Task { await store.refreshSessions() }
        } catch {
            if !error.isCancellation { self.error = error.localizedDescription }
        }
    }
}

/// Reemplaza el prefijo `/home/<usuario>` por `~`.
func shortPath(_ path: String) -> String {
    let parts = path.split(separator: "/")
    guard parts.count >= 2, parts[0] == "home" || parts[0] == "Users" else { return path }
    return parts.count == 2 ? "~" : "~/" + parts.dropFirst(2).joined(separator: "/")
}
