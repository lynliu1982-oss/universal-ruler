import XCTest

// Send physical touches at card centers. Accessibility activation alone would
// bypass the competition between a card press and the scroll view's pan.
@MainActor
final class HomeNavigationTests: XCTestCase {
    private let app = XCUIApplication()

    private func launch(fixedOrder: Bool = true) {
        continueAfterFailure = false
        app.launchArguments = ["-AppleLanguages", "(en)", "-rulerLanguage", "en", "--ruler-ui-test"]
        if fixedOrder {
            app.launchArguments += ["-homeModuleOrder", "ar,height,laser,phone,object,level,protractor"]
        }
        app.launch()
        XCTAssertTrue(card("ar").waitForExistence(timeout: 20))
    }

    private func card(_ name: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: "home.card." + name).firstMatch
    }

    private func center(_ name: String) -> XCUICoordinate {
        let element = card(name)
        XCTAssertTrue(element.isHittable, "Expected a visible card: " + name)
        return element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    }

    private func waitForY(_ name: String, near expected: CGFloat) {
        let element = card(name)
        let start = Date()
        while Date().timeIntervalSince(start) < 5 {
            if element.exists && abs(element.frame.midY - expected) < 10 { return }
            Thread.sleep(forTimeInterval: 0.15)
        }
        XCTAssertEqual(element.frame.midY, expected, accuracy: 10, name)
    }

    func testShortTapOpensScreenRulerAndReturns() {
        launch()
        center("phone").tap()
        let back = app.buttons["Back"].firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 10))
        back.tap()
        XCTAssertTrue(card("ar").waitForExistence(timeout: 8))
    }

    func testScreenRulerUnitSwitchUpdatesReadingAndRetainsSelection() {
        launch()
        center("phone").tap()
        let units = app.buttons["screenRuler.units"]
        let reading = app.staticTexts["screenRuler.distance"]
        XCTAssertTrue(units.waitForExistence(timeout: 10))
        XCTAssertTrue(units.isHittable)
        XCTAssertTrue(reading.waitForExistence(timeout: 5))
        let original = units.value as? String
        XCTAssertTrue(original == "cm" || original == "in")
        let next = original == "cm" ? "in" : "cm"
        XCTAssertTrue(reading.label.hasSuffix(" " + (original ?? "")))
        units.tap()
        let updated = NSPredicate(format: "value == %@", next)
        expectation(for: updated, evaluatedWith: units)
        waitForExpectations(timeout: 5)
        XCTAssertTrue(reading.label.hasSuffix(" " + next))
        app.buttons["Back"].firstMatch.tap()
        XCTAssertTrue(card("ar").waitForExistence(timeout: 8))
        center("phone").tap()
        XCTAssertTrue(units.waitForExistence(timeout: 8))
        XCTAssertEqual(units.value as? String, next)
        XCTAssertTrue(reading.label.hasSuffix(" " + next))
        units.tap()
        expectation(for: NSPredicate(format: "value == %@", original ?? ""), evaluatedWith: units)
        waitForExpectations(timeout: 5)
        XCTAssertTrue(reading.label.hasSuffix(" " + (original ?? "")))
    }

    func testSlideStartingOnCardsScrollsBothWaysWithoutMovingTiles() {
        launch()
        let start = card("phone").frame
        let touch = center("phone")
        touch.press(forDuration: 0.025, thenDragTo: touch.withOffset(CGVector(dx: 0, dy: -315)))
        let bottom = card("protractor")
        XCTAssertTrue(bottom.waitForExistence(timeout: 5))
        XCTAssertTrue(bottom.isHittable)
        let moved = card("phone").frame.midY
        print("HOME_SCROLL initialY=\(start.midY) movedY=\(moved)")
        XCTAssertLessThan(moved, start.midY - 60)
        let down = center("level")
        down.press(forDuration: 0.025, thenDragTo: down.withOffset(CGVector(dx: 0, dy: 340)))
        waitForY("phone", near: start.midY)
        XCTAssertEqual(card("phone").frame.midX, start.midX, accuracy: 6)
        XCTAssertTrue(card("ar").isHittable)
        XCTAssertLessThan(card("ar").frame.midX, card("height").frame.midX)
        XCTAssertLessThan(card("laser").frame.midX, card("phone").frame.midX)
    }

    func testStationaryHoldDoesNotOpenOrMoveCard() {
        launch()
        let before = card("phone").frame
        center("phone").press(forDuration: 0.7)
        XCTAssertTrue(card("phone").isHittable)
        waitForY("phone", near: before.midY)
        XCTAssertEqual(card("phone").frame.midX, before.midX, accuracy: 6)
        center("phone").tap()
        XCTAssertTrue(app.buttons["Back"].firstMatch.waitForExistence(timeout: 10))
    }

    func testHoldDragInsertsInOrderAndPersistsAcrossLaunch() {
        launch(fixedOrder: false)
        // Move the fourth card to the second slot. Both displaced cards must
        // move forward one slot, with no swap or accidental navigation.
        let firstFour = ["ar", "height", "laser", "phone"].sorted { a, b in
            let x = card(a).frame, y = card(b).frame
            return abs(x.midY - y.midY) < 10 ? x.midX < y.midX : x.midY < y.midY
        }
        let slots = firstFour.map { card($0).frame }
        let moved = firstFour[3]
        let expected = [firstFour[0], moved, firstFour[1], firstFour[2]]
        let start = center(moved)
        let target = center(firstFour[1])
        start.press(forDuration: 0.75, thenDragTo: target)
        waitForY(moved, near: slots[1].midY)
        func checkOrder() {
            for (index, name) in expected.enumerated() {
                let tile = card(name)
                XCTAssertTrue(tile.isHittable)
                XCTAssertEqual(tile.frame.midX, slots[index].midX, accuracy: 8, name)
                XCTAssertEqual(tile.frame.midY, slots[index].midY, accuracy: 8, name)
            }
        }
        checkOrder()
        print("HOME_REORDER confirmed insertion with neighbours: \(expected)")
        app.terminate()
        launch(fixedOrder: false)
        checkOrder()
        print("HOME_REORDER confirmed persistence")
        // Put the grid back in its pre-test layout.
        let restore = center(moved)
        restore.press(forDuration: 0.75, thenDragTo: center(firstFour[2]))
        waitForY(moved, near: slots[3].midY)
    }

    func testSoftAndHardPaywallCloseVisibility() {
        app.launchArguments = ["-AppleLanguages", "(en)", "--ruler-test-soft-paywall"]
        app.launch()
        let close = app.buttons["paywall.close"]
        XCTAssertTrue(close.waitForExistence(timeout: 15))
        close.tap()
        XCTAssertTrue(card("ar").waitForExistence(timeout: 10))
        app.terminate()
        app.launchArguments = ["-AppleLanguages", "(en)", "--ruler-test-hard-paywall"]
        app.launch()
        XCTAssertTrue(app.buttons["Restore Purchases"].firstMatch.waitForExistence(timeout: 15))
        XCTAssertFalse(app.buttons["paywall.close"].exists)
    }

    func testHeightDiagnosticsOnlyInHeightCameraWhenDeveloperModeIsOn() {
        continueAfterFailure = false
        app.launchArguments = ["-AppleLanguages", "(en)", "-rulerLanguage", "en", "--ruler-ui-test", "-developerMode", "YES"]
        app.launch()
        center("height").tap()
        XCTAssertTrue(app.staticTexts["height.debug.status"].waitForExistence(timeout: 15))
        app.terminate()
        app.launchArguments = ["-AppleLanguages", "(en)", "-rulerLanguage", "en", "--ruler-ui-test", "-developerMode", "NO"]
        app.launch()
        center("height").tap()
        XCTAssertTrue(app.navigationBars["Measure Height"].waitForExistence(timeout: 15))
        XCTAssertFalse(app.staticTexts["height.debug.status"].exists)
    }

    func testPaywallShowsSubscriptionBenefits() {
        continueAfterFailure = false
        app.launchArguments = ["-AppleLanguages", "(en)", "-rulerLanguage", "en",
                               "--ruler-ui-test", "--ruler-test-soft-paywall"]
        app.launch()
        let benefits = app.staticTexts["paywall.subscription.benefits"]
        XCTAssertTrue(benefits.waitForExistence(timeout: 15))
        XCTAssertEqual(benefits.label, "Unlock AR ruler, height, distance and more.")
        let terms = app.staticTexts["paywall.subscription.terms"]
        XCTAssertTrue(terms.waitForExistence(timeout: 5))
        XCTAssertEqual(terms.label, "7-day free trial for eligible users. Renews weekly until canceled.")
    }
}
