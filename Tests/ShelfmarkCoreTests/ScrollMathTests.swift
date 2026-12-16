import Testing

@testable import ShelfmarkCore

struct ScrollMathTests {
  /// Content smaller than the viewport gives the thumb the whole track.
  @Test func spansFullyWhenContentFits() {
    let m = ScrollMetrics(viewport: 200, content: 100, offset: 0)
    #expect(thumbSpan(m, trackLength: 400) == 0.0...400.0)
    #expect(offsetForThumb(0.7, m, trackLength: 400) == 0)
  }

  /// Thumb length is the viewport share of the content, and the start follows the offset.
  @Test func spanRatioMatchesViewportShare() {
    let rest = ScrollMetrics(viewport: 200, content: 1000, offset: 0)
    #expect(thumbSpan(rest, trackLength: 400) == 0.0...80.0)

    let mid = ScrollMetrics(viewport: 200, content: 1000, offset: 400)
    #expect(thumbSpan(mid, trackLength: 400) == 160.0...240.0)

    let end = ScrollMetrics(viewport: 200, content: 1000, offset: 800)
    #expect(thumbSpan(end, trackLength: 400) == 320.0...400.0)
  }

  /// Dragging a produced thumb back to its fraction recovers the source offset.
  @Test func inverseRecoversTheOffset() {
    for offset in [0.0, 300.0, 800.0] {
      let m = ScrollMetrics(viewport: 200, content: 1000, offset: offset)
      let span = thumbSpan(m, trackLength: 400)
      let fraction = span.lowerBound / (400 - span.upperBound + span.lowerBound)
      #expect(abs(offsetForThumb(fraction, m, trackLength: 400) - offset) < 0.5)
    }
  }

  /// The span floors at 24 points, and out-of-range drag fractions clamp.
  @Test func clampsOutOfRangeInputs() {
    let tiny = ScrollMetrics(viewport: 1, content: 10_000, offset: 0)
    let span = thumbSpan(tiny, trackLength: 100)
    #expect(span.upperBound - span.lowerBound == 24)

    let m = ScrollMetrics(viewport: 200, content: 1000, offset: 0)
    #expect(offsetForThumb(-0.5, m, trackLength: 400) == 0)
    #expect(offsetForThumb(1.5, m, trackLength: 400) == 800)
  }

  /// A track smaller than the 24-point floor pins the thumb at the track start.
  /// The span can exceed the track, so the view clamps the thumb height to the track.
  @Test func pinsThumbWhenTrackIsSmallerThanTheFloor() {
    let m = ScrollMetrics(viewport: 200, content: 1000, offset: 500)
    let span = thumbSpan(m, trackLength: 20)
    #expect(span.lowerBound == 0)
    #expect(span.upperBound == 24)
  }
}
