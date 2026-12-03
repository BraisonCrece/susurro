#if DEBUG
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

extension PillFrames {
    static let noise = 8
    static let cutStrength = 4 * noise
    static let jumpTolerance = 2.0
    static let sRGB = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

    struct Failure: Error, CustomStringConvertible {
        let description: String

        init(_ description: String) {
            self.description = description
        }
    }

    struct Box: Equatable {
        static let metrics: [(name: String, value: KeyPath<Box, Double>)] = [
            ("width", \.width), ("height", \.height), ("center x", \.centerX), ("center y", \.centerY),
        ]
        let minX: Double
        let maxX: Double
        let minY: Double
        let maxY: Double

        var width: Double { maxX - minX }
        var height: Double { maxY - minY }
        var centerX: Double { (minX + maxX) / 2 }
        var centerY: Double { (minY + maxY) / 2 }
    }

    struct Measurement {
        let ms: Int
        let box: Box?
        var strength = 0

        static func csv(_ measurements: [Measurement]) -> String {
            (["ms,minX,maxX,minY,maxY,width,height,centerX,centerY,strength"] + measurements.map(\.csvRow)).map { $0 + "\n" }.joined()
        }

        var csvRow: String {
            let values = box.map { [$0.minX, $0.maxX, $0.minY, $0.maxY, $0.width, $0.height, $0.centerX, $0.centerY] }
            let fields = values?.map { String(format: "%.2f", $0) } ?? Array(repeating: "", count: 8)
            return ([String(ms)] + fields + [String(strength)]).joined(separator: ",")
        }
    }
}

extension PillFrames {
    struct Bitmap {
        let width: Int
        let height: Int
        let scale: Double
        let rgba: [UInt8]

        init(width: Int, height: Int, scale: Double, rgba: [UInt8]) {
            self.width = width
            self.height = height
            self.scale = scale
            self.rgba = rgba
        }

        init(contentsOf file: URL) throws {
            let png = try loadPNG(file)
            self.init(width: png.image.width, height: png.image.height, scale: png.scale, rgba: Self.pixels(of: png.image))
        }

        func strengthOfChanges(since reference: Bitmap) -> Int {
            (0..<height).filter { !matches(reference, along: $0) }.map { strongestChange(from: reference, along: $0) }.max() ?? 0
        }

        func boxOfChanges(since reference: Bitmap) -> Box? {
            var bounds = PixelBounds()
            for row in 0..<height where !matches(reference, along: row) {
                let columns = 0..<width
                guard let left = columns.first(where: { differs(from: reference, at: row, column: $0) }),
                      let right = columns.last(where: { differs(from: reference, at: row, column: $0) })
                else { continue }
                bounds.include(row: row, from: left, to: right)
            }
            return bounds.box(at: scale)
        }

        private func matches(_ reference: Bitmap, along row: Int) -> Bool {
            let bytes = row * width * 4..<(row + 1) * width * 4
            return rgba[bytes].withUnsafeBytes { frame in
                reference.rgba[bytes].withUnsafeBytes { backdrop in memcmp(frame.baseAddress, backdrop.baseAddress, frame.count) == 0 }
            }
        }

        private func differs(from reference: Bitmap, at row: Int, column: Int) -> Bool {
            change(from: reference, at: (row * width + column) * 4) > noise
        }

        private func strongestChange(from reference: Bitmap, along row: Int) -> Int {
            stride(from: row * width * 4, to: (row + 1) * width * 4, by: 4).reduce(0) { strongest, pixel in
                max(strongest, change(from: reference, at: pixel))
            }
        }

        private func change(from reference: Bitmap, at pixel: Int) -> Int {
            (pixel..<pixel + 3).map { abs(Int(rgba[$0]) - Int(reference.rgba[$0])) }.max() ?? 0
        }

        private static func pixels(of image: CGImage) -> [UInt8] {
            var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
            pixels.withUnsafeMutableBytes { buffer in
                let context = CGContext(data: buffer.baseAddress, width: image.width, height: image.height,
                                        bitsPerComponent: 8, bytesPerRow: image.width * 4, space: sRGB,
                                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
                context?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            }
            return pixels
        }
    }

    private struct PixelBounds {
        private var left = Int.max
        private var right = Int.min
        private var top = Int.max
        private var bottom = Int.min

        mutating func include(row: Int, from leftmost: Int, to rightmost: Int) {
            left = min(left, leftmost)
            right = max(right, rightmost)
            top = min(top, row)
            bottom = max(bottom, row)
        }

        func box(at scale: Double) -> Box? {
            guard left <= right else { return nil }
            return Box(minX: Double(left) / scale, maxX: Double(right + 1) / scale,
                       minY: Double(top) / scale, maxY: Double(bottom + 1) / scale)
        }
    }

    static func image(fromBGRA data: Data, width: Int, height: Int, bytesPerRow: Int) -> CGImage? {
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        let layout = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: bytesPerRow,
                       space: sRGB, bitmapInfo: CGBitmapInfo(rawValue: layout), provider: provider,
                       decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    static func loadPNG(_ file: URL) throws -> (image: CGImage, scale: Double) {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { throw Failure("cannot read \(file.path)") }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let dotsPerInch = properties?[kCGImagePropertyDPIWidth] as? Double ?? 72
        return (image, dotsPerInch / 72)
    }

    static func savePNG(_ image: CGImage, to file: URL, scale: Double) throws {
        let dotsPerInch = 72 * scale
        guard let destination = CGImageDestinationCreateWithURL(file as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { throw Failure("cannot create \(file.path)") }
        CGImageDestinationAddImage(destination, image, [kCGImagePropertyDPIWidth: dotsPerInch, kCGImagePropertyDPIHeight: dotsPerInch] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw Failure("cannot write \(file.path)") }
    }
}

extension PillFrames {
    struct Finding: Equatable {
        let ms: Int
        let note: String
    }

    static func findings(in measurements: [Measurement], tolerance: Double = jumpTolerance) -> [Finding] {
        let jumpsPerMetric = Box.metrics.map { jumps(of: $0.value, in: measurements) }
        return measurements.indices.compactMap { index in
            let note = flicker(at: index, in: measurements) ?? cut(at: index, in: measurements)
                ?? jump(at: index, among: jumpsPerMetric, beyond: tolerance).map { $0 + strength(of: measurements[index]) }
            return note.map { Finding(ms: measurements[index].ms, note: $0) }
        }
    }

    private static func flicker(at index: Int, in measurements: [Measurement]) -> String? {
        guard measurements.indices.dropFirst().dropLast().contains(index) else { return nil }
        switch (measurements[index - 1].box, measurements[index].box, measurements[index + 1].box) {
        case (.some, nil, .some): return "the pill vanishes for a single frame"
        case (nil, .some, nil): return "the pill shows for a single frame"
        default: return nil
        }
    }

    private static func strength(of measurement: Measurement) -> String {
        measurement.strength > 0 ? " at strength \(measurement.strength)" : ""
    }

    private static func cut(at index: Int, in measurements: [Measurement]) -> String? {
        guard index > 0, measurements[index].box == nil, measurements[index - 1].strength > cutStrength else { return nil }
        return "the pill cuts out from strength \(measurements[index - 1].strength)"
    }

    private static func jump(at index: Int, among jumpsPerMetric: [[Double]], beyond tolerance: Double) -> String? {
        let leaps = zip(Box.metrics, jumpsPerMetric).compactMap { metric, jumps in
            abs(jumps[index]) > tolerance ? "\(metric.name) \(String(format: "%+.1f", jumps[index])) pt" : nil
        }
        return leaps.isEmpty ? nil : "jumps: " + leaps.joined(separator: ", ")
    }

    private static func jumps(of value: KeyPath<Box, Double>, in measurements: [Measurement]) -> [Double] {
        measurements.indices.map { index in
            guard index >= 2, index + 1 < measurements.count else { return 0 }
            return jump(across: measurements[index - 2...index + 1], of: value) ?? 0
        }
    }

    private static func jump(across window: ArraySlice<Measurement>, of value: KeyPath<Box, Double>) -> Double? {
        let samples = window.compactMap { measurement in
            measurement.box.map { (ms: Double(measurement.ms), value: $0[keyPath: value]) }
        }
        guard samples.count == 4 else { return nil }
        let pairs = zip(samples, samples.dropFirst())
        let steps = pairs.map { $1.value - $0.value }
        let elapsed = samples[2].ms - samples[1].ms
        let stepsInTime = pairs.map { ($1.value - $0.value) / ($1.ms - $0.ms) * elapsed }
        guard let againstTime = spike(among: stepsInTime), let againstFrames = spike(among: steps) else { return nil }
        return abs(againstTime) < abs(againstFrames) ? againstTime : againstFrames
    }

    private static func spike(among steps: [Double]) -> Double? {
        let againstBefore = steps[1] - steps[0]
        let againstAfter = steps[1] - steps[2]
        guard againstBefore * againstAfter > 0 else { return nil }
        return abs(againstBefore) < abs(againstAfter) ? againstBefore : againstAfter
    }
}
#endif
