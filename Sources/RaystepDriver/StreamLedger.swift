import Foundation

/// What a screen stream on the shared view reported, so the recheck before input can tell
/// whether the pixels of the planning capture are still current without taking and encoding a
/// second screenshot. It never stands in for Accessibility, which the recheck reads afresh, and
/// it proves only "nothing changed anywhere in the view". Any doubt means a full recheck.
///
/// ScreenCaptureKit marks a frame `idle` when the view has nothing new since the frame before
/// it. A run of idle frames from before the planning capture to after the recheck began is the
/// proof. A frame with new content, a stream that started late, stalled, stopped or went blank,
/// or no frame shown since the recheck began, leaves doubt.
public struct StreamLedger {
  /// A frame's status, as ScreenCaptureKit reports it.
  public enum Status: Equatable { case started, complete, idle, blank, suspended, stopped }

  /// The stream's lifecycle. A stream that reported anything other than frames with content or
  /// idle frames is never trusted again; the watch starts a new one.
  public enum Phase: Equatable { case starting, live, broken }

  public enum Event {
    /// A frame: its status, when its content was on screen, and when it reached Raystep.
    case frame(Status, shown: ContinuousClock.Instant, arrived: ContinuousClock.Instant)
    /// A frame without a display time, which can't place what it shows.
    case unplaced(arrived: ContinuousClock.Instant)
    /// The stream stopped or failed.
    case stopped
  }

  public enum Proof: Equatable {
    case unchanged
    /// Nothing changed so far, but no frame was shown since the check began. The next frame
    /// settles it.
    case waiting
    case doubt(String)
  }

  public private(set) var phase = Phase.starting
  /// The longest silence between two frames that doesn't count as a stall. A frame the stream
  /// dropped would hide a change from the idle frames after it.
  public let gap: Duration
  private var first: ContinuousClock.Instant?
  private var latestArrival: ContinuousClock.Instant?
  private var latestShown: ContinuousClock.Instant?
  /// When the latest frame with new content arrived.
  private var latestChange: ContinuousClock.Instant?
  /// When the latest frame after a stall or an unplaced frame arrived.
  private var latestDoubt: ContinuousClock.Instant?
  #if DEBUG
    /// Frames by status and the longest silence, for the eval's trace.
    public private(set) var counts: [String: Int] = [:]
    public private(set) var longestGap = Duration.zero
  #endif

  public init(gap: Duration) { self.gap = gap }

  /// The single transition function: every stream callback goes through here.
  public mutating func record(_ event: Event) {
    guard phase != .broken else { return }
    switch event {
    case .stopped:
      phase = .broken
    case .unplaced(let arrived):
      arrive(at: arrived)
      latestDoubt = arrived
    case .frame(let status, let shown, let arrived):
      #if DEBUG
        counts["\(status)", default: 0] += 1
      #endif
      switch status {
      case .blank, .suspended, .stopped:
        phase = .broken
        return
      case .started, .complete:
        latestChange = arrived
      case .idle: break
      }
      arrive(at: arrived)
      latestShown = max(latestShown ?? shown, shown)
      phase = .live
    }
  }

  private mutating func arrive(at time: ContinuousClock.Instant) {
    if let latestArrival, time - latestArrival > gap { latestDoubt = time }
    #if DEBUG
      if let latestArrival { longestGap = max(longestGap, time - latestArrival) }
    #endif
    if first == nil { first = time }
    latestArrival = max(latestArrival ?? time, time)
  }

  /// Whether the view shows what it showed when a capture started at `capture`, through
  /// `check`, the moment the recheck began. Counting by arrival is conservative: a frame with
  /// new content that arrives after the capture leaves doubt even if it shows an older change.
  public func proof(since capture: ContinuousClock.Instant, through check: ContinuousClock.Instant)
    -> Proof
  {
    switch phase {
    case .broken: return .doubt("stream stopped")
    case .starting: return .doubt("stream starting")
    case .live: break
    }
    guard let first, first < capture else { return .doubt("stream started after the capture") }
    if let latestChange, latestChange >= capture { return .doubt("new content") }
    if let latestDoubt, latestDoubt >= capture { return .doubt("stream stalled") }
    guard let latestShown, latestShown >= check else { return .waiting }
    return .unchanged
  }
}
