import XCTest

@MainActor
final class AccountScrollUITests: XCTestCase {
  /// The List-based Account screen crashed in UIKit's focus system on iPad after scrolling.
  func testAccountSurvivesScrollingToTheEnd() {
    let app = XCUIApplication()
    app.launchArguments = ["-ui-testing-authenticated", "-overview-fixture", "design"]
    app.launch()
    XCTAssertTrue(app.buttons["account.open"].waitForExistence(timeout: 15))
    app.buttons["account.open"].tap()
    let list = app.scrollViews["account.list"]
    XCTAssertTrue(list.waitForExistence(timeout: 5))

    for _ in 0..<4 { list.swipeUp() }
    let signOut = app.buttons["Sign out of Organized Glitter"]
    XCTAssertTrue(signOut.wait(for: \.isHittable, toEqual: true, timeout: 5))
    for _ in 0..<4 { list.swipeDown() }

    let editName = app.buttons["Edit profile name"]
    XCTAssertTrue(editName.wait(for: \.isHittable, toEqual: true, timeout: 5))
    XCTAssertEqual(app.state, .runningForeground)
    XCTAssertTrue(list.exists)
  }
}
