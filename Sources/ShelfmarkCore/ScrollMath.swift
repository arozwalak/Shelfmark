import Foundation

/// One scroll view's geometry in points, at one moment.
public struct ScrollMetrics: Sendable, Equatable {
  /// Visible height, always above zero.
  public var viewport: Double
  /// Total content height, always above zero.
  public var content: Double
  /// Scroll position, in the range 0...(max(0, content - viewport)).
  public var offset: Double

  public init(viewport: Double, content: Double, offset: Double) {
    self.viewport = viewport
    self.content = content
    self.offset = offset
  }
}

/// The thumb's lower and upper positions along the track, in points.
public func thumbSpan(_ m: ScrollMetrics, trackLength: Double) -> ClosedRange<Double> {
  guard m.content > m.viewport else { return 0...trackLength }
  let maxScroll = m.content - m.viewport
  let span = max(24, trackLength * m.viewport / m.content)
  let travel = trackLength - span
  let raw = m.offset / maxScroll * travel
  let start = min(max(raw, 0), max(0, travel))
  return start...(start + span)
}

/// The scroll offset for one thumb-start drag fraction, clamped to the range 0...1.
public func offsetForThumb(_ fraction: Double, _ m: ScrollMetrics, trackLength: Double) -> Double {
  let clamped = min(max(fraction, 0), 1)
  let maxScroll = max(0, m.content - m.viewport)
  return clamped * maxScroll
}
