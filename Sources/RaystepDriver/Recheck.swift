import AppKit

/// The recheck before input. It always reads the view's controls, focus and private fields
/// afresh. Pixels come from a new screenshot unless the step's check doesn't compare them, or
/// the stream on the view proved the planning capture's pixels are still the view's. Any doubt
/// takes the screenshot, the same full recheck as before the stream existed.
@_spi(Raystep) public extension InputHost {
  func recheck(_ step: Step, planned frame: Frame, in t: Target, reviewed: Bool) async throws
    -> Frame
  {
    #if DEBUG
      let started = ContinuousClock.now
      var doubt = ""
      var frame = frame
      if preapproved { frame.gameKeys = gameKeys }
    #endif
    var fresh: Frame?
    var path = "screenshot"
    var result = Frame.Recheck.needsPixels
    let watch = viewWatch?.target == t.id ? viewWatch : nil
    if readsControlsFirst(step, planned: frame, reviewed: reviewed, watch: watch) {
      let (state, selection) = try await t.currentState()
      fresh = state
      path = "controls"
      result = frame.recheck(state, step: step, reviewed: reviewed)
      // The scroll check and a background drag compare the pixels after input with these.
      if result == .same, [Op.scroll, .drag].contains(step.op) { result = .needsPixels }
      if result == .needsPixels, let watch {
        let proof = await watch.proof(for: frame, through: state.captured, in: selection)
        if proof == .unchanged, let proven = state.proving(frame) {
          fresh = proven
          path = "stream"
          result = frame.recheck(proven, step: step, reviewed: reviewed)
        }
        #if DEBUG
          if case .doubt(let reason) = proof { doubt = " (\(reason))" }
          if proof == .unchanged, path != "stream" { doubt = " (controls differ)" }
        #endif
      }
    }
    if result == .needsPixels {
      let shot = try await t.capture()
      fresh = shot
      path = "screenshot"
      result = frame.recheck(shot, step: step, reviewed: reviewed)
    }
    // A pressed button still fading or a caret's edge isn't a new view. It counts as the same
    // only if the view then holds exactly still and still looks like the planned one; anything
    // still moving, such as a popup fading in, is planned again.
    if result == .settling, let shot = fresh {
      try await Task.sleep(for: Settle.still)
      let again = try await t.capture()
      let held = again.sameImage(as: shot)
      let now = frame.recheck(again, step: step, reviewed: reviewed)
      result = held && [.same, .settling].contains(now) ? .same : .changed
      fresh = again
      #if DEBUG
        path += held ? " · settled after a faint change" : " · still changing"
      #endif
    }
    guard let fresh else { throw ViewChanged() }
    try Task.checkCancellation()
    try checkRecheckAccess()
    #if DEBUG
      trace.append(
        "  recheck: \(path)\(doubt) \((ContinuousClock.now - started).ms) ms · "
          + fresh.timing.line)
    #endif
    guard current(fresh), !reviewed || current(frame), result == .same else {
      #if DEBUG
        trace.append(
          "  recheck: current \(current(fresh)) reviewed-current \(!reviewed || current(frame)) "
            + frame.mismatch(fresh))
      #endif
      try observeAgain()
      throw ViewChanged()
    }
    return fresh
  }

  /// Whether the view already changed while the model decided, read from Accessibility alone,
  /// so a stale step is discarded before its review instead of after approval. It never proves
  /// a view current: the recheck after approval still does that. A quick answer skips the read.
  func changedWhilePlanning(_ step: Step, planned frame: Frame, in t: Target) async -> Bool {
    #if DEBUG
      if ProcessInfo.processInfo.environment["RAYSTEP_RECHECK"] == "full" { return false }
    #endif
    guard ContinuousClock.now - frame.captured > .milliseconds(300),
      let read = try? await t.currentState()
    else { return false }
    return frame.recheck(read.0, step: step, reviewed: true) == .changed
  }

  /// Whether to read controls before deciding on a screenshot: when the step's check doesn't
  /// compare pixels, asked with the planning capture itself, or when the stream may yet prove
  /// them. Otherwise the screenshot comes straight away, so no step reads the view twice for
  /// nothing.
  private func readsControlsFirst(
    _ step: Step, planned frame: Frame, reviewed: Bool, watch: ViewWatch?
  ) -> Bool {
    #if DEBUG
      if ProcessInfo.processInfo.environment["RAYSTEP_RECHECK"] == "full" { return false }
    #endif
    var unread = frame
    unread.pixelSource = .absent
    if frame.recheck(unread, step: step, reviewed: reviewed) == .same,
      ![Op.scroll, .drag].contains(step.op)
    {
      return true
    }
    return frame.pixelSource == .captured && watch?.mayProve(since: frame.captured) == true
  }
}

extension Frame {
  /// The same controls, focused field, selection and private regions in the same view.
  public func sameControls(as other: Frame, ignoringLabelsOutside area: CGRect? = nil) -> Bool {
    let before = formControls, after = other.formControls
    return masks == other.masks && caret == other.caret && identity == other.identity
      && keyboardFocus == other.keyboardFocus && before.count == after.count
      && zip(before, after).allSatisfy { $0.same(as: $1, ignoringLabelsOutside: area) }
  }

  /// This frame, read without pixels, carrying `planned`'s pixels after the stream proved the
  /// view unchanged since `planned` was captured. Nil when anything Accessibility reports
  /// differs, including the private fields and insertion point the image covers.
  func proving(_ planned: Frame) -> Frame? {
    guard pixelSource == .absent, planned.pixelSource == .captured, sameControls(as: planned)
    else { return nil }
    var proven = self
    proven.jpeg = planned.jpeg
    proven.withoutCaret = planned.withoutCaret
    proven.pixelSource = .proven
    return proven
  }
}

extension Target {
  /// The view as Accessibility reports it now, without a screenshot, and where it is.
  public func currentState() async throws -> (Frame, Selection) {
    try await Self.readView {
      #if DEBUG
        let start = ContinuousClock.now
      #endif
      var selection: Selection
      if let listed = try windowSelection() {
        selection = listed
      } else {
        selection = try await source().1
      }
      #if DEBUG
        if ProcessInfo.processInfo.environment["RAYSTEP_VERIFY_SELECTION"] != nil,
          let listed = try windowSelection()
        {
          let shared = try await source().1
          if listed != shared {
            FileHandle.standardError.write(
              Data("selection differs: \(listed) vs \(shared)\n".utf8))
            throw Issue("The window list and shareable content disagree.")
          }
        }
      #endif
      var frame = try state(in: selection, at: .now)
      #if DEBUG
        frame.timing.source = frame.captured - start
      #endif
      return (frame, selection)
    }
  }
}

#if DEBUG
  /// Where a capture's time went, for the eval's trace.
  @_spi(Raystep) public struct CaptureTiming {
    var source = Duration.zero, image = Duration.zero, walk = Duration.zero
    var encode = Duration.zero
    public var line: String {
      "source \(source.ms) image \(image.ms) walk \(walk.ms) encode \(encode.ms) ms"
    }
  }

  @_spi(Raystep) public extension Duration {
    var ms: Int { Int((Double(components.seconds) * 1000 + Double(components.attoseconds) / 1e15)) }
  }

  /// Instants as milliseconds since launch, so the eval can line up phases across steps.
  @_spi(Raystep) public enum TraceClock {
    public static let epoch = ContinuousClock.now
    public static func ms(_ time: ContinuousClock.Instant = .now) -> Int { (time - epoch).ms }
  }
#endif
