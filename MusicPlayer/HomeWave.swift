import AppKit
import ImageIO
import MetalKit
import simd
import SwiftUI

struct HomeLightField: View {
    fileprivate static let restingScale: Float = 0.74

    let playback: Playback
    let allowsAnimation: Bool
    let centerX: CGFloat
    let radius: CGFloat
    let artworkCenterLift: CGFloat

    @Environment(\.colorScheme) private var colorScheme
    @State private var palette = WavePalette.neutral

    var body: some View {
        let track = playback.current
        let artwork = track?.artwork
        let hasTrack = track != nil
        let isDark = colorScheme == .dark

        GeometryReader { geometry in
            let size = geometry.size
            let center = CGPoint(x: centerX * size.width,
                                 y: size.height * 0.5 - (hasTrack ? artworkCenterLift : 0))
            let base = isDark ? Color(red: 0.086, green: 0.089, blue: 0.096)
                : Color(red: 0.951, green: 0.952, blue: 0.955)
            let inner = isDark ? Color(red: 0.145, green: 0.148, blue: 0.163) : Color(white: 0.96)

            RadialGradient(colors: [inner, base],
                           center: UnitPoint(x: centerX, y: center.y / max(1, size.height)),
                           startRadius: 0, endRadius: max(1, radius * 3.1))
                .overlay {
                    if hasTrack {
                        effect(isDark: isDark, trackID: track?.id)
                            .frame(width: radius * 4.8, height: radius * 4.8)
                            .position(center)
                            .transition(.opacity)
                    }
                }
        }
        .task(id: artwork) {
            guard let artwork else {
                palette = .neutral
                return
            }
            let target = await Task.detached(priority: .utility) {
                WavePalette.extract(from: artwork)
            }.value
            guard !Task.isCancelled else { return }
            palette = target
        }
    }

    @ViewBuilder
    private func effect(isDark: Bool, trackID: String?) -> some View {
        let colors = palette.adjusted(isDark: isDark)
        if let resources = WaveMetalView.Resources.shared {
            WaveMetalView(resources: resources, playback: playback, palette: colors,
                          isDark: isDark, allowsAnimation: allowsAnimation, isPlaying: playback.isPlaying, trackID: trackID,
                          side: radius * 4.8)
        } else {
            RadialGradient(colors: [Color(red: Double(colors.base.x), green: Double(colors.base.y),
                                         blue: Double(colors.base.z)).opacity(0.48), .clear],
                           center: .center, startRadius: radius * 0.35, endRadius: radius * 2.1)
                .scaleEffect(playback.isPlaying ? 1 : CGFloat(Self.restingScale))
        }
    }
}

private struct WaveMetalView: NSViewRepresentable {
    let resources: Resources
    let playback: Playback
    let palette: WavePalette
    let isDark: Bool
    let allowsAnimation: Bool
    let isPlaying: Bool
    let trackID: String?
    let side: CGFloat

    func makeCoordinator() -> Renderer {
        Renderer(resources: resources, playback: playback, palette: palette)
    }

    func makeNSView(context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: resources.device)
        view.isPaused = true
        view.enableSetNeedsDisplay = true
        view.preferredFramesPerSecond = 30
        view.autoResizeDrawable = false
        view.colorPixelFormat = .bgra8Unorm
        view.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        view.clearColor = MTLClearColorMake(0, 0, 0, 0)
        view.layer?.isOpaque = false
        view.delegate = context.coordinator
        return view
    }

    func updateNSView(_ view: MTKView, context: Context) {
        let renderer = context.coordinator
        let edge = min(384, max(1, Int(side.rounded(.up))))
        let size = CGSize(width: edge, height: edge)
        let sizeChanged = view.drawableSize != size
        let appearanceChanged = renderer.update(palette: palette, isDark: isDark,
                                                allowsAnimation: allowsAnimation, isPlaying: isPlaying, trackID: trackID)
        if sizeChanged { view.drawableSize = size }

        renderer.updateDrawMode(for: view)
        if view.isPaused && (sizeChanged || appearanceChanged) { view.needsDisplay = true }
    }

    static func dismantleNSView(_ view: MTKView, coordinator: Renderer) {
        view.isPaused = true
        view.delegate = nil
    }

    @MainActor
    struct Resources {
        static let shared = Resources()

        let device: any MTLDevice
        let queue: any MTLCommandQueue
        let pipeline: any MTLRenderPipelineState

        private init?() {
            guard let device = MTLCreateSystemDefaultDevice(),
                  let queue = device.makeCommandQueue(),
                  let library = device.makeDefaultLibrary(),
                  let vertex = library.makeFunction(name: "homeWaveVertex"),
                  let fragment = library.makeFunction(name: "homeWaveFragment") else { return nil }
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = vertex
            descriptor.fragmentFunction = fragment
            descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
            guard let pipeline = try? device.makeRenderPipelineState(descriptor: descriptor) else { return nil }
            self.device = device
            self.queue = queue
            self.pipeline = pipeline
        }
    }

    @MainActor
    final class Renderer: NSObject, MTKViewDelegate {
        private struct Uniforms {
            // Keep these vectors in the same order as HomeWaveUniforms in Metal.
            var motion: SIMD4<Float>
            var base: SIMD4<Float>
            var highlight: SIMD4<Float>
            var accent: SIMD4<Float>
            var flash: SIMD4<Float>
            var shape: SIMD4<Float>
            var contour: SIMD4<Float>
        }

        private let resources: Resources
        private let playback: Playback
        private var palette: WavePalette
        private var target: WavePalette
        private var isDark = false
        private var isPlaying = false
        private var isContracting = false
        private var trackID: String?
        private var scale = HomeLightField.restingScale
        private var bandTotal = SIMD3<Float>.zero
        private var bandTime: Float = 0
        private var lead = SIMD3<Float>.zero
        private var leadTarget = SIMD3<Float>.zero
        private var contour = SIMD3<Float>.zero
        private var flashStrength: Float = 0
        private var flashAngle: Float = 0
        private var previousBeat: Float = 0
        private var lastFlash = -Double.infinity
        private var lastFrame: TimeInterval?
        private var time: Float = 0
        private var audio = SIMD3<Float>.zero

        init(resources: Resources, playback: Playback, palette: WavePalette) {
            self.resources = resources
            self.playback = playback
            self.palette = palette
            self.target = palette
        }

        func update(palette: WavePalette, isDark: Bool, allowsAnimation: Bool,
                    isPlaying: Bool, trackID: String?) -> Bool {
            let playing = allowsAnimation && isPlaying
            let scaleBefore = scale
            let trackChanged = self.trackID != trackID
            let changed = target != palette || self.isDark != isDark || self.isPlaying != playing || trackChanged
            target = palette
            self.isDark = isDark
            self.trackID = trackID
            if trackChanged || !playing {
                bandTime = 0
                bandTotal = .zero
                leadTarget = .zero
            }
            isContracting = allowsAnimation && !isPlaying && scale > HomeLightField.restingScale
            if !allowsAnimation { scale = isPlaying ? 1 : HomeLightField.restingScale }
            self.isPlaying = playing
            if !playing {
                flashStrength = 0
                previousBeat = 0
                if !isContracting { settle() }
            }
            return changed || scaleBefore != scale
        }

        func updateDrawMode(for view: MTKView) {
            let paused = !isPlaying && !isContracting
            if view.isPaused != paused {
                view.enableSetNeedsDisplay = paused
                view.isPaused = paused
            }
        }

        private func settle() {
            lastFrame = nil
            audio = .zero
            lead = .zero
            contour = .zero
            palette = target
        }

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

        func draw(in view: MTKView) {
            guard let pass = view.currentRenderPassDescriptor,
                  let drawable = view.currentDrawable,
                  let command = resources.queue.makeCommandBuffer(),
                  let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return }

            if isPlaying || isContracting { advanceFrame() }
            var uniforms = Uniforms(motion: SIMD4(time, audio.x, audio.y, audio.z),
                                    base: SIMD4(palette.base, isDark ? 1 : 0),
                                    highlight: SIMD4(palette.highlight, 0),
                                    accent: SIMD4(palette.accent, flashAngle),
                                    flash: SIMD4(target.brightest, flashStrength), shape: SIMD4(lead, scale),
                                    contour: SIMD4(contour, 0))
            encoder.setRenderPipelineState(resources.pipeline)
            encoder.setVertexBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
            encoder.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            encoder.endEncoding()
            command.present(drawable)
            command.commit()
            updateDrawMode(for: view)
        }

        private func advanceFrame() {
            let now = ProcessInfo.processInfo.systemUptime
            let delta = Float(min(0.08, now - (lastFrame ?? now)))
            lastFrame = now
            if isPlaying {
                scale = min(1, scale + delta * 0.95)
            } else {
                scale = max(HomeLightField.restingScale, scale - delta * 0.85)
                if scale == HomeLightField.restingScale {
                    isContracting = false
                    settle()
                    return
                }
            }
            let spectrum = isPlaying ? playback.audioSpectrum() : .silence
            let bands = SIMD3(Float(spectrum.bass) * 0.8, Float(spectrum.middle), Float(spectrum.treble))
            if isPlaying { updateLead(bands: bands, delta: delta) }
            let strongest = max(bands.x, bands.y, bands.z)
            let relative = bands / max(0.025, strongest)
            let contourTarget = relative * relative * min(1, strongest * 3.4)
            contour += (contourTarget - contour) * (1 - exp(-delta / 0.17))
            lead += (leadTarget - lead) * (1 - exp(-delta / 0.42))
            let sample = SIMD3(Float(spectrum.bass), Float(spectrum.level), Float(spectrum.beat))
            flashStrength = max(0, flashStrength - delta / 0.26)
            if sample.z >= 0.18, sample.z > previousBeat + 0.025, now - lastFlash >= 0.42 {
                flashStrength = min(1, 0.63 + 0.37 * sample.z)
                flashAngle = (flashAngle + 2.4).truncatingRemainder(dividingBy: 2 * .pi)
                lastFlash = now
            }
            previousBeat = sample.z
            for band in 0..<3 {
                let response: Float = sample[band] > audio[band] ? 0.042 : 0.20
                audio[band] += (sample[band] - audio[band]) * (1 - exp(-delta / response))
            }
            time += delta * (0.32 + 0.26 * audio.y)
            palette.blend(toward: target, amount: 1 - exp(-delta / 0.68))
        }

        private func updateLead(bands: SIMD3<Float>, delta: Float) {
            bandTotal += bands * delta
            bandTime += delta
            guard bandTime >= 5 else { return }

            let average = bandTotal / bandTime
            let winner = (0..<3).max { average[$0] < average[$1] } ?? 0
            let runnerUp = max(average[(winner + 1) % 3], average[(winner + 2) % 3])
            leadTarget = .zero
            if average[winner] > 0.018 {
                let margin = (average[winner] - runnerUp) / average[winner]
                leadTarget[winner] = min(0.24, margin * 0.38)
            }
            bandTime = 0
            bandTotal = .zero
        }
    }
}

private struct WavePalette: Equatable, Sendable {
    var base: SIMD3<Float>
    var highlight: SIMD3<Float>
    var accent: SIMD3<Float>
    let brightest: SIMD3<Float>

    static let sectorCount = 8

    static let neutral = WavePalette(base: SIMD3(0.38, 0.48, 0.65),
                                     highlight: SIMD3(0.57, 0.64, 0.78),
                                     accent: SIMD3(0.43, 0.40, 0.64),
                                     brightest: SIMD3(0.68, 0.77, 0.96))

    private struct Sample {
        var sum = SIMD3<Float>.zero
        var weight: Float = 0

        var color: SIMD3<Float> { sum / weight }

        mutating func add(_ color: SIMD3<Float>, weight: Float) {
            sum += color * weight
            self.weight += weight
        }
    }

    static func extract(from artwork: Data) -> WavePalette {
        let side = 32
        let rowBytes = side * 4
        guard let source = CGImageSourceCreateWithData(artwork as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: side * 2
              ] as CFDictionary),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let bitmap = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                                     bytesPerRow: rowBytes, space: space,
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue |
                                        CGBitmapInfo.byteOrder32Big.rawValue),
              let bytes = bitmap.data?.assumingMemoryBound(to: UInt8.self) else { return .neutral }

        let scale = Double(side) / Double(min(image.width, image.height))
        let width = Double(image.width) * scale
        let height = Double(image.height) * scale
        bitmap.draw(image, in: CGRect(x: (Double(side) - width) / 2, y: (Double(side) - height) / 2,
                                      width: width, height: height))

        var overall = Sample()
        var whites = Sample()
        var groups = [[Int: Sample]](repeating: [:], count: sectorCount)
        let center = Float(side - 1) * 0.5
        let slice = 2 * Float.pi / Float(sectorCount)
        var brightest = SIMD3<Float>.zero
        var brightness: Float = -1
        for offset in stride(from: 0, to: side * rowBytes, by: 4) {
            let alpha = Float(bytes[offset + 3])
            guard alpha >= 64 else { continue }
            let rgb = SIMD3(Float(bytes[offset]), Float(bytes[offset + 1]), Float(bytes[offset + 2])) / alpha
            let chroma = colorfulness(rgb)
            let lightness = luminance(rgb)
            if chroma < 0.20 && lightness > 0.73 {
                whites.add(rgb, weight: alpha / 255)
            }
            let visibleBrightness = lightness * (alpha / 255)
            if visibleBrightness > brightness {
                brightest = simd_clamp(rgb, .zero, .one)
                brightness = visibleBrightness
            }
            let weight = (alpha / 255) * (0.15 + 0.85 * chroma + 0.22 * lightness)
            overall.add(rgb, weight: weight)
            let key = Int(rgb.x * 7) * 64 + Int(rgb.y * 7) * 8 + Int(rgb.z * 7)
            let pixel = offset / 4
            let x = Float(pixel % side) - center
            let y = center - Float(pixel / side)
            let angle = atan2(y, x)
            let sector = Int((angle + 2 * .pi + slice / 2) / slice) % sectorCount
            groups[sector][key, default: Sample()].add(rgb, weight: weight)
        }

        guard overall.weight > 0 else { return .neutral }
        let average = overall.color
        let sectorColors = groups.map { bins -> SIMD3<Float> in
            bins.max { left, right in
                func score(_ sample: Sample) -> Float {
                    sqrt(sample.weight) * (0.18 + simd_distance(sample.color, average))
                }
                let lhs = score(left.value)
                let rhs = score(right.value)
                return lhs == rhs ? left.key < right.key : lhs < rhs
            }?.value.color ?? average
        }

        let accent = sectorColors.max {
            simd_distance_squared($0, average) < simd_distance_squared($1, average)
        } ?? average
        let base = sectorColors.max {
            simd_distance_squared($0, accent) < simd_distance_squared($1, accent)
        } ?? average
        func contrast(_ color: SIMD3<Float>) -> Float {
            min(simd_distance_squared(color, base), simd_distance_squared(color, accent))
        }
        let highlight = sectorColors.max { contrast($0) < contrast($1) } ?? average
        let chromatic = groups.flatMap { $0.values }.filter {
            $0.weight >= overall.weight * 0.004 && colorfulness($0.color) >= 0.23
        }.sorted {
            let left = colorfulness($0.color) * sqrt($0.weight)
            let right = colorfulness($1.color) * sqrt($1.weight)
            return left > right
        }
        let color = chromatic.first?.color
        let light = whites.weight >= 8 ? whites.color : nil
        guard let color else {
            return WavePalette(base: base, highlight: light ?? highlight, accent: accent,
                               brightest: brightest)
        }

        let hue = chromaticDirection(color)
        let contrasting = chromatic.first {
            simd_distance_squared(chromaticDirection($0.color), hue) > 0.22
        }?.color
        // Keep a strong hue even when highlights and shadows occupy most sectors.
        return WavePalette(base: contrasting ?? color, highlight: light ?? contrasting ?? highlight,
                           accent: color, brightest: brightest)
    }

    func adjusted(isDark: Bool) -> WavePalette {
        func tint(_ rgb: SIMD3<Float>, level: Float) -> SIMD3<Float> {
            let luma = Self.luminance(rgb)
            let target = level + (luma - 0.5) * 0.27
            let offset = (rgb - SIMD3(repeating: luma)) * 1.16
            let peak = max(offset.x, offset.y, offset.z)
            let trough = min(offset.x, offset.y, offset.z)
            let saturation = min(1, (0.96 - target) / max(0.001, peak), (target - 0.06) / max(0.001, -trough))
            return SIMD3(repeating: target) + offset * saturation
        }

        let hasWhite = Self.colorfulness(highlight) < 0.20 && Self.luminance(highlight) > 0.73
        return WavePalette(base: tint(base, level: isDark ? 0.38 : 0.34),
                           highlight: tint(highlight, level: hasWhite ? (isDark ? 0.82 : 0.79) : (isDark ? 0.68 : 0.60)),
                           accent: tint(accent, level: isDark ? 0.51 : 0.43), brightest: brightest)
    }

    mutating func blend(toward target: WavePalette, amount: Float) {
        base += (target.base - base) * amount
        highlight += (target.highlight - highlight) * amount
        accent += (target.accent - accent) * amount
    }

    private static func luminance(_ rgb: SIMD3<Float>) -> Float {
        simd_dot(rgb, SIMD3(0.2126, 0.7152, 0.0722))
    }

    private static func colorfulness(_ rgb: SIMD3<Float>) -> Float {
        max(rgb.x, rgb.y, rgb.z) - min(rgb.x, rgb.y, rgb.z)
    }

    private static func chromaticDirection(_ rgb: SIMD3<Float>) -> SIMD3<Float> {
        let center = (rgb.x + rgb.y + rgb.z) / 3
        return simd_normalize(rgb - SIMD3(repeating: center))
    }
}
