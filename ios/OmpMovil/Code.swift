import SwiftUI

/// Pestaña «Code»: dispositivos y sesiones omp vivas. Es la raíz de la pila de la pestaña (no crea `NavigationStack`).
struct CodeView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.scenePhase) private var phase
    @State private var searching = false
    @State private var query = ""
    @State private var text = ""
    @State private var images: [Data] = []
    @FocusState private var searchFocused: Bool

    /// Solo se consulta mientras la pestaña es visible y no hay una sesión abierta encima.
    private var polling: Bool { phase == .active && store.tab == .code && store.path(.code).isEmpty }

    private var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var pinnedHosts: [LiveHost] {
        store.liveHosts.filter { store.isPinned(pinKey($0)) }
    }

    private var recentHosts: [LiveHost] {
        let q = trimmedQuery
        return store.liveHosts.filter { h in
            if store.isPinned(pinKey(h)) { return false }
            if q.isEmpty { return true }
            return h.displayTitle.localizedCaseInsensitiveContains(q)
                || h.cwd.localizedCaseInsensitiveContains(q)
                || h.machine.localizedCaseInsensitiveContains(q)
                || (h.model?.id.localizedCaseInsensitiveContains(q) ?? false)
        }
    }

    private func pinKey(_ h: LiveHost) -> String { "live:\(h.machine)/\(h.instanceId)" }

    private var canCreate: Bool { store.machines.contains { $0.online } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("Code")
                    .claudeLargeTitle()
                    .padding(.horizontal, 20)
                    .padding(.top, 8)
                    .accessibilityAddTraits(.isHeader)
                if searching { searchField }
                if let e = store.liveError { errorBanner(e) }
                devicesSection
                pinnedSection
                recentSection
            }
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollDismissesKeyboard(.interactively)
        .refreshable { await store.refreshLive() }
        .ompScreen()
        .toolbar(.hidden, for: .navigationBar)
        .safeAreaBar(edge: .top, spacing: 0) { topBar }
        .safeAreaBar(edge: .bottom, spacing: 0) {
            Composer(text: $text, images: $images, placeholder: "Nueva sesión", onSend: {
                let draft = Draft(text: text, images: images)
                text = ""
                images = []
                store.sheet = .newLive(draft)
            })
            .codeStyle()
        }
        .sensoryFeedback(.selection, trigger: store.pinned.count)
        .task(id: polling) {
            guard polling else { return }
            while !Task.isCancelled {
                await store.refreshLive()
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    // MARK: barra superior

    private var topBar: some View {
        // Un solo contenedor: los dos cristales se funden al acercarse, como en Claude.
        GlassEffectContainer(spacing: 16) {
        HStack {
            GlassIconButton(icon: .menu, label: "Chats", id: "code.menu") { store.open(.chats) }
            Spacer()
            HStack(spacing: 0) {
                Button {
                    withAnimation(.snappy) {
                        searching.toggle()
                        if !searching { query = ""; searchFocused = false }
                    }
                } label: {
                    CIcon(.search, size: 20)
                        .foregroundStyle(Color.omp.texto)
                        .frame(width: 52, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Buscar")
                .accessibilityAddTraits(searching ? .isSelected : [])
                .accessibilityIdentifier("code.search")
                Menu {
                    Button("Nueva sesión") { store.sheet = .newLive(nil) }
                        .disabled(!canCreate)
                        .accessibilityIdentifier("live.new")
                    Button("Actualizar") { Task { await store.refreshLive() } }
                    Button("Ajustes") { store.sheet = .settings }
                } label: {
                    CIcon(.ellipsis, size: 20)
                        .foregroundStyle(Color.omp.texto)
                        .frame(width: 52, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Más")
                .accessibilityIdentifier("code.more")
            }
            .glassEffect(.ompButton, in: .capsule)
        }
        }
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .padding(.bottom, 4)
    }

    private var searchField: some View {
        HStack(spacing: 10) {
            CIcon(.search, size: 17).foregroundStyle(Color.omp.texto3)
            TextField("Buscar sesiones", text: $query)
                .font(.claude(.body))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .focused($searchFocused)
                .accessibilityIdentifier("code.search.field")
            if !query.isEmpty {
                Button { query = "" } label: {
                    CIcon(.xmark, size: 14).foregroundStyle(Color.omp.texto3).frame(width: 32, height: 32)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Borrar búsqueda")
            }
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 46)
        .glassEffect(.regular, in: .capsule)
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .onAppear { searchFocused = true }
        .transition(.opacity.combined(with: .move(edge: .top)))
    }

    private func errorBanner(_ message: String) -> some View {
        Text(message)
            .font(.claude(.footnote))
            .foregroundStyle(Color.omp.aviso)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .claudeCard(radius: 16)
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .accessibilityIdentifier("live.error")
    }

    // MARK: Dispositivos

    @ViewBuilder private var devicesSection: some View {
        SectionHeader("Dispositivos").padding(.top, 28)
        if store.machines.isEmpty {
            Text(store.liveLoaded ? "Ningún dispositivo conectado" : "Buscando dispositivos…")
                .font(.claude(size: 17))
                .foregroundStyle(Color.omp.texto3)
                .padding(.horizontal, 20)
                .frame(minHeight: 56, alignment: .leading)
        } else {
            ForEach(store.machines) { machineRow($0) }
        }
    }

    private func machineRow(_ m: Machine) -> some View {
        HStack(spacing: 14) {
            CIcon(.laptop, size: 22)
                .foregroundStyle(Color.omp.texto2)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(m.name)
                    .font(.claude(size: 17))
                    .foregroundStyle(Color.omp.texto)
                if let e = m.error {
                    Text(e).font(.claude(.footnote)).foregroundStyle(Color.omp.texto3).lineLimit(2)
                } else if !m.online {
                    Text("Sin conexión").font(.claude(.footnote)).foregroundStyle(Color.omp.texto3)
                }
            }
            Spacer(minLength: 8)
            Circle()
                .fill(m.online ? Color.omp.exito : Color.omp.texto3)
                .frame(width: 8, height: 8)
        }
        .padding(.horizontal, 20)
        .frame(minHeight: 56)
        .accessibilityElement(children: .combine)
        .accessibilityValue(m.online ? "En línea" : "Sin conexión")
        .accessibilityIdentifier("live.machine.\(m.name)")
    }

    // MARK: Fijadas

    @ViewBuilder private var pinnedSection: some View {
        SectionHeader("Fijadas").padding(.top, 28)
        let hosts = pinnedHosts
        Group {
            if hosts.isEmpty {
                Text("Fija las sesiones que usas a menudo. Aparecerán aquí.")
                    .font(.claude(size: 16))
                    .foregroundStyle(Color.omp.texto2)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 38)
                    .accessibilityIdentifier("code.pinned.empty")
            } else {
                VStack(spacing: 0) {
                    ForEach(hosts) { h in
                        if h.id != hosts.first?.id { Divider().overlay(Color.omp.separador).padding(.leading, 16) }
                        hostRow(h).padding(.horizontal, 16)
                    }
                }
            }
        }
        .claudeCard(radius: 16)
        .padding(.horizontal, 16)
    }

    // MARK: Sesiones recientes

    @ViewBuilder private var recentSection: some View {
        SectionHeader("Sesiones recientes").padding(.top, 28)
        let hosts = recentHosts
        if !store.liveLoaded {
            ProgressView("Buscando sesiones…")
                .tint(.omp.acento)
                .frame(maxWidth: .infinity, minHeight: 120)
        } else if store.liveHosts.isEmpty {
            if store.liveError == nil { emptyHelp }
        } else if hosts.isEmpty {
            Text(trimmedQuery.isEmpty ? "Todas tus sesiones están fijadas." : "Sin resultados")
                .font(.claude(.subheadline))
                .foregroundStyle(Color.omp.texto3)
                .padding(.horizontal, 20)
                .padding(.vertical, 8)
        } else {
            ForEach(hosts) { h in
                hostRow(h).padding(.horizontal, 20)
            }
        }
    }

    private var emptyHelp: some View {
        VStack(spacing: 8) {
            Text("Sin sesiones abiertas")
                .font(.claude(.headline))
                .foregroundStyle(Color.omp.texto)
            Text("Abre omp en tu ordenador con collab.autoStart=control y aparecerá aquí, o inicia una nueva sesión desde el campo de abajo.")
                .font(.claude(.subheadline))
                .foregroundStyle(Color.omp.texto2)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 32)
        .padding(.vertical, 24)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("live.empty")
    }

    private func hostRow(_ h: LiveHost) -> some View {
        let key = pinKey(h)
        let pinned = store.isPinned(key)
        return Button { store.open(.live(h, draft: nil)) } label: {
            LiveRow(h: h)
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(pinned ? "Desfijar" : "Fijar") { withAnimation(.snappy) { store.togglePin(key) } }
            if h.closable == true {
                Button("Cerrar", role: .destructive) { Task { await close(h) } }
            }
        }
        .accessibilityIdentifier("live.host.\(h.machine).\(h.instanceId)")
    }

    @MainActor private func close(_ host: LiveHost) async {
        do {
            try await store.api.closeLive(host)
        } catch {
            store.liveError = error.localizedDescription
        }
        await store.refreshLive()
    }
}

/// Fila de sesión viva al estilo de Claude: título, carpeta · máquina · hace cuánto, e indicador de actividad.
struct LiveRow: View {
    let h: LiveHost
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private static let relative: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.locale = Locale(identifier: "es_ES")
        f.unitsStyle = .short
        return f
    }()

    private var started: String {
        let date = min(Date(timeIntervalSince1970: h.startedAt / 1000), Date())
        return Self.relative.localizedString(for: date, relativeTo: Date())
    }

    private var status: String {
        if h.inputRequired { return "Esperando tu decisión" }
        return h.busy == true ? "Trabajando" : "En espera"
    }

    private var subtitle: String {
        var parts = [h.folder, h.machine, started]
        if h.participants > 1 { parts.append("\(h.participants) participantes") }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(h.displayTitle)
                    .font(.claude(size: 17))
                    .foregroundStyle(Color.omp.texto)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                Text(subtitle)
                    .font(.claude(size: 15))
                    .foregroundStyle(Color.omp.texto3)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                if h.inputRequired {
                    Text(status)
                        .font(.claude(size: 14, weight: .medium))
                        .foregroundStyle(Color.omp.aviso)
                }
            }
            Spacer(minLength: 8)
            indicator
                .frame(width: 24, height: 24)
                .accessibilityHidden(true)
        }
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(h.displayTitle), \(h.folder), \(h.machine), \(status)")
        .accessibilityHint("Abrir sesión")
        .accessibilityAddTraits(.isButton)
    }

    @ViewBuilder private var indicator: some View {
        if h.inputRequired {
            Circle().fill(Color.omp.aviso).frame(width: 10, height: 10)
        } else if h.busy == true {
            ProgressView().controlSize(.small).tint(.omp.acento)
        } else {
            Circle().strokeBorder(Color.omp.texto3, lineWidth: 1.5).frame(width: 10, height: 10)
        }
    }
}

/// Hoja «Nueva sesión» de Code: elige máquina, carpeta, modelo y esfuerzo y arranca omp en esa máquina.
struct NewLiveSessionView: View {
    let draft: Draft?
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var machine = ""
    @State private var dirs: [String] = []
    @State private var cwd = ""
    @State private var model = ""
    @State private var thinking = ""
    @State private var starting = false
    @State private var error: String?

    private var onlineMachines: [Machine] { store.machines.filter(\.online) }
    private var trimmedCwd: String { cwd.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canStart: Bool { !starting && !machine.isEmpty && !trimmedCwd.isEmpty }

    private func heading(_ title: String) -> some View {
        Text(title).font(.claude(.footnote).weight(.semibold)).foregroundStyle(Color.omp.texto3)
            .padding(.horizontal, 16).padding(.top, 16)
            .accessibilityAddTraits(.isHeader)
    }

    private func field<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .padding(.horizontal, 14).frame(minHeight: 54)
            .background(Color.omp.elevada, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Color.omp.separador, lineWidth: 1.5) }
    }

    private func draftPreview(_ d: Draft) -> some View {
        let text = d.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let photos = d.images.count
        return HStack(spacing: 10) {
            CIcon(.bubble, size: 18).foregroundStyle(Color.omp.texto2)
            Text(text.isEmpty ? "Sin texto" : text)
                .font(.claude(.subheadline))
                .foregroundStyle(Color.omp.texto)
                .lineLimit(1)
            Spacer(minLength: 0)
            if photos > 0 {
                HStack(spacing: 4) {
                    CIcon(.photo, size: 15)
                    Text("\(photos)").font(.claude(.footnote))
                }
                .foregroundStyle(Color.omp.texto2)
            }
        }
        .padding(.horizontal, 14).frame(minHeight: 48)
        .background(Color.omp.elevada, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Mensaje: \(text.isEmpty ? "sin texto" : text)")
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if let draft {
                        heading("Se enviará al empezar")
                        draftPreview(draft)
                    }
                    if onlineMachines.count > 1 {
                        heading("Máquina")
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(onlineMachines) { m in
                                    Button { machine = m.name } label: {
                                        HStack(spacing: 8) {
                                            CIcon(.laptop, size: 18)
                                            Text(m.name)
                                        }
                                        .font(.claude(.subheadline).weight(.semibold))
                                        .padding(.horizontal, 14).frame(minHeight: 44)
                                        .foregroundStyle(machine == m.name ? Color.omp.sobreAcento : Color.omp.texto)
                                        .background(machine == m.name ? Color.omp.acento : Color.omp.elevada, in: Capsule())
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityAddTraits(machine == m.name ? .isSelected : [])
                                    .accessibilityIdentifier("live.newsheet.machine.\(m.name)")
                                }
                            }
                            .padding(.horizontal, 16)
                        }
                        .padding(.horizontal, -16)
                    }
                    heading("Carpeta de trabajo")
                    field {
                        HStack(spacing: 10) {
                            CIcon(.folder, size: 20).foregroundStyle(Color.omp.acento).accessibilityHidden(true)
                            TextField("Ruta en \(machine)", text: $cwd, axis: .vertical)
                                .font(.claudeMono(.subheadline))
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .accessibilityLabel("Carpeta de trabajo")
                                .accessibilityIdentifier("live.newsheet.dir")
                        }
                        .padding(.vertical, 5)
                    }
                    .disabled(starting)
                    if !dirs.isEmpty {
                        VStack(spacing: 0) {
                            ForEach(dirs.prefix(10), id: \.self) { dir in
                                if dir != dirs.first { Divider().overlay(Color.omp.separador).padding(.leading, 16) }
                                Button { cwd = dir } label: {
                                    HStack(spacing: 12) {
                                        Text(shortPath(dir)).font(.claudeMono(.caption)).foregroundStyle(Color.omp.texto)
                                            .fixedSize(horizontal: false, vertical: true)
                                        Spacer(minLength: 0)
                                        if dir == cwd { CIcon(.check, size: 16).foregroundStyle(Color.omp.acento) }
                                    }
                                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                    .padding(.horizontal, 16)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .disabled(starting)
                                .accessibilityLabel(dir)
                                .accessibilityAddTraits(dir == cwd ? .isSelected : [])
                            }
                        }
                        .background(Color.omp.elevada, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                        .padding(.top, 4)
                    }
                    heading("Modelo (opcional)")
                    field {
                        TextField("proveedor/modelo · vacío = por defecto", text: $model)
                            .font(.claudeMono(.subheadline))
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .padding(.vertical, 14)
                            .accessibilityIdentifier("live.newsheet.model")
                    }
                    .disabled(starting)
                    heading("Esfuerzo de razonamiento")
                    field {
                        Picker("Esfuerzo", selection: $thinking) {
                            Text("Por defecto").tag("")
                            ForEach(thinkingLevels, id: \.self) { Text($0).tag($0) }
                        }
                        .pickerStyle(.menu)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("live.newsheet.thinking")
                    }
                    .disabled(starting)
                    if let error {
                        Text(error)
                            .font(.claude(.footnote)).foregroundStyle(Color.omp.error)
                            .padding(.top, 12)
                            .accessibilityIdentifier("live.newsheet.error")
                    }
                }
                .padding(.horizontal, 16).padding(.bottom, 16)
            }
            .scrollDismissesKeyboard(.interactively)
            .safeAreaBar(edge: .bottom) {
                Button { Task { await start() } } label: {
                    HStack(spacing: 8) {
                        if starting { ProgressView().tint(.omp.sobreAcento) }
                        Text(starting ? "Iniciando…" : "Iniciar")
                    }
                    .font(.claude(.body).weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .foregroundStyle(Color.omp.sobreAcento)
                    .glassEffect(.regular.tint(Color.omp.acento).interactive(), in: .capsule)
                }
                .buttonStyle(.plain)
                .disabled(!canStart)
                .opacity(canStart || starting ? 1 : 0.5)
                .accessibilityIdentifier("live.newsheet.start")
                .padding(16)
            }
            .navigationTitle("Nueva sesión")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancelar") { dismiss() }.frame(minHeight: 44)
                        .foregroundStyle(Color.omp.acentoTexto)
                        .disabled(starting)
                        .accessibilityIdentifier("live.newsheet.cancel")
                }
            }
            .onAppear {
                if machine.isEmpty { machine = onlineMachines.first?.name ?? "" }
            }
            .task(id: machine) {
                guard !machine.isEmpty else { return }
                let old = dirs
                dirs = (try? await store.api.dirs(machine: machine)) ?? []
                if cwd.isEmpty || old.contains(cwd) { cwd = dirs.first ?? "" }
            }
        }
        .ompSheet()
        .interactiveDismissDisabled(starting)
    }

    @MainActor private func start() async {
        guard canStart else { return }
        starting = true
        error = nil
        // La hoja se cierra antes de terminar: se guardan las dependencias para después.
        let store = self.store
        let draft = self.draft
        let m = model.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let host = try await store.api.spawn(machine: machine, cwd: trimmedCwd,
                                                 model: m.isEmpty ? nil : m, thinking: thinking.isEmpty ? nil : thinking)
            dismiss()
            await store.refreshLive()
            store.open(.live(host, draft: draft), in: .code)
        } catch {
            self.error = error.localizedDescription
            starting = false
        }
    }
}
