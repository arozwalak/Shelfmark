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
  /// The width of one grip strip around the thumb, in points.
  private static let gripWidth = 16.0
  /// The extra grip height above and below the thumb, in points.
  private static let gripHeightMargin = 6.0
  /// The viewport margin that absorbs rounding before the bar hides.
  private static let fitsMargin = 0.5

  var body: some View {
    GeometryReader { geo in
      let track = max(0, geo.size.height)
      if isScrollable {
        ZStack(alignment: .topTrailing) {
          trackShape(height: track)
          thumbShape(height: thumbHeight(track: track))
            .offset(y: thumbOffset(track: track))
          thumbGrip(track: track)
        }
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

  /// The thumb capsule. The hover and drag states brighten its token color.
  private func thumbShape(height: Double) -> some View {
    Capsule()
      .fill(isHovering || isDragging ? theme.thumbHover : theme.thumb)
      .frame(width: Self.barWidth, height: max(0, height))
  }

  /// The invisible grip that catches the hover and the drag. It stays fully
  /// inside the track, with a small reach above and below the thumb.
  private func thumbGrip(track: Double) -> some View {
    let height = thumbHeight(track: track)
    let offset = thumbOffset(track: track)
    let top = max(0, offset - Self.gripHeightMargin)
    let bottom = min(offset + height + Self.gripHeightMargin, track)
    return Color.clear
      .frame(width: Self.gripWidth, height: max(0, bottom - top))
      .offset(y: top)
      .contentShape(Rectangle())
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

/// Attaches the blueprint scrollbar to one scrollable view.
private struct BlueprintScrollbarModifier: ViewModifier {
  @State private var position = ScrollPosition()
  @State private var metrics = ScrollMetrics(viewport: 1, content: 1, offset: 0)

  func body(content: Content) -> some View {
    content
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
