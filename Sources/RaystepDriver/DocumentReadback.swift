import AppKit
import CoreImage
import ImageIO
import Vision

/// Read only the browser document in the redacted frame already shared.
/// Don't quote unrelated windows or raw Accessibility values. Recognition
/// is a reading aid, never a click target or permission to change anything.
@_spi(Raystep) public struct DocumentReadback: Equatable {
  public let document: AXUIElement
  public let area: CGRect
  private let location: Int?

  @MainActor public init?(_ view: Frame) {
    guard view.dialog == nil, let document = view.document, let window = view.window,
      let app = Target.frontApplication(in: view), let bundle = app.bundleIdentifier,
      Browsers.all.contains(bundle), lies(document, in: window),
      let viewport = bounds(document), let surface = bounds(window)
    else { return nil }
    area = viewport.intersection(surface).intersection(view.bounds)
    guard !area.isEmpty else { return nil }
    self.document = document
    location = (attribute(document, "AXURL") as? URL)?.hashValue
  }

  private static func recognize(
    _ handler: VNImageRequestHandler, level: VNRequestTextRecognitionLevel = .accurate
  ) throws -> [DocumentText.Line] {
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = level
    request.usesLanguageCorrection = false
    request.minimumTextHeight = 0.006
    try handler.perform([request])
    return (request.results ?? []).compactMap { result in
      guard let top = result.topCandidates(1).first, top.confidence >= (level == .fast ? 0.5 : 0.8) else { return nil }
      return DocumentText.Line(top.string, box: result.boundingBox)
    }
  }

  /// Read small type at twice its size without capturing another frame.
  /// Keep the original pixel coordinates for all cell and privacy checks.
  private static func recognize(_ data: Data, region: CGRect?) throws -> [DocumentText.Line] {
    guard let region else { return try recognize(VNImageRequestHandler(data: data)) }
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
      let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
    else { return [] }
    let size = CGSize(width: image.width, height: image.height)
    let crop = region.applying(CGAffineTransform(scaleX: size.width, y: size.height)).integral
    guard CGRect(origin: .zero, size: size).contains(crop), !crop.isEmpty,
      crop.width * crop.height <= size.width * size.height / 4
    else { return try recognize(VNImageRequestHandler(cgImage: image)) }
    guard let piece = image.cropping(to: crop),
      let context = CGContext(data: nil, width: piece.width * 2, height: piece.height * 2,
        bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
    else { return [] }
    context.interpolationQuality = .high
    context.draw(piece, in: CGRect(x: 0, y: 0, width: context.width, height: context.height))
    guard let enlarged = context.makeImage() else { return [] }
    return try recognize(VNImageRequestHandler(cgImage: enlarged)).map {
      $0.uncropped(from: crop, image: size)
    }
  }

  static func quickLines(_ data: Data) throws -> [DocumentText.Line] {
    guard let image = CIImage(data: data), max(image.extent.width, image.extent.height) <= 1280
    else { return [] }
    // At sharing resolution adjacent strokes can merge. Keep the full
    // image aspect ratio so Vision's normalized boxes need no remapping.
    let detail = image.applyingFilter("CILanczosScaleTransform", parameters: [
      "inputScale": 2, "inputAspectRatio": 1,
    ]).applyingFilter("CIUnsharpMask", parameters: ["inputRadius": 1.5, "inputIntensity": 0.5])
    let context = CIContext(options: [.useSoftwareRenderer: true, .workingColorSpace: NSNull()])
    guard let enlarged = context.createCGImage(detail, from: detail.extent) else { return [] }
    return try recognize(VNImageRequestHandler(cgImage: enlarged), level: .fast)
  }

  @MainActor private static let hints = DocumentReader { data, _ in (try? quickLines(data)) ?? [] }

  /// A low-confidence reading aid for aligned numeric comparisons.
  /// Only return a bounded text excerpt, never targets or validation evidence.
  @MainActor public func comparisonHint(_ view: Frame) async throws -> String {
    guard view.pixelSource == .captured, self == DocumentReadback(view),
      let lines = try await Self.hints.read(view.jpeg, within: .milliseconds(350)),
      self == DocumentReadback(view)
    else { return "" }
    return visibleText(lines, in: view).comparison
  }

  @MainActor private static var reader: DocumentReader?
  @MainActor public static var ready: Bool { reader != nil }
  @MainActor public static func enable() {
    guard reader == nil else { return }
    reader = DocumentReader { (try? recognize($0, region: $1)) ?? [] }
  }

  /// Use the existing wait for a popover to check the redacted image locally.
  /// A cold or busy reader must not hold up control selection.
  @MainActor public static func checkLabels(in view: Frame) -> Task<[DocumentText.Line]?, Never>? {
    guard let reader, view.pixelSource != .absent else { return nil }
    return Task { [image = view.jpeg] in
      try? await reader.read(image, within: .milliseconds(310))
    }
  }

  public static func warm() -> Bool {
    guard let canvas = CGContext(data: nil, width: 576, height: 240, bitsPerComponent: 8,
      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
    canvas.setFillColor(gray: 1, alpha: 1)
    canvas.fill(CGRect(x: 0, y: 0, width: 576, height: 240))
    guard let blank = canvas.makeImage() else { return false }
    return (try? recognize(VNImageRequestHandler(cgImage: blank))) != nil
  }

  @MainActor public func read(_ view: Frame, region: CGRect? = nil) async throws -> DocumentText? {
    guard let lines = try await Self.reader?.read(view.jpeg, region: region) else { return nil }
    return visibleText(lines, in: view)
  }

  private func visibleText(_ lines: [DocumentText.Line], in view: Frame) -> DocumentText {
    let privateAreas = view.masks.map { $0.insetBy(dx: -view.maskMargin, dy: -view.maskMargin) }
    return DocumentText(lines, image: view.bounds, page: area, masks: privateAreas)
  }

  /// Check the pixels of the original cells after the editor closes. A
  /// missing word or a busy reader can never justify another keystroke.
  @MainActor public func confirms(_ entries: [DocumentText.Cell], in view: Frame) async throws -> Bool {
    guard !entries.isEmpty, view.pixelSource == .captured,
      entries.allSatisfy({ area.contains($0.extent) && view.unmasked($0.extent) }) else { return false }
    // Exclude row labels on the left. Include a little space on the
    // right so a longer value cannot be cropped into the expected word.
    let cells = entries.reduce(CGRect.null) { $0.union($1.extent) }
    let detail = CGRect(x: cells.minX, y: cells.minY - 6, width: cells.width + 20, height: cells.height + 12)
      .intersection(area)
    let bounds = view.bounds
    guard !detail.isEmpty, view.unmasked(detail), !bounds.isEmpty else { return false }
    let region = CGRect(x: (detail.minX - bounds.minX) / bounds.width,
      y: (detail.minY - bounds.minY) / bounds.height,
      width: detail.width / bounds.width, height: detail.height / bounds.height)
    guard let page = try await read(view, region: region) else { return false }
    return entries.allSatisfy { page.confirms($0, image: bounds) }
  }
}
