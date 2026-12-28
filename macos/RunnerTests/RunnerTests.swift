import Cocoa
import XCTest

class RunnerTests: XCTestCase {
  func testDevelopmentContainer() {
    XCTAssertEqual(Bundle.main.bundleIdentifier, "de.khonager.trace.macos.dev")
  }
}
