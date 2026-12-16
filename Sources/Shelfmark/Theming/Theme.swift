import ShelfmarkCore
import SwiftUI

/// The theme choices in Settings. The raw value is the stored AppStorage value.
enum ThemeKind: String, CaseIterable {
  case dark, light

  /// The AppStorage key that stores the theme choice.
  static let storageKey = "themeKind"
}

/// Maps one palette to SwiftUI colors, gradients, and layout tokens.
struct Theme {
  let palette: Palette

  /// The grid line alpha over the canvas.
  var gridLineOpacity: Double = 0.17
  /// The corner glow alpha over the canvas.
  var glowOpacity: Double = 0.16

  init(palette: Palette) {
    self.palette = palette
  }

  /// Builds a SwiftUI color from one palette color.
  func color(_ rgb: RGB) -> Color {
    Color(red: rgb.r, green: rgb.g, blue: rgb.b)
  }

  /// The top-to-bottom accent gradient.
  var accent: LinearGradient {
    LinearGradient(
      colors: [color(palette.accentTop), color(palette.accentBottom)],
      startPoint: .top, endPoint: .bottom)
  }

  /// The top-to-bottom selection gradient.
  var selection: LinearGradient {
    LinearGradient(
      colors: [color(palette.selectionStart), color(palette.selectionEnd)],
      startPoint: .top, endPoint: .bottom)
  }

  /// The main canvas color.
  var canvas: Color { color(palette.canvas) }
  /// The main text color. One row or caption draws with it over the canvas.
  var text: Color { color(palette.text) }
  /// The secondary text color. Use it for the captions and the dim labels.
  var textSecondary: Color { color(palette.textSecondary) }
  /// The ink for text over the selection wash. It keeps AA contrast against
  /// both selection stops in both themes.
  var textOnSelection: Color { color(palette.textOnSelection) }
  /// The ink for text over the accent gradient.
  var textOnAccent: Color { color(palette.textOnAccent) }
  /// The panel fill color.
  var panel: Color { color(palette.panel) }
  /// The panel border color.
  var panelBorder: Color { color(palette.panelBorder) }
  /// The grid line color.
  var gridLine: Color { color(palette.gridLine) }
  /// The corner glow color.
  var glow: Color { color(palette.glow) }
  /// The scroll bar thumb color.
  var thumb: Color { color(palette.thumb) }
  /// The scroll bar thumb color when the pointer hovers it.
  var thumbHover: Color { color(palette.thumbHover) }

  /// The corner radius of one row.
  static let radiusRow = 10.0
  /// The corner radius of one panel.
  static let radiusPanel = 12.0
  /// The size of one grid cell.
  static let gridCell = 24.0

  static let spacingS = 4.0
  static let spacingM = 8.0
  static let spacingL = 12.0
  static let spacingXL = 16.0
  static let spacingXXL = 18.0
}

/// The environment key for the theme. The default is the dark palette.
private struct ThemeKey: EnvironmentKey {
  static let defaultValue = Theme(palette: Palettes.dark)
}

extension EnvironmentValues {
  /// The theme that the views read. Reads it only through `@Environment(\.theme)`.
  var theme: Theme {
    get { self[ThemeKey.self] }
    set { self[ThemeKey.self] = newValue }
  }
}

/// The blueprint backdrop: the canvas, the grid cells, and the two corner glows.
struct BlueprintBackground: View {
  @Environment(\.theme) private var theme

  var body: some View {
    GeometryReader { geo in
      let reach = max(geo.size.width, geo.size.height) * 0.85
      ZStack {
        theme.canvas
        gridCanvas
        glow(at: UnitPoint(x: 0.85, y: -0.10), reach: reach)
        glow(at: UnitPoint(x: -0.10, y: 1.10), reach: reach)
      }
    }
  }

  /// Draws the vertical and the horizontal grid lines in 24 point cells.
  private var gridCanvas: some View {
    Canvas { context, size in
      var lines = Path()
      var x: CGFloat = 0
      while x <= size.width {
        lines.move(to: CGPoint(x: x, y: 0))
        lines.addLine(to: CGPoint(x: x, y: size.height))
        x += Theme.gridCell
      }
      var y: CGFloat = 0
      while y <= size.height {
        lines.move(to: CGPoint(x: 0, y: y))
        lines.addLine(to: CGPoint(x: size.width, y: y))
        y += Theme.gridCell
      }
      context.stroke(
        lines,
        with: .color(theme.gridLine.opacity(theme.gridLineOpacity)),
        lineWidth: 1)
    }
    .allowsHitTesting(false)
  }

  /// Builds one radial glow at the given point.
  private func glow(at center: UnitPoint, reach: CGFloat) -> some View {
    RadialGradient(
      colors: [theme.glow.opacity(theme.glowOpacity), .clear],
      center: center,
      startRadius: 0,
      endRadius: reach)
  }
}
