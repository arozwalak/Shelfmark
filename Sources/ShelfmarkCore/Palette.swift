import Foundation

/// One color as sRGB channels, each in the range 0...1.
public struct RGB: Sendable, Equatable {
  public var r: Double
  public var g: Double
  public var b: Double

  public init(r: Double, g: Double, b: Double) {
    self.r = r
    self.g = g
    self.b = b
  }
}

/// One theme's color tokens, mapped to SwiftUI by the app layer.
///
/// `textOnSelection` is the ink for text that sits on the selection wash. It
/// must keep AA contrast against both `selectionStart` and `selectionEnd`.
public struct Palette: Sendable, Equatable {
  public var canvas: RGB
  public var panel: RGB
  public var panelBorder: RGB
  public var grid: RGB
  public var gridLine: RGB
  public var text: RGB
  public var textSecondary: RGB
  public var textOnAccent: RGB
  public var textOnSelection: RGB
  public var accentTop: RGB
  public var accentBottom: RGB
  public var selectionStart: RGB
  public var selectionEnd: RGB
  public var selectionBorder: RGB
  public var glow: RGB
  public var thumb: RGB
  public var thumbHover: RGB

  public init(
    canvas: RGB, panel: RGB, panelBorder: RGB, grid: RGB, gridLine: RGB,
    text: RGB, textSecondary: RGB, textOnAccent: RGB, textOnSelection: RGB,
    accentTop: RGB, accentBottom: RGB,
    selectionStart: RGB, selectionEnd: RGB, selectionBorder: RGB,
    glow: RGB, thumb: RGB, thumbHover: RGB
  ) {
    self.canvas = canvas
    self.panel = panel
    self.panelBorder = panelBorder
    self.grid = grid
    self.gridLine = gridLine
    self.text = text
    self.textSecondary = textSecondary
    self.textOnAccent = textOnAccent
    self.textOnSelection = textOnSelection
    self.accentTop = accentTop
    self.accentBottom = accentBottom
    self.selectionStart = selectionStart
    self.selectionEnd = selectionEnd
    self.selectionBorder = selectionBorder
    self.glow = glow
    self.thumb = thumb
    self.thumbHover = thumbHover
  }
}

/// The two shipped themes: "Blueprint Dark" and the light paper blueprint.
public enum Palettes {
  /// Dark blueprint: near-black navy canvas with cyan-to-blue accents.
  public static let dark = Palette(
    canvas: rgb(0x0A, 0x11, 0x20),
    panel: rgb(0x10, 0x1A, 0x2E),
    panelBorder: rgb(0x22, 0x33, 0x52),
    grid: rgb(0x0E, 0x16, 0x28),
    gridLine: rgb(0x1B, 0x2A, 0x47),
    text: rgb(0xE7, 0xF0, 0xFF),
    textSecondary: rgb(0x97, 0xA3, 0xB8),
    textOnAccent: rgb(0x06, 0x10, 0x1E),
    textOnSelection: rgb(0x06, 0x10, 0x1E),
    accentTop: rgb(0x59, 0xD6, 0xFF),
    accentBottom: rgb(0x3A, 0x7B, 0xFF),
    // The stop is bright enough that the selection ink keeps 4.8:1 over it.
    selectionStart: rgb(0x3F, 0xB2, 0xE8),
    selectionEnd: rgb(0x2E, 0x7D, 0xF0),
    selectionBorder: rgb(0x7F, 0xD8, 0xFF),
    glow: rgb(0x59, 0xD6, 0xFF),
    thumb: rgb(0x2C, 0x4A, 0x77),
    thumbHover: rgb(0x3A, 0x5F, 0x92)
  )

  /// Light paper blueprint: pale blue-gray canvas with navy text.
  public static let light = Palette(
    canvas: rgb(0xF2, 0xF6, 0xFB),
    panel: rgb(0xFF, 0xFF, 0xFF),
    panelBorder: rgb(0xD4, 0xDE, 0xEC),
    grid: rgb(0xE8, 0xEE, 0xF6),
    gridLine: rgb(0xCF, 0xD9, 0xE8),
    text: rgb(0x16, 0x27, 0x3D),
    textSecondary: rgb(0x4A, 0x5E, 0x7C),
    textOnAccent: rgb(0x06, 0x10, 0x1E),
    textOnSelection: rgb(0x06, 0x10, 0x1E),
    accentTop: rgb(0x59, 0xD6, 0xFF),
    accentBottom: rgb(0x3A, 0x7B, 0xFF),
    selectionStart: rgb(0x8F, 0xCE, 0xEA),
    selectionEnd: rgb(0x7F, 0xA8, 0xE8),
    selectionBorder: rgb(0x38, 0xB6, 0xE8),
    glow: rgb(0x59, 0xD6, 0xFF),
    thumb: rgb(0xB9, 0xC6, 0xDA),
    thumbHover: rgb(0x93, 0xA7, 0xC4)
  )

  /// Builds a color from sRGB bytes.
  private static func rgb(_ r: UInt8, _ g: UInt8, _ b: UInt8) -> RGB {
    RGB(r: Double(r) / 255, g: Double(g) / 255, b: Double(b) / 255)
  }
}

/// The WCAG relative luminance of one color, in the range 0...1.
public func relativeLuminance(_ rgb: RGB) -> Double {
  0.2126 * linear(rgb.r) + 0.7152 * linear(rgb.g) + 0.0722 * linear(rgb.b)
}

/// The WCAG contrast ratio of two colors, always 1 or above.
public func contrastRatio(_ a: RGB, _ b: RGB) -> Double {
  let lighter = max(relativeLuminance(a), relativeLuminance(b))
  let darker = min(relativeLuminance(a), relativeLuminance(b))
  return (lighter + 0.05) / (darker + 0.05)
}

/// Converts one sRGB channel to its linear-light value.
private func linear(_ channel: Double) -> Double {
  channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
}
