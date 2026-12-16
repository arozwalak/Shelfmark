import ShelfmarkCore
import SwiftUI

/// The blueprint scrollbar: a slim trailing track with a thumb from the core scroll math.
///
/// The whole bar stays hidden while the content fits the viewport. The thumb
/// follows the scroll, brightens on hover or drag, and drags the scroll
/// position with it. The component owns no scroll behavior of its own.
struct BlueprintScrollbar: View {
  /// The scroll metrics that place the thumb on the track.
  let metrics: ScrollMetrics
  /// The scroll position that the thumb drag writes.
  @Binding var position: ScrollPosition

  @Environment(\.theme) private var theme
  @State private var isHovering = false
  @State private var isDragging = false
  /// The frozen drag math, read once when the gesture starts.
  @State private var dragStart: DragStart?

  private struct DragStart {
    /// The metrics at the gesture start. A mid-drag resize must not shift the math.
    let metrics: ScrollMetrics
    /// The thumb start position on the track at the gesture start.
    let start: Double
    /// The travel range of the thumb start at the gesture start.
    let travel: Double
  }

  /// The width of the track and the thumb, in points.
  private static let barWidth = 6.0
  /// The full width of the strip that the bar occupies, track plus grab reach.
  static let stripWidth = 16.0
  /// The viewport margin that absorbs rounding before the bar hides.
  private static let fitsMargin = 0.5

  var body: some View {
    GeometryReader { geo in
      let track = max(0, geo.size.height)
      if isScrollable {
        ZStack(alignment: .topTrailing) {
          trackShape(height: track)
            // The track is decoration only. A click in it reaches the rows again.
            .allowsHitTesting(false)
          thumb(track: track)
        }
        // GeometryReader places its child top-leading. This frame pins the
        // bar to the trailing edge.
        .frame(maxWidth: .infinity, alignment: .trailing)
      }
    }
  }

  /// Tells if the content overflows the viewport and the bar must draw.
  private var isScrollable: Bool {
    metrics.content > metrics.viewport + Self.fitsMargin
  }

  /// The faint track that spans the full height at the trailing edge.
  private func trackShape(height: Double) -> some View {
    Capsule()
      .fill(theme.panelBorder.opacity(0.22))
      .frame(width: Self.barWidth, height: height)
  }

  /// The thumb capsule. Only the thumb is grabbable and hoverable.
  private func thumb(track: Double) -> some View {
    Capsule()
      .fill(isHovering || isDragging ? theme.thumbHover : theme.thumb)
      .frame(width: Self.barWidth, height: max(0, thumbHeight(track: track)))
      .offset(y: thumbOffset(track: track))
      .contentShape(ThumbHitShape(reach: Self.stripWidth - Self.barWidth))
      .onHover { hovering in isHovering = hovering }
      .gesture(dragGesture(track: track))
  }

  /// The thumb height. A track smaller than the 24-point floor clamps it.
  private func thumbHeight(track: Double) -> Double {
    let span = thumbSpan(metrics, trackLength: track)
    return min(span.upperBound - span.lowerBound, track)
  }

  /// The thumb start position. The same clamps keep it inside the track.
  private func thumbOffset(track: Double) -> Double {
    let span = thumbSpan(metrics, trackLength: track)
    return max(0, min(span.lowerBound, track - thumbHeight(track: track)))
  }

  /// Moves the scroll position with the thumb. The math freezes at the
  /// gesture start, so one drag holds its mapping to the end.
  private func dragGesture(track: Double) -> some Gesture {
    DragGesture(minimumDistance: 0)
      .onChanged { value in
        if dragStart == nil {
          dragStart = DragStart(
            metrics: metrics,
            start: thumbSpan(metrics, trackLength: track).lowerBound,
            travel: max(0, track - thumbHeight(track: track)))
          isDragging = true
        }
        guard let dragStart else { return }
        let moved = dragStart.start + value.translation.height
        let fraction = dragStart.travel > 0 ? moved / dragStart.travel : 0
        let offset = offsetForThumb(fraction, dragStart.metrics, trackLength: track)
        position.scrollTo(y: offset)
      }
      .onEnded { _ in
        dragStart = nil
        isDragging = false
      }
  }
}

/// The grab shape of the thumb. The reach extends inward from the bar, so
/// the hit area stays inside the trailing strip and hugs the thumb.
private struct ThumbHitShape: Shape {
  /// The inward reach from the bar edge, in points.
  var reach: CGFloat

  func path(in rect: CGRect) -> Path {
    Path(CGRect(
      x: rect.minX - reach, y: rect.minY,
      width: rect.width + reach, height: rect.height))
  }
}

/// Attaches the blueprint scrollbar to one scrollable view.
private struct BlueprintScrollbarModifier: ViewModifier {
  @State private var position = ScrollPosition()
  @State private var metrics = ScrollMetrics(viewport: 1, content: 1, offset: 0)

  func body(content: Content) -> some View {
    content
      // The trailing strip is scrollbar territory. The margin keeps the rows
      // clear of it, so the thumb never draws over content.
      .contentMargins(.trailing, BlueprintScrollbar.stripWidth, for: .scrollContent)
      .scrollPosition($position)
      .onScrollGeometryChange(for: ScrollMetrics.self) { geometry in
        ScrollMetrics(
          viewport: geometry.containerSize.height,
          content: geometry.contentSize.height,
          offset: geometry.contentOffset.y)
      } action: { _, new in metrics = new }
      .overlay(alignment: .trailing) {
        BlueprintScrollbar(metrics: metrics, position: $position)
      }
  }
}

extension View {
  /// Hides the native scroll indicators and adds the blueprint scrollbar.
  func blueprintScrollbar() -> some View {
    modifier(BlueprintScrollbarModifier())
  }
}
