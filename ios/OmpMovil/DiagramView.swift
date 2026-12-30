import MarkdownUI
import SwiftUI
import WebKit

/// Diagrama Mermaid o SVG de una respuesta. Al tocarlo se abre a pantalla completa con zoom; si no se puede dibujar, sale su código.
struct DiagramView: View {
    let kind: String
    let source: String
    @Environment(\.colorScheme) private var scheme
    @Environment(\.chatMediaLoaded) private var mediaLoaded
    @State private var last: DrawnDiagram?
    @State private var failed = false
    @State private var showFull = false
    @State private var fullReady = false

    private var drawn: DrawnDiagram? {
        let dark = scheme == .dark
        if let last, last.source == source, last.dark == dark { return last }
        return DrawnDiagram.cached(source, dark: dark)
    }

    var body: some View {
        let drawn = drawn
        if failed {
            Markdown("```\(kind)\n\(source)\n```").markdownTheme(.omp)
        } else {
            Button { showFull = true } label: {
                Group {
                    if let image = drawn?.image {
                        Image(uiImage: image).resizable()
                    } else {
                        web(zoom: false).allowsHitTesting(false)
                    }
                }
                    .aspectRatio(drawn.map { $0.size.width / $0.size.height } ?? 1.6, contentMode: .fit)
                    .frame(maxWidth: drawn?.size.width ?? .infinity, maxHeight: 800)
                    .opacity(drawn == nil ? 0 : 1)
                    .overlay { if drawn == nil { ProgressView() } }
                    .padding(12)
                    .frame(maxWidth: .infinity)
                    .claudeCard(radius: 14)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel("Diagrama")
            .accessibilityValue(drawn == nil ? "Dibujando" : "Listo")
            .accessibilityHint("Ver a pantalla completa")
            .accessibilityIdentifier("rich-diagram-\(kind)")
            .fullScreenCover(isPresented: $showFull) {
                NavigationStack {
                    web(zoom: true)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Diagrama ampliado")
                        .accessibilityValue(fullReady ? "Listo" : "Dibujando")
                        .accessibilityIdentifier("diagram-full")
                        .overlay { if !fullReady { ProgressView() } }
                        .onDisappear { fullReady = false }
                        .padding(12)
                        .navigationTitle("Diagrama")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .topBarLeading) {
                                Button { showFull = false } label: {
                                    CIcon(.xmark, size: 18).foregroundStyle(Color.omp.texto)
                                }
                                .accessibilityLabel("Cerrar")
                                .accessibilityIdentifier("diagram-close")
                            }
                        }
                        .ompScreen()
                }
            }
        }
    }

    private func web(zoom: Bool) -> some View {
        DiagramWebView(kind: kind, source: source, dark: scheme == .dark, zoom: zoom) { result in
            guard !zoom else { fullReady = result != nil; return }
            if let result {
                last = result
            } else {
                failed = true
            }
            mediaLoaded()
        }
    }
}

/// Diagrama ya dibujado. En el chat queda como imagen, sin un navegador vivo por cada uno; la pantalla completa
/// reutiliza el SVG, porque cargar Mermaid es lo lento.
@MainActor private final class DrawnDiagram {
    let source: String
    let dark: Bool
    let svg: String
    let size: CGSize
    let image: UIImage?

    init(source: String, dark: Bool, svg: String, size: CGSize, image: UIImage? = nil) {
        self.source = source
        self.dark = dark
        self.svg = svg
        self.size = size
        self.image = image
    }

    private static let cache = NSCache<NSString, DrawnDiagram>()
    private static func key(_ source: String, _ dark: Bool) -> NSString { "\(dark)|\(source)" as NSString }

    static func cached(_ source: String, dark: Bool) -> DrawnDiagram? { cache.object(forKey: key(source, dark)) }
    func store() { Self.cache.setObject(self, forKey: Self.key(source, dark)) }
}

private struct DiagramWebView: UIViewRepresentable {
    let kind: String
    let source: String
    let dark: Bool
    let zoom: Bool
    let onResult: (DrawnDiagram?) -> Void

    private static func resource(_ name: String) -> String {
        Bundle.main.url(forResource: name, withExtension: "js").flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        // Solo corre el código de la app; el que venga dentro de un SVG no se ejecuta.
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: config)
        view.isOpaque = false
        view.backgroundColor = .clear
        view.scrollView.backgroundColor = .clear
        view.scrollView.isScrollEnabled = zoom
        view.isUserInteractionEnabled = zoom
        view.accessibilityElementsHidden = true  // ya lo describe la vista que lo contiene
        view.navigationDelegate = context.coordinator
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {
        let c = context.coordinator
        c.onResult = onResult
        c.zoom = zoom
        guard c.source != source || c.dark != dark else { return }
        c.source = source
        c.dark = dark
        if let drawn = DrawnDiagram.cached(source, dark: dark) {
            c.input = (kind: "svg", source: drawn.svg)
        } else {
            c.input = (kind: kind, source: source)
        }
        let scripts = view.configuration.userContentController
        scripts.removeAllUserScripts()
        for name in c.input.kind == "mermaid" ? ["mermaid.min", "diagram"] : ["diagram"] {
            scripts.addUserScript(WKUserScript(source: Self.resource(name), injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        }
        // Sin red: ni imágenes, ni fuentes, ni marcos de fuera.
        view.loadHTMLString("""
        <!doctype html><html><head><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="connect-src 'none'; img-src data:; font-src 'none'; frame-src 'none'; object-src 'none'; style-src 'unsafe-inline'">
        <meta name="viewport" content="width=device-width, initial-scale=1, minimum-scale=1, maximum-scale=\(zoom ? 10 : 1)">
        <style>html,body,#d{margin:0;height:100%;overflow:hidden}body{background:transparent;color:var(--fg);font:14px -apple-system,system-ui,sans-serif}</style>
        </head><body><div id="d"></div></body></html>
        """, baseURL: nil)
    }

    @MainActor final class Coordinator: NSObject, WKNavigationDelegate {
        /// Lo que se dibuja: el código original o el SVG guardado.
        var input = (kind: "", source: "")
        var source: String?
        var dark = false
        var zoom = false
        var onResult: (DrawnDiagram?) -> Void = { _ in }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard let wanted = source else { return }
            let theme = dark
            let args: [String: Any] = ["kind": input.kind, "source": input.source, "colors": colors]
            Task {
                let result = try? await webView.callAsyncJavaScript("return await drawDiagram(kind, source, colors)",
                                                                   arguments: args, in: nil, contentWorld: .page)
                guard wanted == source, theme == dark else { return }  // llegó otro diagrama o cambió el tema mientras tanto
                if let d = result as? [String: Any], let w = d["width"] as? Double, let h = d["height"] as? Double, w > 0, h > 0,
                   let svg = d["svg"] as? String {
                    let drawn = DrawnDiagram(source: wanted, dark: theme, svg: svg, size: CGSize(width: w, height: h))
                    if DrawnDiagram.cached(wanted, dark: theme)?.image == nil { drawn.store() }
                    onResult(drawn)
                    guard !zoom else { return }
                    // la vista toma antes su tamaño definitivo; si no se puede capturar, se queda el navegador
                    try? await Task.sleep(for: .milliseconds(250))
                    let config = WKSnapshotConfiguration()
                    config.afterScreenUpdates = true
                    guard webView.window != nil, webView.bounds.width > 1,
                          let image = try? await webView.takeSnapshot(configuration: config),
                          wanted == source, theme == dark else { return }
                    let still = DrawnDiagram(source: wanted, dark: theme, svg: svg, size: drawn.size, image: image)
                    still.store()
                    onResult(still)
                } else {
                    onResult(nil)
                }
            }
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { onResult(nil) }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            decisionHandler(action.navigationType == .other ? .allow : .cancel)
        }

        /// Las variables de color que usan los SVG de omp (`var(--fg)`, `var(--c1)`…).
        private var colors: [String: String] {
            let trait = UITraitCollection(userInterfaceStyle: dark ? .dark : .light)
            func hex(_ color: Color) -> String {
                var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
                UIColor(color).resolvedColor(with: trait).getRed(&r, green: &g, blue: &b, alpha: &a)
                return String(format: "#%02x%02x%02x", Int(max(0, min(1, r)) * 255), Int(max(0, min(1, g)) * 255), Int(max(0, min(1, b)) * 255))
            }
            return ["dark": dark ? "1" : "0", "bg": hex(Color.omp.superficie), "fg": hex(Color.omp.texto), "muted": hex(Color.omp.texto2),
                    "border": hex(Color.omp.texto3), "surface": hex(Color.omp.elevada), "accent": hex(Color.omp.marca),
                    "success": hex(Color.omp.exito), "warning": hex(Color.omp.aviso), "error": hex(Color.omp.error),
                    "c1": dark ? "#7aa7f0" : "#2f6fd0", "c2": dark ? "#e39a6f" : "#c2602f", "c3": dark ? "#7cc48f" : "#2f8a4b",
                    "c4": dark ? "#c79be6" : "#8a4fc0", "c5": dark ? "#e0c063" : "#a07a10", "c6": dark ? "#6fc6c9" : "#1f8a8e"]
        }
    }
}
