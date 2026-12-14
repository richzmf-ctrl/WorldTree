import XCTest

/// Launch-level checks on the simulator with the synthetic demonstration data (no real people).
final class WorldFamilyTreeDNAUITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    func screenshot(_ app: XCUIApplication, _ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    /// Waits for an element; on failure, prints the accessibility tree so CI logs show what was on screen.
    func expect(_ e: XCUIElement, _ app: XCUIApplication, timeout: TimeInterval, _ message: String) {
        if !e.waitForExistence(timeout: timeout) {
            print("UI-TREE-BEGIN\n\(app.debugDescription)\nUI-TREE-END")
            screenshot(app, "failure")
            XCTFail(message)
        }
    }

    func testOnboardingDemoTreeAndJarvis() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-uiTestingFreshStart"]
        app.launch()

        let demo = app.buttons["onboarding.demo"]
        XCTAssertTrue(demo.waitForExistence(timeout: 30), "Onboarding should offer the demonstration data")
        screenshot(app, "01-onboarding")
        demo.tap()

        let treeTab = app.tabBars.buttons["Family Tree"]
        XCTAssertTrue(treeTab.waitForExistence(timeout: 15))
        screenshot(app, "02-home")
        treeTab.tap()
        let root = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Alex Sample'")).firstMatch
        expect(root, app, timeout: 20, "The demo root person should be drawn in the tree")
        screenshot(app, "03-tree")

        app.tabBars.buttons["J.A.R.V.I.S."].tap()
        let input = app.descendants(matching: .any).matching(identifier: "jarvis.input").firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 10))
        input.tap()
        input.typeText("Explain exactly how I am related to Rosalind Demonstra")
        app.buttons["Send"].tap()
        let answer = app.staticTexts.containing(NSPredicate(format: "label CONTAINS[c] 'cousin'")).firstMatch
        expect(answer, app, timeout: 60, "J.A.R.V.I.S. should explain the documented cousin relationship")
        screenshot(app, "04-jarvis")

        if app.keyboards.count > 0 { app.swipeDown() }
        app.tabBars.buttons["Discover"].tap()
        let royal = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'RoyalLines'")).firstMatch
        expect(royal, app, timeout: 10, "Discover should list the FameLines engines")
        screenshot(app, "05-discover")
    }
}
