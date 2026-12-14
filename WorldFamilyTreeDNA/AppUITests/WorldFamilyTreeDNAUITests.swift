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
        XCTAssertTrue(root.waitForExistence(timeout: 20), "The demo root person should be drawn in the tree")
        screenshot(app, "03-tree")

        app.tabBars.buttons["J.A.R.V.I.S."].tap()
        let input = app.descendants(matching: .any).matching(identifier: "jarvis.input").firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 10))
        input.tap()
        input.typeText("Explain exactly how I am related to Rosalind Demonstra")
        app.buttons["Send"].tap()
        let answer = app.staticTexts.containing(NSPredicate(format: "label CONTAINS[c] 'cousin'")).firstMatch
        XCTAssertTrue(answer.waitForExistence(timeout: 60), "J.A.R.V.I.S. should explain the documented cousin relationship")
        screenshot(app, "04-jarvis")

        app.tabBars.buttons["Discover"].tap()
        let royal = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'RoyalLines'")).firstMatch
        XCTAssertTrue(royal.waitForExistence(timeout: 10))
        screenshot(app, "05-discover")
    }
}
