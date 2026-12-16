import Testing

@testable import ShelfmarkCore

struct PaletteTests {
  /// Both themes keep every text pair at AA contrast on canvas and panel.
  @Test func bothPalettesKeepEveryTextPairAboveFourPointFive() {
    for palette in [Palettes.dark, Palettes.light] {
      #expect(contrastRatio(palette.text, palette.canvas) >= 4.5)
      #expect(contrastRatio(palette.text, palette.panel) >= 4.5)
      #expect(contrastRatio(palette.textSecondary, palette.canvas) >= 4.5)
      #expect(contrastRatio(palette.textSecondary, palette.panel) >= 4.5)
      #expect(contrastRatio(palette.textOnAccent, palette.accentTop) >= 4.5)
      #expect(contrastRatio(palette.textOnAccent, palette.accentBottom) >= 4.5)
    }
  }

  /// Both themes keep the selection-row ink at AA contrast against both wash stops.
  @Test func selectionTextKeepsContrastInBothPalettes() {
    for palette in [Palettes.dark, Palettes.light] {
      #expect(contrastRatio(palette.textOnSelection, palette.selectionStart) >= 4.5)
      #expect(contrastRatio(palette.textOnSelection, palette.selectionEnd) >= 4.5)
    }
  }

  /// The luminance and ratio math match the WCAG reference values.
  @Test func lumAndRatioMath() {
    let white = RGB(r: 1, g: 1, b: 1)
    let black = RGB(r: 0, g: 0, b: 0)

    #expect(abs(contrastRatio(white, black) - 21.0) < 0.01)
    #expect(abs(relativeLuminance(RGB(r: 1, g: 0, b: 0)) - 0.2126) < 0.0001)
  }
}
