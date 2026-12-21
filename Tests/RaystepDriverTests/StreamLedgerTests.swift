import XCTest

@testable import RaystepDriver

final class StreamLedgerTests: XCTestCase {
  let start = ContinuousClock.now
  func at(_ ms: Int) -> ContinuousClock.Instant { start + .milliseconds(ms) }

  /// A stream that showed content at 0 ms and then idle frames every 20 ms up to `last`.
  func quiet(until last: Int, lag: Int = 4) -> StreamLedger {
    var ledger = StreamLedger(gap: .milliseconds(150))
    ledger.record(.frame(.complete, shown: at(0), arrived: at(lag)))
    for ms in stride(from: 20, through: last, by: 20) {
      ledger.record(.frame(.idle, shown: at(ms), arrived: at(ms + lag)))
    }
    return ledger
  }

  func testIdleFramesFromBeforeTheCaptureToAfterTheCheckProveTheView() {
    let ledger = quiet(until: 700)
    XCTAssertEqual(ledger.phase, .live)
    XCTAssertEqual(ledger.proof(since: at(100), through: at(690)), .unchanged)
  }

  func testNewContentAfterTheCaptureLeavesDoubt() {
    var ledger = quiet(until: 400)
    ledger.record(.frame(.complete, shown: at(420), arrived: at(424)))
    for ms in stride(from: 440, through: 700, by: 20) {
      ledger.record(.frame(.idle, shown: at(ms), arrived: at(ms + 4)))
    }
    XCTAssertEqual(ledger.proof(since: at(100), through: at(690)), .doubt("new content"))
    // The same stream proves a later capture that already showed that content.
    XCTAssertEqual(ledger.proof(since: at(430), through: at(690)), .unchanged)
  }

  func testAChangeShownBeforeTheCaptureButDeliveredAfterItStillLeavesDoubt() {
    var ledger = quiet(until: 80)
    ledger.record(.frame(.complete, shown: at(95), arrived: at(130)))
    ledger.record(.frame(.idle, shown: at(300), arrived: at(304)))
    XCTAssertEqual(ledger.proof(since: at(100), through: at(250)), .doubt("new content"))
  }

  func testTheLatestFrameMustBeShownAfterTheCheckBegan() {
    let ledger = quiet(until: 600)
    // The last idle frame was on screen at 600 ms; a change since then isn't reported yet.
    XCTAssertEqual(ledger.proof(since: at(100), through: at(610)), .waiting)
  }

  func testAStreamThatStartedAfterTheCaptureLeavesDoubt() {
    let ledger = quiet(until: 700)
    XCTAssertEqual(
      ledger.proof(since: at(2), through: at(500)), .doubt("stream started after the capture"))
    XCTAssertEqual(
      StreamLedger(gap: .milliseconds(150)).proof(since: at(0), through: at(1)),
      .doubt("stream starting"))
  }

  func testAStallAcrossTheCaptureOrSinceItLeavesDoubt() {
    var ledger = quiet(until: 80)
    ledger.record(.frame(.idle, shown: at(300), arrived: at(304)))
    ledger.record(.frame(.idle, shown: at(320), arrived: at(324)))
    XCTAssertEqual(ledger.proof(since: at(100), through: at(310)), .doubt("stream stalled"))
    // A stall that ended before the capture doesn't matter.
    for ms in stride(from: 340, through: 600, by: 20) {
      ledger.record(.frame(.idle, shown: at(ms), arrived: at(ms + 4)))
    }
    XCTAssertEqual(ledger.proof(since: at(330), through: at(590)), .unchanged)
  }

  func testAFrameItCantPlaceLeavesDoubtForEarlierCaptures() {
    var ledger = quiet(until: 300)
    ledger.record(.unplaced(arrived: at(310)))
    ledger.record(.frame(.idle, shown: at(320), arrived: at(324)))
    XCTAssertEqual(ledger.proof(since: at(100), through: at(315)), .doubt("stream stalled"))
    XCTAssertEqual(ledger.proof(since: at(312), through: at(315)), .unchanged)
  }

  func testABlankSuspendedOrStoppedStreamIsNeverTrustedAgain() {
    for status in [StreamLedger.Status.blank, .suspended, .stopped] {
      var ledger = quiet(until: 300)
      ledger.record(.frame(status, shown: at(310), arrived: at(312)))
      ledger.record(.frame(.idle, shown: at(330), arrived: at(332)))
      XCTAssertEqual(ledger.phase, .broken)
      XCTAssertEqual(ledger.proof(since: at(320), through: at(325)), .doubt("stream stopped"))
    }
    var stopped = quiet(until: 300)
    stopped.record(.stopped)
    stopped.record(.frame(.idle, shown: at(330), arrived: at(332)))
    XCTAssertEqual(stopped.proof(since: at(100), through: at(300)), .doubt("stream stopped"))
  }

  func testARestartedStreamCountsAsNewContent() {
    var ledger = quiet(until: 300)
    ledger.record(.frame(.started, shown: at(310), arrived: at(312)))
    ledger.record(.frame(.idle, shown: at(330), arrived: at(332)))
    XCTAssertEqual(ledger.proof(since: at(100), through: at(320)), .doubt("new content"))
  }
}
