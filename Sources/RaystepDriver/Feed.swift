import Foundation
import ScreenCaptureKit

private final class Output: NSObject, SCStreamOutput, SCStreamDelegate {
  enum Update {
    case changed
    case image(CMSampleBuffer, UInt64)
  }
  let updates: AsyncThrowingStream<Update, Error>
  let sink: AsyncThrowingStream<Update, Error>.Continuation
  private let images: Bool
  public init(images: Bool = false) {
    self.images = images
    // Keep a wake-up for Feed. Never queue pixels for a later request.
    (updates, sink) = AsyncThrowingStream.makeStream(
      bufferingPolicy: .bufferingNewest(images ? 0 : 1))
  }
  func stream(_ stream: SCStream, didStopWithError error: Error) { sink.finish(throwing: error) }
  func stream(
    _ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType
  ) {
    guard type == .screen, buffer.isValid,
      let info = CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false)
        as? [[SCStreamFrameInfo: Any]],
      let raw = info.first?[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete
    else { return }
    if !images {
      sink.yield(.changed)
    } else if let shown = (info.first?[.displayTime] as? NSNumber)?.uint64Value,
      buffer.imageBuffer != nil
    {
      sink.yield(.image(buffer, shown))
    }
  }

  func image(since start: ContinuousClock.Instant, tick: UInt64) async -> CMSampleBuffer? {
    // Display timestamps can be slightly ahead of delivery. Don't even accept
    // callbacks until one refresh after the request. Unrequested samples are dropped.
    do {
      try await Task.sleep(until: start + ViewWatch.margin, clock: .continuous)
    } catch { return nil }
    let timeout = Task {
      try await Task.sleep(for: .milliseconds(150))
      sink.finish()
    }
    defer { timeout.cancel() }
    var iterator = updates.makeAsyncIterator()
    while let update = try? await iterator.next() {
      if case .image(let buffer, let shown) = update, shown >= tick { return buffer }
    }
    return nil
  }
}

/// Reuse the connection to one chosen window during a burst of actions. Requests still
/// require a new frame, current window ownership and a fresh check of every private field.
@_spi(Raystep) public actor WindowFrames {
  private let target: Target
  private var active: (stream: SCStream, output: Output, source: Target.Selection)?
  private var reading = false
  private var idle: Task<Void, Never>?
  public var running: Bool { active != nil }

  public init(_ target: Target) { self.target = target }

  deinit {
    idle?.cancel()
    active?.stream.stopCapture(completionHandler: nil)
  }

  public func stop() {
    idle?.cancel()
    active?.output.sink.finish()
    active?.stream.stopCapture(completionHandler: nil)
    active = nil
  }

  func capture(
    startCapture: (SCStream, @escaping @Sendable (Error?) -> Void) -> Void = {
      $0.startCapture(completionHandler: $1)
    }
  ) async throws -> Frame? {
    guard !reading else { return nil }
    reading = true
    defer { reading = false }
    idle?.cancel()
    // A timeout, exclusion, cancellation or failed privacy check must close the stream.
    idle = nil
    defer { if idle == nil { stop() } }
    let start = ContinuousClock.now
    let tick = mach_absolute_time()
    if active == nil {
      let (filter, selection, configuration) = try await target.source()
      configuration.minimumFrameInterval = ViewWatch.interval
      let output = Output(images: true)
      let camera = SCStream(filter: filter, configuration: configuration, delegate: output)
      do {
        try camera.addStreamOutput(
          output, type: .screen, sampleHandlerQueue: DispatchQueue(label: "app.raystep.window"))
      } catch {
        try Task.checkCancellation()
        return nil
      }
      // The service can disappear without calling back. Let the same deadline
      // cover startup and frame delivery, then fall back to a still.
      startCapture(camera) { [sink = output.sink] error in
        if let error { sink.finish(throwing: error) }
      }
      active = (camera, output, selection)
    }
    guard let active else { return nil }
    guard active.source.scope == Target.scope else { throw CaptureIssue.hiddenApp }
    target.primeAccessibility(in: active.source)
    let buffer = await active.output.image(since: start, tick: tick)
    try Task.checkCancellation()
    guard let buffer, self.active?.stream === active.stream,
      let selection = try target.windowSelection(), active.source.bounds == selection.bounds,
      active.source.scope == selection.scope
    else { return nil }
    guard AXIsProcessTrusted() else { throw CaptureIssue.focusUnknown }
    let frame = try target.frame(buffer, in: selection, at: start)
    idle = Task { [weak self] in
      do { try await Task.sleep(for: .milliseconds(700)) } catch { return }
      await self?.stopIfIdle()
    }
    return frame
  }

  private func stopIfIdle() {
    if !reading && !Task.isCancelled { stop() }
  }
}
@_spi(Raystep) public struct Feed {
  public let frames: AsyncThrowingStream<Frame, Error>
  public let worker: Task<Void, Never>
  private let sink: AsyncThrowingStream<Frame, Error>.Continuation
  private let target: Target

  /// Evidence from this input alone. A value read back from a control
  /// confirms the write, but doesn't supply pixels to the planner.
  public enum Evidence {
    case pending, readback, view(Frame)
  }

  /// Watch a slow window only until a change arrives or the quiet-window check is due.
  public static func afterInput(in target: Target, previous: Frame, evidence: Evidence = .pending) async throws
    -> Frame
  {
    try Task.checkCancellation()
    switch evidence {
    case .readback:
      return try await target.capture()
    case .view(let verified):
      if verified.pixelSource == .captured, verified.captured > previous.captured,
        verified.identity == previous.identity, verified.masks == previous.masks
      {
        return verified
      }
      return try await target.capture()
    case .pending:
      break
    }
    let deadline = ContinuousClock.now + .milliseconds(650)
    // Start looking after the first paint. The full quiet-window deadline
    // and the separate settling checks before further input still apply.
    try await Task.sleep(for: .milliseconds(30))
    func ready(_ frame: Frame) -> Bool {
      frame.captured >= deadline || previous.identity != frame.identity
        || previous.jpeg != frame.jpeg || previous.context != frame.context
    }
    let first = try await target.capture()
    if ready(first) { return first }
    if target.frames == nil {
      // Starting a stream just for the wait can change the title bar.
      // Keep using protected stills and count capture time in the interval.
      var sample = first
      repeat {
        let next = sample.captured + .milliseconds(120)
        try await Task.sleep(until: min(deadline, next), clock: .continuous)
        sample = try await target.capture()
      } while !ready(sample)
      return sample
    }
    let feed = Feed(target)
    let probe = feed.probe(at: deadline)
    defer {
      probe.cancel()
      feed.worker.cancel()
    }
    for try await frame in feed.frames {
      try Task.checkCancellation()
      if ready(frame) { return frame }
    }
    throw CancellationError()
  }
  private func probe(at deadline: ContinuousClock.Instant) -> Task<Void, Never> {
    Task {
      do {
        try await Task.sleep(until: deadline, clock: .continuous)
        let frame = try await target.capture()
        try Task.checkCancellation()
        sink.yield(frame)
      } catch {
        if !Task.isCancelled { sink.finish(throwing: error) }
      }
    }
  }
  public init(_ target: Target) {
    let (frames, sink) = AsyncThrowingStream<Frame, Error>.makeStream(
      bufferingPolicy: .bufferingNewest(1))
    self.sink = sink
    self.target = target
    self.frames = frames
    worker = Task.detached(priority: .userInitiated) {
      do {
        // Rebind the same target on window moves and display app launches.
        while !Task.isCancelled {
          let output = Output()
          let (filter, selection, c) = try await target.source()
          let stream = SCStream(filter: filter, configuration: c, delegate: output)
          try stream.addStreamOutput(
            output, type: .screen,
            sampleHandlerQueue: DispatchQueue(label: "app.raystep.frames", qos: .userInitiated))
          try Task.checkCancellation()
          try await stream.startCapture()
          defer { stream.stopCapture(completionHandler: nil) }
          var changes = Changes()
          for try await _ in output.updates {
            try Task.checkCancellation()
            let source = try await target.source()
            let current = source.1
            guard current.bounds == selection.bounds, current.processes == selection.processes,
              current.followedID == selection.followedID,
              current.focusedWindow == selection.focusedWindow
            else { break }
            // Stream pixels can differ slightly from a still of the same window.
            // Use the stream to wake us, then use the same capture path as approval.
            let frame = try await target.snapshot(source)
            if changes.accept(frame.jpeg, bounds: current.bounds) { sink.yield(frame) }
          }
        }
        sink.finish()
      } catch { sink.finish(throwing: error) }
    }
  }
}

public struct Changes {
  private var previous: Data?
  private var area: CGRect?
  public init() {}
  public mutating func accept(_ jpeg: Data, bounds: CGRect = .zero) -> Bool {
    if previous == jpeg && bounds == area { return false }
    previous = jpeg
    area = bounds
    return true
  }
}
