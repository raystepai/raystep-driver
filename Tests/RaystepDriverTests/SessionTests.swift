import AppKit
import XCTest

@_spi(Raystep) @testable import RaystepDriver

final class SessionTests: XCTestCase {
  func testChangingFocusCanRecoverOnTheFinalReadButPrivateContentStops() async throws {
    var reads = 0
    let fresh = try await Target.readView {
      reads += 1
      if reads <= 2 { throw CaptureIssue.focusUnknown }
      return reads
    }
    XCTAssertEqual(fresh, 3)

    reads = 0
    do {
      try await Target.readView {
        reads += 1
        if reads == 1 { throw CaptureIssue.focusUnknown }
        throw CaptureIssue.protectedInput
      }
      XCTFail("Accepted an unreadable view")
    } catch CaptureIssue.protectedInput {}
    XCTAssertEqual(reads, 2)
  }

  func testOneShotObservationsAndStopDuringApproval() throws {
    var state = Sharing()
    let old = state.observe()
    let now = state.observe()
    XCTAssertFalse(state.begin(old))
    XCTAssertTrue(state.begin(now))
    XCTAssertFalse(state.begin(now))
    state.stop()
    XCTAssertFalse(state.canSend)
    state.finish(.verified)
    XCTAssertFalse(state.begin(state.observe()))
  }

  func testAnUncertainWriteNeedsLocalInterventionEvenAfterAnotherObservation() {
    var state = Sharing()
    let first = state.observe()
    XCTAssertTrue(state.begin(first))
    state.finish(.unconfirmed)
    let next = state.observe()
    XCTAssertFalse(state.begin(next))
    state.resumeAfterReview()
    XCTAssertFalse(state.begin(next))
    let fresh = state.observe()
    XCTAssertTrue(state.begin(fresh))
    state.finish(.notSent)
    XCTAssertFalse(state.begin(fresh))
  }

  func testNoAgentCanSelectDriveLaunchAnAppOrHoldKeys() throws {
    for line in [
      "open Calculator", "hold cmd", "release cmd", "note remember", "task Do this",
      "click 1000 5", "type abc\nkey return", "key cmd+q",
    ] {
      XCTAssertThrowsError(try DriverAction(line), line)
    }
    XCTAssertEqual(try DriverAction("scroll 500 420 0 -240").step.dy, -240)
    XCTAssertEqual(try DriverAction("type Café 🌳").step.text, "Café 🌳")
  }

  @MainActor func testOnlyAMissingApplicationIsANonMatch() throws {
    let unknown = "Draft " + UUID().uuidString
    XCTAssertNil(try Target.installedApplication(unknown))
    XCTAssertThrowsError(try Target.application(unknown))
    XCTAssertThrowsError(try Target.installedApplication("https://example.org"))
    XCTAssertEqual(try Target.installedApplication("Finder")?.lastPathComponent, "Finder.app")
  }

  func testSearchSubmissionBelongsToOneFieldValueAndRequest() throws {
    let held = HeldInput()
    let field = AXUIElementCreateApplication(getpid())
    let first = SearchSubmission(field: field, value: 42, request: "one")
    held.submitted = first
    XCTAssertThrowsError(try held.checkSubmission(first))
    XCTAssertNoThrow(try held.checkSubmission(.init(field: field, value: 43, request: "one")))
    XCTAssertNoThrow(try held.checkSubmission(.init(field: field, value: 42, request: "two")))
    XCTAssertNoThrow(try held.checkSubmission(nil))
    held.reset()
    XCTAssertNoThrow(try held.checkSubmission(first))
  }

  func testTypedTextIsLiteral() throws {
    let text = "  3  words, \"quoted\" 🌳  "
    let insert = try DriverAction("type " + text)
    XCTAssertEqual(insert.step.text, text)
    let fill = try DriverAction("type #12 " + text)
    XCTAssertEqual(fill.step.element, 12)
    XCTAssertEqual(fill.step.text, text)
    XCTAssertThrowsError(try DriverAction("type #101 Hello"))
  }

  func testStaleFocusAndWindowStopEvenWithIdenticalPixels() throws {
    var frame = Frame(
      jpeg: Data([1]), bounds: CGRect(x: 0, y: 0, width: 440, height: 250),
      controls: [], captured: .now)
    let key = try Command.read("key return")
    var changed = frame
    changed.keyboardFocus = AXUIElementCreateApplication(getpid())
    XCTAssertEqual(frame.recheck(changed, step: key, reviewed: true), .changed)
    frame.followedID = 2
    changed = frame
    changed.followedID = 3
    XCTAssertEqual(frame.recheck(changed, step: key, reviewed: true), .changed)
  }

  func testChangingDocumentOrTabRevokesAnExistingShare() {
    let window = AXUIElementCreateApplication(getpid())
    let first = SharedDocument(window: window, tab: nil, location: 1)
    var state = Sharing()
    XCTAssertTrue(state.accept(first))
    let view = state.observe()
    XCTAssertFalse(state.accept(SharedDocument(window: window, tab: nil, location: 2)))
    XCTAssertTrue(state.stopped)
    XCTAssertFalse(state.begin(view))
    XCTAssertFalse(state.accept(first))

    var other = Sharing()
    XCTAssertTrue(other.accept(first))
    XCTAssertFalse(other.accept(SharedDocument(window: window, tab: window, location: 1)))
    XCTAssertTrue(other.stopped)
  }

  func testSettleAndPrivacyGuards() throws {
    XCTAssertTrue(Settle.applies(to: try Command.read("key return")))
    XCTAssertFalse(Settle.applies(to: try Command.read("scroll 500 500 0 -240")))
    XCTAssertGreaterThan(Settle.coveredDelay(uptime: 1.65, elapsed: .zero), Settle.after)
    XCTAssertTrue(CaptureScope.sensitiveLabel("oneTimeCode"))
    XCTAssertFalse(
      CaptureScope(excluded: "example.private", own: "driver").visible("EXAMPLE.private"))
  }
}
