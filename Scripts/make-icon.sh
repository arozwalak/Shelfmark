#!/bin/bash
# Builds Resources/Shelfmark.icns from Resources/icon-source.jpeg.
# The source must be a 1024 x 1024 image.
set -euo pipefail
cd "$(dirname "$0")/.."

src="Resources/icon-source.jpeg"
out="Resources/Shelfmark.icns"

# Fail early when the source icon is missing.
if [[ ! -f "$src" ]]; then
  echo "Missing $src. Put the 1024 x 1024 icon source there first." >&2
  exit 1
fi

# Check the size of the source before any work.
width="$(sips -g pixelWidth "$src" | awk '/pixelWidth/ { print $2 }')"
height="$(sips -g pixelHeight "$src" | awk '/pixelHeight/ { print $2 }')"
if [[ "$width" != "1024" || "$height" != "1024" ]]; then
  echo "Source is ${width} x ${height}, not 1024 x 1024. Fix the source first." >&2
  exit 1
fi

# Temp folder holds the composition and the iconset. It goes away at exit.
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# Compose the master PNG: the source art, inset 10% on a transparent 1024
# canvas, clipped to the macOS rounded square. sips cannot clip to a rounded
# rect, so a small Swift helper does the composition.
cat > "$work/compose.swift" <<'SWIFT'
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let args = CommandLine.arguments
guard args.count == 3 else {
  FileHandle.standardError.write("usage: compose <source> <dest>\n".data(using: .utf8)!)
  exit(2)
}
// HIG canvas: the art fills an 824 x 824 rounded square in a 1024 x 1024
// canvas. The art is inset 10% per side, and the corner radius is 185 pixels.
let canvasSize = 1024
let inset = 100
let artSize = canvasSize - 2 * inset
let cornerRadius: CGFloat = 185

guard let sourceURL = CFURLCreateWithFileSystemPath(nil, args[1] as CFString, .cfurlposixPathStyle, false),
      let source = CGImageSourceCreateWithURL(sourceURL, nil),
      let art = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
  FileHandle.standardError.write("Cannot read the source image.\n".data(using: .utf8)!)
  exit(1)
}
guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else { exit(1) }
guard let context = CGContext(
  data: nil,
  width: canvasSize,
  height: canvasSize,
  bitsPerComponent: 8,
  bytesPerRow: 0,
  space: colorSpace,
  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
) else {
  FileHandle.standardError.write("Cannot create the canvas.\n".data(using: .utf8)!)
  exit(1)
}

// Transparent canvas, then clip to the rounded square and draw the art in it.
let artRect = CGRect(x: inset, y: inset, width: artSize, height: artSize)
let roundedSquare = CGPath(
  roundedRect: artRect,
  cornerWidth: cornerRadius,
  cornerHeight: cornerRadius,
  transform: nil
)
context.clear(CGRect(x: 0, y: 0, width: canvasSize, height: canvasSize))
context.addPath(roundedSquare)
context.clip()
context.interpolationQuality = .high
context.draw(art, in: artRect)

guard let composed = context.makeImage() else {
  FileHandle.standardError.write("Cannot read back the canvas.\n".data(using: .utf8)!)
  exit(1)
}
guard let destURL = CFURLCreateWithFileSystemPath(nil, args[2] as CFString, .cfurlposixPathStyle, false),
      let dest = CGImageDestinationCreateWithURL(
        destURL,
        UTType.png.identifier as CFString,
        1,
        nil
      ) else {
  FileHandle.standardError.write("Cannot write \(args[2]).\n".data(using: .utf8)!)
  exit(1)
}
CGImageDestinationAddImage(dest, composed, nil)
CGImageDestinationFinalize(dest)
SWIFT

xcrun swift "$work/compose.swift" "$src" "$work/master.png"

# Generate one iconset PNG per size from the master.
iconset="$work/Shelfmark.iconset"
mkdir "$iconset"
for size in 16 32 64 128 256 512 1024; do
  sips -s format png -z "$size" "$size" "$work/master.png" --out "$iconset/icon_${size}x${size}.png" >/dev/null
done
# The 2x variants reuse the same renderings.
cp "$iconset/icon_32x32.png"  "$iconset/icon_16x16@2x.png"
cp "$iconset/icon_64x64.png"  "$iconset/icon_32x32@2x.png"
cp "$iconset/icon_256x256.png" "$iconset/icon_128x128@2x.png"
cp "$iconset/icon_512x512.png" "$iconset/icon_256x256@2x.png"
cp "$iconset/icon_1024x1024.png" "$iconset/icon_512x512@2x.png"

# Pack the iconset into the final icns.
iconutil -c icns "$iconset" -o "$out"

# Verify the result exists and holds real image data.
bytes="$(stat -f%z "$out")"
if (( bytes < 10000 )); then
  echo "The icns is only $bytes bytes. Something went wrong." >&2
  exit 1
fi
echo "Wrote $out ($bytes bytes)."
