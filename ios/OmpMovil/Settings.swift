import SwiftUI

struct SettingsView: View {
    @AppStorage("server") private var server = defaultServer
    @AppStorage("token") private var token = ""
    @AppStorage("appearance") private var appearance = "system"
    @State private var draftServer: String
    @State private var draftToken: String
    @State private var draftAppearance: String
    @State private var showToken = false
    @State private var testing = false
    @State private var connected = false
    @State private var connectionError: String?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// Solo existe cuando la pantalla se presenta como hoja; en la primera configuración no hay store.
    @Environment(AppStore.self) private var store: AppStore?

    init() {
        let defaults = UserDefaults.standard
        _draftServer = State(initialValue: defaults.string(forKey: "server") ?? defaultServer)
        _draftToken = State(initialValue: defaults.string(forKey: "token") ?? "")
        _draftAppearance = State(initialValue: defaults.string(forKey: "appearance") ?? "system")
    }

    private var validDraft: Bool {
        guard let api = API(server: draftServer, token: draftToken) else { return false }
        return ["http", "https"].contains(api.base.scheme?.lowercased() ?? "")
    }

    private var isSheet: Bool { store != nil }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                sectionHeading("Servidor")
                VStack(spacing: 0) {
                    fieldLayout {
                        Text("URL").font(.claude(.body)).frame(minWidth: 64, alignment: .leading)
                        TextField(defaultServer, text: $draftServer)
                            .font(.claudeMono(.subheadline))
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .accessibilityLabel("URL del servidor")
                            .accessibilityIdentifier("settings.server")
                    }
                    Divider().overlay(Color.omp.separador).padding(.leading, 16)
                    fieldLayout {
                        Text("Token").font(.claude(.body)).frame(minWidth: 64, alignment: .leading)
                        HStack(spacing: 4) {
                            Group {
                                if showToken {
                                    TextField("Token", text: $draftToken)
                                } else {
                                    SecureField("Token", text: $draftToken)
                                }
                            }
                            .font(.claudeMono(.subheadline))
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .privacySensitive()
                            .accessibilityLabel("Token del servidor")
                            .accessibilityIdentifier("settings.token")
                            Button { showToken.toggle() } label: {
                                Image(systemName: showToken ? "eye.slash" : "eye")
                                    .foregroundStyle(Color.omp.texto2)
                                    .frame(width: 44, height: 44)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(showToken ? "Ocultar token" : "Mostrar token")
                            .accessibilityIdentifier("settings.showToken")
                        }
                    }
                }
                .claudeCard(radius: 16)
                Text("La URL del servidor omp de casa, con su puerto. El token es OMP_MOVIL_TOKEN de ~/.config/omp-movil/env en el servidor. Fuera de casa necesitas la VPN. Los cambios se aplican al guardar.")
                    .font(.claude(.footnote))
                    .foregroundStyle(Color.omp.texto3)
                    .padding(.horizontal, 16)

                sectionHeading("Conexión").padding(.top, 12)
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 12) {
                        Image(systemName: connectionError != nil ? "exclamationmark.circle" : connected ? "checkmark.circle.fill" : "network")
                            .foregroundStyle(connectionError != nil ? Color.omp.aviso : connected ? Color.omp.exito : Color.omp.texto2)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(testing ? "Conectando…" : connected ? "Conectado" : connectionError != nil ? "Sin conexión" : "Conexión sin comprobar")
                                .font(.claude(.callout))
                            if let connectionError {
                                Text(connectionError).font(.claude(.footnote)).foregroundStyle(Color.omp.texto2)
                            }
                        }
                        Spacer(minLength: 0)
                        if testing { ProgressView().tint(.omp.acento) }
                    }
                    .padding(16)
                    .accessibilityElement(children: .combine)
                    Divider().overlay(Color.omp.separador).padding(.leading, 16)
                    Button { Task { await testConnection() } } label: {
                        Text("Probar conexión")
                            .font(.claude(.body))
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 4)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!validDraft || testing)
                    .opacity(validDraft && !testing ? 1 : 0.5)
                    .accessibilityIdentifier("settings.testConnection")
                }
                .claudeCard(radius: 16)

                sectionHeading("Apariencia").padding(.top, 12)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 4) { appearanceOptions }
                    VStack(spacing: 4) { appearanceOptions }
                }
                .padding(4)
                .claudeCard(radius: 16)
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Apariencia")
            }
            .padding(16)
        }
        .scrollDismissesKeyboard(.interactively)
        .safeAreaBar(edge: .bottom) {
            Button { save() } label: {
                Text("Guardar y conectar")
                    .font(.claude(.body).weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .foregroundStyle(Color.omp.sobreAcento)
                    .glassEffect(.regular.tint(Color.omp.acento).interactive(), in: .capsule)
            }
            .buttonStyle(.plain)
            .disabled(!validDraft || testing)
            .opacity(validDraft && !testing ? 1 : 0.5)
            .accessibilityIdentifier("settings.save")
            .padding(16)
        }
        .navigationTitle("Ajustes")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if isSheet {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Listo") { dismiss() }
                        .font(.claude(.body).weight(.semibold))
                        .accessibilityIdentifier("settings.done")
                }
            }
        }
        .foregroundStyle(Color.omp.texto)
        .background(Color.omp.fondo.ignoresSafeArea())
        .presentationBackground(Color.omp.fondo)
        .onChange(of: draftServer) { invalidateConnection() }
        .onChange(of: draftToken) { invalidateConnection() }
    }

    @ViewBuilder private var appearanceOptions: some View {
        ForEach(["system", "dark", "light"], id: \.self) { value in
            Button { draftAppearance = value } label: {
                Text(value == "system" ? "Sistema" : value == "dark" ? "Oscuro" : "Claro")
                    .font(.claude(.subheadline).weight(draftAppearance == value ? .semibold : .regular))
                    .foregroundStyle(Color.omp.texto)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .padding(.horizontal, 8)
                    .background(draftAppearance == value ? Color.omp.elevada : .clear,
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(draftAppearance == value ? .isSelected : [])
            .accessibilityIdentifier("settings.appearance.\(value)")
        }
    }

    private func sectionHeading(_ title: String) -> some View {
        Text(title).font(.claude(size: 15, weight: .medium)).foregroundStyle(Color.omp.texto2)
            .padding(.horizontal, 16)
            .accessibilityAddTraits(.isHeader)
    }

    private func fieldLayout<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: 12))
        return layout { content() }
            .frame(minHeight: 52)
            .padding(.horizontal, 16)
            .padding(.vertical, 4)
    }

    private func invalidateConnection() {
        connected = false
        connectionError = nil
    }

    @MainActor private func testConnection() async {
        guard validDraft, let api = API(server: draftServer, token: draftToken), !testing else { return }
        let testedServer = draftServer
        let testedToken = draftToken
        testing = true
        connected = false
        connectionError = nil
        defer { testing = false }
        do {
            _ = try await api.sessions()
            guard draftServer == testedServer, draftToken == testedToken else { return }
            connected = true
        } catch {
            guard draftServer == testedServer, draftToken == testedToken else { return }
            connectionError = error.localizedDescription
        }
    }

    private func save() {
        guard validDraft else { return }
        token = draftToken
        server = draftServer.trimmingCharacters(in: .whitespacesAndNewlines)
        appearance = draftAppearance
        if isSheet { dismiss() }
    }
}
