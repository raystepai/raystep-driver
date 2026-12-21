import Foundation
import ScreenCaptureKit

/// A stream on the shared window for the length of a Drive task, so the recheck before input can tell
/// whether the planning capture still shows the view without taking and encoding a second
/// screenshot. Each frame goes into a `StreamLedger` as new content or unchanged.
///
/// ScreenCaptureKit can't say that by itself here: on this Mac a window stream marks every frame
/// complete with the whole window dirty, even for a still Calculator (measured at 10 and 60
/// frames a second, scaled and full size). So the watch compares each frame's pixels with the
/// frame before it, at the size of the screenshot it stands in for, and keeps only that one
/// frame. A frame identical to the one before is unchanged; anything else is new content.
///
/// Off unless a debug build sets `RAYSTEP_WATCH=1`: it saves about 60 ms only on pixel checks of
/// a still view, and its cost, one full-size compare per display refresh, isn't measured.
@_spi(Raystep) public final class ViewWatch: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
  /// The target it watches.
  let target: UInt64
  /// One frame per display refresh, so a change that reaches the screen reaches the watch.
  static let interval = CMTime(value: 1, timescale: 60)
  /// A silence longer than this between frames counts as a stall.
  static let gap = Duration.milliseconds(250)
  /// The proof needs a frame shown at least this long after the recheck began, more than one
  /// interval, since the display time can be stamped as late as delivery.
  static let margin = Duration.milliseconds(20)
  /// How long the recheck waits for that frame before taking a screenshot instead.
  static let wait = Duration.milliseconds(70)
  private let lock = NSLock()
  private var ledger = StreamLedger(gap: ViewWatch.gap)
  private var selection: Target.Selection?
  private var stream: SCStream?
  private var stopped = false
  private var starting: Task<Void, Never>?
  /// The last frame, to compare the next one with. Touched only on `queue`.
  private var previous: CVPixelBuffer?
  private let queue = DispatchQueue(label: "app.raystep.watch", qos: .userInitiated)
  private static let timebase: mach_timebase_info_data_t = {
    var info = mach_timebase_info_data_t()
    mach_timebase_info(&info)
    return info
  }()
  #if DEBUG
    private var lags: [Int] = []
  #endif

  public static var enabled: Bool {
    #if DEBUG
      ProcessInfo.processInfo.environment["RAYSTEP_WATCH"] == "1"
    #else
      false
    #endif
  }

  /// Watches a window or a followed app's window. A display or the front window can show other
  /// apps and change which windows the stream includes, so they keep the full recheck.
  public init?(_ target: Target) {
    guard Self.enabled, !target.acrossApps else { return nil }
    self.target = target.id
    super.init()
    starting = Task.detached(priority: .userInitiated) { [weak self] in await self?.start(target) }
  }

  private func start(_ target: Target) async {
    do {
      // The screenshot's own filter and size, so the comparison is as fine as the one it
      // replaces.
      let (filter, selection, c) = try await target.source()
      c.minimumFrameInterval = Self.interval
      c.queueDepth = 5
      let stream = SCStream(filter: filter, configuration: c, delegate: self)
      try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
      try Task.checkCancellation()
      try await stream.startCapture()
      let late = lock.withLock {
        self.selection = selection
        self.stream = stream
        return stopped
      }
      if late { try? await stream.stopCapture() }
    } catch {
      lock.withLock { ledger.record(.stopped) }
    }
  }

  public func stop() {
    starting?.cancel()
    let stream = lock.withLock {
      stopped = true
      ledger.record(.stopped)
      defer { self.stream = nil }
      return self.stream
    }
    stream?.stopCapture(completionHandler: nil)
    queue.async { self.previous = nil }
  }

  public func stream(_ stream: SCStream, didStopWithError error: Error) {
    lock.withLock { ledger.record(.stopped) }
  }

  public func stream(
    _ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType
  ) {
    guard type == .screen else { return }
    let arrived = ContinuousClock.now
    let now = mach_absolute_time()
    let info =
      (CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false)
      as? [[SCStreamFrameInfo: Any]])?.first
    guard let raw = info?[.status] as? Int, var status = Self.status(raw),
      let display = (info?[.displayTime] as? NSNumber)?.uint64Value
    else {
      lock.withLock { ledger.record(.unplaced(arrived: arrived)) }
      return
    }
    if status == .complete {
      guard let image = buffer.imageBuffer else {
        lock.withLock { ledger.record(.unplaced(arrived: arrived)) }
        return
      }
      if let previous, Self.same(previous, image) { status = .idle }
      previous = image
    }
    // The display time can lie a little ahead of now.
    let ahead = display > now
    let ticks =
      (ahead ? display - now : now - display) * UInt64(Self.timebase.numer)
      / UInt64(Self.timebase.denom)
    let shown =
      ahead ? arrived + .nanoseconds(Int64(ticks)) : arrived - .nanoseconds(Int64(ticks))
    lock.withLock {
      ledger.record(.frame(status, shown: shown, arrived: arrived))
      #if DEBUG
        lags.append((arrived - shown).ms)
      #endif
    }
  }

  /// Whether two frames hold the same pixels, row by row, ignoring row padding.
  private static func same(_ a: CVPixelBuffer, _ b: CVPixelBuffer) -> Bool {
    let width = CVPixelBufferGetWidth(a), height = CVPixelBufferGetHeight(a)
    guard width == CVPixelBufferGetWidth(b), height == CVPixelBufferGetHeight(b),
      CVPixelBufferGetPixelFormatType(a) == kCVPixelFormatType_32BGRA,
      CVPixelBufferGetPixelFormatType(b) == kCVPixelFormatType_32BGRA,
      CVPixelBufferLockBaseAddress(a, .readOnly) == kCVReturnSuccess
    else { return false }
    defer { CVPixelBufferUnlockBaseAddress(a, .readOnly) }
    guard CVPixelBufferLockBaseAddress(b, .readOnly) == kCVReturnSuccess else { return false }
    defer { CVPixelBufferUnlockBaseAddress(b, .readOnly) }
    guard let first = CVPixelBufferGetBaseAddress(a), let second = CVPixelBufferGetBaseAddress(b)
    else { return false }
    let rowA = CVPixelBufferGetBytesPerRow(a), rowB = CVPixelBufferGetBytesPerRow(b)
    for y in 0..<height where memcmp(first + y * rowA, second + y * rowB, width * 4) != 0 {
      return false
    }
    return true
  }

  private static func status(_ raw: Int) -> StreamLedger.Status? {
    switch SCFrameStatus(rawValue: raw) {
    case .complete: return .complete
    case .idle: return .idle
    case .blank: return .blank
    case .suspended: return .suspended
    case .started: return .started
    case .stopped: return .stopped
    default: return nil
    }
  }

  /// Whether the view still shows the pixels `frame` captured, through `check`, the moment a
  /// recheck that read `current` began. Waits briefly for a frame shown after `check`.
  func proof(for frame: Frame, through check: ContinuousClock.Instant, in current: Target.Selection)
    async -> StreamLedger.Proof
  {
    guard let watched = lock.withLock({ selection }) else { return .doubt("stream starting") }
    guard Self.same(watched, current), frame.bounds == watched.bounds,
      frame.followedID == watched.followedID
    else { return .doubt("another view") }
    let deadline = check + Self.wait
    while true {
      let proof = lock.withLock {
        ledger.proof(since: frame.captured, through: check + Self.margin)
      }
      guard proof == .waiting, ContinuousClock.now < deadline, !Task.isCancelled else {
        return proof == .waiting ? .doubt("no frame since the check") : proof
      }
      try? await Task.sleep(for: .milliseconds(3))
    }
  }

  /// Whether a proof for a capture started at `capture` can still come, so a recheck that needs
  /// pixels reads controls first instead of taking a screenshot straight away.
  func mayProve(since capture: ContinuousClock.Instant) -> Bool {
    lock.withLock {
      let proof = ledger.proof(since: capture, through: capture)
      return selection != nil && (proof == .unchanged || proof == .waiting)
    }
  }

  /// The same window, at the same place, in the same apps and sharing scope. A title can change
  /// with the page it shows, which the frames report.
  private static func same(_ a: Target.Selection, _ b: Target.Selection) -> Bool {
    let focus: Bool
    switch (a.focusedWindow, b.focusedWindow) {
    case (nil, nil): focus = true
    case (let x?, let y?): focus = CFEqual(x, y)
    default: focus = false
    }
    return focus && a.bounds == b.bounds && a.processes == b.processes
      && a.followedID == b.followedID && a.scope == b.scope
  }

  #if DEBUG
    /// Frames by status, the longest silence and how late frames arrive, for the eval's trace.
    public var summary: String {
      lock.withLock {
        let counts = ledger.counts.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }
        let sorted = lags.sorted()
        return "watch: " + counts.joined(separator: ", ") + " · longest gap "
          + "\(ledger.longestGap.ms) ms · lag p50 \(sorted.isEmpty ? -1 : sorted[sorted.count / 2])"
          + " max \(sorted.last ?? -1) ms"
      }
    }
  #endif
}
