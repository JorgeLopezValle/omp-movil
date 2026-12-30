import XCTest

@MainActor
final class DesignSmokeTests: XCTestCase {
    private var app: XCUIApplication!

    private func launch(_ route: String = "", appearance: String = "dark") {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["-server", "http://127.0.0.1:8766\(route)", "-token", "design-fixture", "-appearance", appearance, "-AppleLanguages", "(es)", "-AppleLocale", "es_ES", "-noNotifications", "YES"]
        app.launch()
    }

    private func shot(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// Inicio → ☰ → lista de chats.
    private func openChatsList() {
        let chats = element("home.chats")
        XCTAssertTrue(chats.waitForExistence(timeout: 30))
        chats.tap()
    }

    /// Inicio → lista de chats → conversación `chat`.
    private func openChat(expectsDialog: Bool = false) {
        openChatsList()
        let row = element("session.chat")
        XCTAssertTrue(row.waitForExistence(timeout: 15))
        row.tap()
        if !expectsDialog {
            XCTAssertTrue(app.descendants(matching: .any)["chat-input"].waitForExistence(timeout: 15))
        }
    }

    private func element(_ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    private func text(_ part: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", part)).firstMatch
    }

    private func rowHas(_ row: XCUIElement, _ part: String) -> Bool {
        row.label.contains(part) || row.descendants(matching: .staticText).matching(NSPredicate(format: "label CONTAINS %@", part)).firstMatch.exists
    }

    private func openCode() {
        let tab = app.buttons["tab.code"]
        XCTAssertTrue(tab.waitForExistence(timeout: 30))
        tab.tap()
        XCTAssertTrue(element("live.machine.servidor").waitForExistence(timeout: 10))
    }

    private func reveal(_ element: XCUIElement, down: Bool = false, clearOfBar: Bool = false) {
        func visible() -> Bool {
            guard element.exists && element.isHittable else { return false }
            guard clearOfBar else { return true }
            let bar = ["chat-queue", "chat-input"]
                .map { app.descendants(matching: .any)[$0].firstMatch }
                .filter { $0.exists }
                .map { $0.frame.minY }
                .min() ?? .infinity
            return element.frame.maxY <= bar
        }
        for _ in 0..<8 {
            if visible() { return }
            if down { app.swipeDown() } else { app.swipeUp() }
        }
        XCTAssertTrue(visible(), "No se encontró un control visible: \(element)")
    }

    func testListSearchAndLightAppearance() {
        launch()
        openChatsList()
        XCTAssertTrue(element("session.external").waitForExistence(timeout: 15))
        shot("01-lista-oscura")
        let field = app.textFields["sessions.search"]
        let search = field.exists ? field : app.searchFields.firstMatch
        XCTAssertTrue(search.exists)
        search.tap()
        search.typeText("Immich")
        XCTAssertTrue(element("session.external").waitForNonExistence(timeout: 5))
        XCTAssertTrue(element("session.live").exists)
        app.terminate()
        launch(appearance: "light")
        openChatsList()
        XCTAssertTrue(element("session.external").waitForExistence(timeout: 15))
        shot("11-lista-clara")
    }

    func testOfflineOffersRecovery() {
        launch("/offline")
        openChatsList()
        XCTAssertTrue(app.staticTexts["Estás sin conexión"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'Reintentar'")).firstMatch.exists)
        shot("02-sin-conexion")
    }

    func testToolsKeepErrorsVisibleAndExposeCompleteOutput() {
        launch()
        openChat()
        let failed = app.buttons["tool-failed"]
        reveal(failed)
        shot("04-chat-trabajando")
        failed.tap()
        // La salida vive en la hoja de detalle, que tapa el compositor: aquí no vale `clearOfBar`.
        XCTAssertTrue(element("tool-detail-close").waitForExistence(timeout: 5))
        XCTAssertTrue(element("tool-detail-copy-command").exists)
        let all = app.buttons["tool-show-full-salida"]
        reveal(all)
        shot("herramienta-detalle")
        all.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.buttons["full-output-close"].waitForExistence(timeout: 5))
        let output = app.descendants(matching: .any)["full-output-text"]
        XCTAssertTrue(output.label.contains("ÚLTIMA LÍNEA DE LA SALIDA"))
        shot("salida-completa")
        app.buttons["full-output-close"].tap()
        element("tool-detail-close").tap()
        XCTAssertTrue(element("tool-detail-close").waitForNonExistence(timeout: 5))
        let group = app.buttons["tools-group-one"]
        reveal(group, down: true)
        XCTAssertFalse(app.buttons["tool-one"].isHittable)
        group.tap()
        XCTAssertTrue(app.buttons["tool-one"].waitForExistence(timeout: 5))
        shot("03-chat-herramientas")
        app.terminate()
        launch(appearance: "light")
        openChat()
        shot("12-chat-claro")
    }

    func testAskSingleCustomAndMultipleSelection() throws {
        launch("/ask")
        openChat(expectsDialog: true)
        let submit = app.buttons["ask-submit"]
        XCTAssertTrue(submit.waitForExistence(timeout: 15))
        XCTAssertFalse(submit.isEnabled)
        shot("06-preguntas")
        let custom = app.descendants(matching: .any)["ask-custom-strategy"]
        reveal(custom)
        custom.tap()
        custom.typeText("Reconectar al abrir y comprobar estado")
        app.buttons["ask-question-checks"].tap()
        let wifi = app.buttons["ask-option-checks-0"]
        reveal(wifi)
        wifi.tap()
        app.buttons["ask-option-checks-1"].tap()
        XCTAssertTrue(submit.isEnabled)
        submit.tap()
        let done = expectation(description: "Respuesta RPC capturada")
        var response: [String: Any] = [:]
        URLSession.shared.dataTask(with: URL(string: "http://127.0.0.1:8766/last-response")!) { data, _, _ in
            if let data, let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] { response = json }
            done.fulfill()
        }.resume()
        wait(for: [done], timeout: 10)
        let answers = try XCTUnwrap(response["answers"] as? [[String: Any]])
        XCTAssertEqual(answers.map { $0["id"] as? String }, ["strategy", "checks"])
        XCTAssertEqual(answers[0]["selectedOptions"] as? [String], [])
        XCTAssertEqual(answers[0]["customInput"] as? String, "Reconectar al abrir y comprobar estado")
        XCTAssertEqual(answers[1]["selectedOptions"] as? [String], ["Wifi de casa", "VPN"])
    }

    func testModelAndConversationSheets() {
        launch()
        // «Nueva conversación» con carpeta se abre desde Proyectos; el lápiz de Chats vuelve a Inicio.
        let projects = app.buttons["tab.projects"]
        XCTAssertTrue(projects.waitForExistence(timeout: 30))
        projects.tap()
        XCTAssertTrue(app.buttons["projects.new"].waitForExistence(timeout: 10))
        app.buttons["projects.new"].tap()
        XCTAssertTrue(element("newSession.folder").waitForExistence(timeout: 5))
        shot("08-nueva-conversacion")
        element("newSession.cancel").tap()
        app.buttons["tab.chat"].tap()
        openChatsList()
        XCTAssertTrue(element("sessions.settings").waitForExistence(timeout: 15))
        element("sessions.settings").tap()
        XCTAssertTrue(element("settings.server").waitForExistence(timeout: 5))
        shot("09-ajustes")
        element("settings.done").tap()
        element("sessions.new").tap()
        openChatsList()
        let row = element("session.chat")
        XCTAssertTrue(row.waitForExistence(timeout: 15))
        row.tap()
        XCTAssertTrue(element("chat-input").waitForExistence(timeout: 15))
        // shortcut: XCTest/iOS 18.5 no resuelve el hit point AX de Menu; revisar con un SDK nuevo.
        app.buttons["chat-menu"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        shot("05-menu-chat")
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Modelo'")).firstMatch.tap()
        XCTAssertTrue(app.textFields["model-search"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["model-option-openai-codex-gpt-6-luna"].waitForExistence(timeout: 10))
        shot("07-modelos")
        app.textFields["model-search"].tap()
        app.textFields["model-search"].typeText("Sonnet")
        XCTAssertTrue(app.buttons["model-option-anthropic-claude-sonnet"].exists)
        XCTAssertFalse(app.buttons["model-option-openai-codex-gpt-6-luna"].exists)
    }

    func testSimpleDialogs() {
        for route in ["editor", "select", "confirm"] {
            launch("/\(route)")
            openChat(expectsDialog: true)
            XCTAssertTrue(app.buttons["dialog-cancel"].waitForExistence(timeout: 15))
            shot("10-dialogo-\(route)")
            if route == "editor" {
                XCTAssertTrue(app.textViews["dialog-editor"].value as? String == "Comprueba también la VPN al terminar.")
            }
            app.buttons["dialog-cancel"].tap()
            XCTAssertFalse(app.buttons["dialog-cancel"].exists)
            app.terminate()
        }
    }

    func testCodeTabListsMachinesAndSessions() {
        launch()
        openCode()
        XCTAssertTrue(element("live.machine.P1").exists)
        XCTAssertTrue(element("live.machine.P2").exists)
        let working = element("live.host.servidor.aaaaaaaaaaaaaaaa")
        XCTAssertTrue(working.waitForExistence(timeout: 10))
        XCTAssertTrue(rowHas(working, "Trabajando"))
        let waiting = element("live.host.servidor.bbbbbbbbbbbbbbbb")
        XCTAssertTrue(waiting.waitForExistence(timeout: 10))
        XCTAssertTrue(rowHas(waiting, "Esperando tu decisión"))
        shot("13-code-lista")
    }

    func testJoinSessionShowsHistoryAndEchoesPrompt() {
        launch()
        openCode()
        let row = element("live.host.servidor.aaaaaaaaaaaaaaaa")
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        // Con la barra de cristal la lista pasa por debajo del compositor: subirla antes de tocar.
        app.swipeUp()
        row.tap()
        XCTAssertTrue(text("Respuesta guardada en el PC").waitForExistence(timeout: 10))
        // Las otras pestañas y la raíz de Code también tienen compositor; se elige el de la sesión.
        // La sesión se une en reposo (la fila de la lista dice «Trabajando» pero el estado de Collab no hace streaming): «Usa / para comandos»; con trabajo en curso sería «Encola un mensaje».
        let composer = app.textFields.matching(NSPredicate(format: "identifier == 'chat-input' AND placeholderValue IN {'Usa / para comandos', 'Encola un mensaje'}")).firstMatch
        XCTAssertTrue(composer.waitForExistence(timeout: 10))
        composer.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        composer.typeText("prueba")
        element("chat-send").tap()
        XCTAssertTrue(text("Eco: prueba").waitForExistence(timeout: 10))
        shot("14-code-chat")
    }

    func testJoinSessionAnswersApproval() {
        launch()
        openCode()
        let row = element("live.host.servidor.bbbbbbbbbbbbbbbb")
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        let title = text("¿Permitir bash?")
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        shot("15-code-aprobacion")
        app.buttons["Permitir"].tap()
        XCTAssertTrue(title.waitForNonExistence(timeout: 10))
    }

    func testNewRemoteSessionOpensChat() {
        launch()
        openCode()
        // shortcut: XCTest no resuelve el hit point AX de Menu; se pulsa por coordenadas.
        let more = app.buttons["code.more"]
        XCTAssertTrue(more.waitForExistence(timeout: 10))
        more.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let newSession = app.buttons.matching(NSPredicate(format: "identifier == 'live.new' OR label == 'Nueva sesión'")).firstMatch
        XCTAssertTrue(newSession.waitForExistence(timeout: 5))
        newSession.tap()
        let machine = element("live.newsheet.machine.P1")
        XCTAssertTrue(machine.waitForExistence(timeout: 10))
        machine.tap()
        let suggestion = app.buttons["/home/jorlo/proyectos"].firstMatch
        XCTAssertTrue(suggestion.waitForExistence(timeout: 10))
        suggestion.tap()
        XCTAssertEqual(element("live.newsheet.dir").value as? String, "/home/jorlo/proyectos")
        shot("16-code-nueva")
        // En el borde del botón, no en la palabra: ahí el toque se perdía.
        element("live.newsheet.start").coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.5)).tap()
        XCTAssertTrue(element("chat-input").waitForExistence(timeout: 15))
    }

    /// Avisos `:::` e imágenes pintados, historial completo bajo demanda y la respuesta larga seguida hasta el final.
    func testRichReplyEarlierMessagesAndFollow() {
        launch()
        openCode()
        let row = element("live.host.P1.cccccccccccccccc")
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        app.swipeUp()
        row.tap()
        XCTAssertTrue(text("No actives la instalación").waitForExistence(timeout: 10))
        XCTAssertFalse(text(":::").exists)
        XCTAssertTrue(text("Captura de ejemplo").waitForExistence(timeout: 10))
        Thread.sleep(forTimeInterval: 1)
        shot("27-avisos-e-imagen")
        XCTAssertFalse(element("rich-image-failed").exists)
        let composer = app.textFields.matching(NSPredicate(format: "identifier == 'chat-input' AND placeholderValue == 'Usa / para comandos'")).firstMatch
        composer.tap()
        composer.typeText("largo")
        element("chat-send").tap()
        let end = text("FIN DE LA RESPUESTA")
        XCTAssertTrue(end.waitForExistence(timeout: 20))
        Thread.sleep(forTimeInterval: 1)
        shot("28-respuesta-larga")
        XCTAssertTrue(end.isHittable)
        XCTAssertFalse(element("chat-scroll-bottom").exists)
        XCTAssertFalse(text("Pregunta 1.").exists)
        let earlier = element("chat-earlier")
        for _ in 0..<25 where !earlier.isHittable { app.swipeDown(velocity: .fast) }
        earlier.tap()
        XCTAssertTrue(text("Pregunta 1.").waitForExistence(timeout: 5))
        shot("29-mensajes-anteriores")
    }

    /// Mermaid y SVG se dibujan (si fallan, sale su código) y se abren a pantalla completa.
    func testDiagramsAreDrawn() {
        launch()
        openCode()
        let row = element("live.host.P1.cccccccccccccccc")
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        app.swipeUp()
        row.tap()
        let composer = app.textFields.matching(NSPredicate(format: "identifier == 'chat-input' AND placeholderValue == 'Usa / para comandos'")).firstMatch
        XCTAssertTrue(composer.waitForExistence(timeout: 10))
        composer.tap()
        composer.typeText("diagrama")
        element("chat-send").tap()
        for kind in ["mermaid", "svg"] {
            let diagram = element("rich-diagram-\(kind)")
            XCTAssertTrue(diagram.waitForExistence(timeout: 30))
            expectation(for: NSPredicate(format: "value == 'Listo'"), evaluatedWith: diagram)
            waitForExpectations(timeout: 120)
        }
        Thread.sleep(forTimeInterval: 1)
        shot("30-diagramas")
        // El último mensaje queda al final, a la vista: un deslizamiento lo dejaría atrás.
        element("rich-diagram-mermaid").tap()
        let full = element("diagram-full")
        XCTAssertTrue(full.waitForExistence(timeout: 5))
        expectation(for: NSPredicate(format: "value == 'Listo'"), evaluatedWith: full)
        waitForExpectations(timeout: 60)
        Thread.sleep(forTimeInterval: 1)
        shot("31-diagrama-completo")
        element("diagram-close").tap()
        XCTAssertTrue(element("diagram-close").waitForNonExistence(timeout: 5))
    }

    func testHomeLightAndDark() {
        launch()
        XCTAssertTrue(element("home.greeting").waitForExistence(timeout: 30))
        shot("17-inicio-oscuro")
        app.terminate()
        launch(appearance: "light")
        XCTAssertTrue(element("home.greeting").waitForExistence(timeout: 30))
        shot("18-inicio-claro")
    }

    func testProjectsTabOpensProject() {
        launch()
        let tab = app.buttons["tab.projects"]
        XCTAssertTrue(tab.waitForExistence(timeout: 30))
        tab.tap()
        let project = element("project./home/jorlo/omp-server")
        XCTAssertTrue(project.waitForExistence(timeout: 15))
        shot("19-proyectos")
        project.tap()
        XCTAssertTrue(text("omp-server").waitForExistence(timeout: 10))
        shot("20-proyecto")
    }

    func testArtifactsListAndDetail() {
        launch()
        let tab = app.buttons["tab.artifacts"]
        XCTAssertTrue(tab.waitForExistence(timeout: 30))
        tab.tap()
        let swift = element("artifact.chat|/home/jorlo/omp-server/Sources/Reconexion.swift")
        let markdown = element("artifact.chat|/home/jorlo/omp-server/NOTAS.md")
        XCTAssertTrue(swift.waitForExistence(timeout: 15))
        XCTAssertTrue(markdown.exists)
        XCTAssertTrue(element("artifact.external|/home/jorlo/casa-ha/migrar_sensores.py").exists)
        shot("21-artefactos-lista")
        swift.tap()
        XCTAssertTrue(element("artifact.copy").waitForExistence(timeout: 15))
        XCTAssertTrue(element("artifact.share").exists)
        XCTAssertTrue(text("final class Reconexion").waitForExistence(timeout: 10))
        shot("22-artefacto-codigo")
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(markdown.waitForExistence(timeout: 10))
        markdown.tap()
        XCTAssertTrue(text("Qué pasa").waitForExistence(timeout: 15))
        shot("23-artefacto-markdown")
        let open = element("artifact.openChat")
        XCTAssertTrue(open.exists)
        open.tap()
        XCTAssertTrue(element("chat-input").waitForExistence(timeout: 15))
    }

    func testComposerPlusMenu() {
        launch()
        openChat()
        // shortcut: igual que chat-menu, el hit point AX de un Menu no se resuelve; se toca por coordenadas.
        element("chat-photos").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        // El menú se anima al abrirse: esperar a que termine antes de capturar.
        Thread.sleep(forTimeInterval: 1)
        shot("24-menu-mas")
    }

    func testChatTabLongPressShowsPeek() {
        launch()
        let tab = app.buttons["tab.chat"]
        XCTAssertTrue(tab.waitForExistence(timeout: 30))
        XCTAssertTrue(element("peek.new").waitForNonExistence(timeout: 1))
        tab.press(forDuration: 1.0)
        XCTAssertTrue(element("peek.new").waitForExistence(timeout: 10))
        XCTAssertTrue(element("peek.recent.chat").waitForExistence(timeout: 10))
        shot("25-pestana-pulsacion-larga")
        element("peek.dismiss").tap()
        XCTAssertTrue(element("peek.new").waitForNonExistence(timeout: 5))
    }

    func testContextRingIsVisible() {
        launch()
        openChat()
        XCTAssertTrue(element("chat-context").waitForExistence(timeout: 15))
        shot("26-chat-anillo-contexto")
    }
}
