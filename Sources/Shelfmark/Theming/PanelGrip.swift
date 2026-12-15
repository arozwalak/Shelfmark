import AppKit
import SwiftUI

/// The stored widths and the clamp ranges for the resizable panels.
///
/// The owning views store the widths. They use AppStorage with these keys:
///
///     @AppStorage(PanelWidths.sidebarKey) var sidebarWidth = PanelWidths.sidebarDefault
///     @AppStorage(PanelWidths.inspectorKey) var inspectorWidth = PanelWidths.inspectorDefault
///
/// AppStorage stores `Double`. Bridge to `CGFloat` at the `PanelGrip` call site.
/// The grip clamps every drag change to the range of the panel. The stored
/// value is the clamped width, so persistence never holds an out-of-range value.
enum PanelWidths {
  /// The AppStorage key for the sidebar width.
  static let sidebarKey = "sidebarWidth"
  /// The AppStorage key for the inspector width.
  static let inspectorKey = "inspectorWidth"

  /// The first-run sidebar width.
  static let sidebarDefault: CGFloat = 236
  /// The smallest sidebar width.
  static let sidebarMin: CGFloat = 200
  /// The largest sidebar width.
  static let sidebarMax: CGFloat = 360

  /// The first-run inspector width.
  static let inspectorDefault: CGFloat = 264
  /// The smallest inspector width.
  static let inspectorMin: CGFloat = 220
  /// The largest inspector width.
  static let inspectorMax: CGFloat = 400
}

/// The hit zone at the border of one resizable panel.
///
/// The grip is a 4 pt wide strip over the panel border. It spans the full height.
///
/// Resting state: a 1 pt hairline in `Theme.panelBorder`. On hover: a 4x44 pt
/// pill in `Theme.thumb`. While dragging: the pill uses `Theme.thumbHover`.
///
/// Drag writes the clamped width to the binding at every change. The owning
/// view binds this to its AppStorage property, so the width persists live.
/// `onPersist` marks the end of one resize (drag end or double-click). The
/// owner uses it to bump a refresh. The default is a no-op.
///
/// Double-click resets the width to the panel default and calls `onPersist`.
/// The cursor is `resizeLeftRight` over the zone and during the drag.
struct PanelGrip: View {
  /// The side of the layout where the panel sits.
  ///
  /// A `.leading` panel has the grip on its trailing border. Drag right grows
  /// the width. A `.trailing` panel has the grip on its leading border. Drag
  /// left grows the width.
  enum Side {
    case leading
    case trailing
  }

  /// The hit zone width.
  private static let hitZoneWidth: CGFloat = 4
  /// The hover pill height.
  private static let pillHeight: CGFloat = 44

  @Binding private var width: CGFloat
  private let minWidth: CGFloat
  private let maxWidth: CGFloat
  private let defaultWidth: CGFloat
  private let side: Side
  private let onPersist: () -> Void

  @Environment(\.theme) private var theme
  @State private var isHovering = false
  @State private var isDragging = false
  @State private var dragStartWidth: CGFloat = 0
  @State private var cursorIsPushed = false

  /// Creates the grip for one panel edge.
  init(
    width: Binding<CGFloat>,
    min: CGFloat,
    max: CGFloat,
    default: CGFloat,
    direction: Side,
    onPersist: @escaping () -> Void = {})
  {
    _width = width
    minWidth = min
    maxWidth = max
    defaultWidth = `default`
    side = direction
    self.onPersist = onPersist
  }

  var body: some View {
    ZStack {
      hairline
      if isHovering || isDragging {
        Capsule()
          .fill(isDragging ? theme.thumbHover : theme.thumb)
          .frame(width: Self.hitZoneWidth, height: Self.pillHeight)
      }
    }
    .frame(maxHeight: .infinity)
    .frame(width: Self.hitZoneWidth)
    .contentShape(Rectangle())
    .onHover { hovering in
      isHovering = hovering
      updateCursor(hovering)
    }
    .onTapGesture(count: 2) {
      width = clamped(defaultWidth)
      onPersist()
    }
    .gesture(drag)
    .onDisappear {
      hideCursor()
    }
  }

  /// The resting border line, centered over the panel border.
  private var hairline: some View {
    Rectangle()
      .fill(theme.panelBorder)
      .frame(width: 1)
      .frame(maxHeight: .infinity)
      .opacity(isHovering || isDragging ? 0 : 1)
      .allowsHitTesting(false)
  }

  /// The drag gesture. It writes the clamped width at every change.
  ///
  /// The math uses the width at drag start plus the total translation. The
  /// sign flips for a trailing panel, where drag left grows the width.
  private var drag: some Gesture {
    DragGesture(minimumDistance: 1)
      .onChanged { value in
        if !isDragging {
          isDragging = true
          dragStartWidth = width
        }
        let signed = side == .leading ? value.translation.width : -value.translation.width
        width = clamped(dragStartWidth + signed)
      }
      .onEnded { _ in
        isDragging = false
        onPersist()
        if !isHovering {
          hideCursor()
        }
      }
  }

  /// Clamps one width to the panel range.
  private func clamped(_ value: CGFloat) -> CGFloat {
    min(maxWidth, max(minWidth, value))
  }

  /// Pushes the resize cursor on hover and holds it during the drag.
  ///
  /// The pointer can leave the 4 pt zone mid-drag. The push stays until the
  /// drag ends, so the cursor never flickers to an arrow during a resize.
  private func updateCursor(_ hovering: Bool) {
    if hovering, !cursorIsPushed {
      cursorIsPushed = true
      NSCursor.resizeLeftRight.push()
    } else if !hovering, cursorIsPushed, !isDragging {
      hideCursor()
    }
  }

  /// Pops the pushed cursor, if one is on the cursor stack.
  private func hideCursor() {
    guard cursorIsPushed else { return }
    cursorIsPushed = false
    NSCursor.pop()
  }
}
