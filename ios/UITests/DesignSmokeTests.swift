import XCTest

@MainActor
final class DesignSmokeTests: XCTestCase {
    private var app: XCUIApplication!

    private func launch(_ route: String = "", appearance: String = "dark") {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["-server", "http://127.0.0.1:8766\(route)", "-token", "design-fixture", "-appearance", appearance, "-AppleLanguages", "(es)", "-AppleLocale", "es_ES"]
        app.launch()
    }

    private func shot(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func openChat(expectsDialog: Bool = false) {
        let row = app.buttons["session.chat"]
        XCTAssertTrue(row.waitForExistence(timeout: 15))
        row.tap()
        if !expectsDialog {
            XCTAssertTrue(app.descendants(matching: .any)["chat-input"].waitForExistence(timeout: 15))
        }
    }

    private func reveal(_ element: XCUIElement, down: Bool = false) {
        for _ in 0..<8 {
            if element.exists && element.isHittable { return }
            if down { app.swipeDown() } else { app.swipeUp() }
        }
        XCTAssertTrue(element.isHittable, "No se encontró un control visible: \(element)")
    }

    func testListSearchAndLightAppearance() {
        launch()
        XCTAssertTrue(app.buttons["session.external"].waitForExistence(timeout: 15))
        shot("01-lista-oscura")
        let search = app.textFields.matching(NSPredicate(format: "placeholderValue CONTAINS[c] 'Buscar'")).firstMatch
        XCTAssertTrue(search.exists)
        search.tap()
        search.typeText("Immich")
        XCTAssertTrue(app.buttons["session.live"].exists)
        XCTAssertFalse(app.buttons["session.external"].exists)
        app.terminate()
        launch(appearance: "light")
        XCTAssertTrue(app.buttons["session.external"].waitForExistence(timeout: 15))
        shot("11-lista-clara")
    }

    func testOfflineOffersRecovery() {
        launch("/offline")
        XCTAssertTrue(app.staticTexts["Sin conexión"].waitForExistence(timeout: 15))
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
        let all = app.buttons["tool-show-full-salida"]
        reveal(all)
        all.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.buttons["full-output-close"].waitForExistence(timeout: 5))
        let output = app.descendants(matching: .any)["full-output-text"]
        XCTAssertTrue(output.label.contains("ÚLTIMA LÍNEA DE LA SALIDA"))
        shot("salida-completa")
        app.buttons["Cerrar"].tap()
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
        XCTAssertTrue(app.buttons["Nueva conversación"].waitForExistence(timeout: 15))
        app.buttons["Nueva conversación"].tap()
        XCTAssertTrue(app.staticTexts["Carpeta de trabajo"].waitForExistence(timeout: 5))
        shot("08-nueva-conversacion")
        app.buttons["Cancelar"].tap()
        app.buttons["Ajustes"].tap()
        XCTAssertTrue(app.staticTexts["Servidor"].waitForExistence(timeout: 5))
        shot("09-ajustes")
        let cancel = app.buttons["Cancelar"]
        if cancel.exists { cancel.tap() } else { app.buttons["Listo"].tap() }
        openChat()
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
}
