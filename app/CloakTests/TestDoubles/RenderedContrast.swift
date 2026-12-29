import SwiftUI
import Testing

/// The contrast ratio of WCAG between a view's text and what is behind it, measured from the view's pixels. The view
/// needs a background, and all of its text one colour.
@MainActor
func renderedContrast(of view: some View, in scheme: ColorScheme) throws -> Double {
    let renderer = ImageRenderer(content: view.environment(\.colorScheme, scheme))
    // Large enough for pixels that lie wholly within a letter.
    renderer.scale = 8
    let image = try #require(renderer.cgImage)
    let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
    let context = try #require(CGContext(
        data: &bytes, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
        space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    var counts: [[UInt8]: Int] = [:]
    for start in stride(from: 0, to: bytes.count, by: 4) where bytes[start + 3] == 255 {
        counts[Array(bytes[start..<start + 3]), default: 0] += 1
    }
    let commonest = try #require(counts.max { $0.value < $1.value })
    let background = luminance(commonest.key)
    return counts.keys.map { colour in
        let (lighter, darker) = (max(luminance(colour), background), min(luminance(colour), background))
        return (lighter + 0.05) / (darker + 0.05)
    }.max() ?? 1
}

private func luminance(_ colour: [UInt8]) -> Double {
    let linear = colour.map { byte -> Double in
        let value = Double(byte) / 255
        return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
    }
    return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]
}
