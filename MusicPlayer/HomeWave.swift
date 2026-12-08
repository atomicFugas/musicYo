import AppKit
import ImageIO
import MetalKit
import simd
import SwiftUI

struct HomeLightField: View {
    private enum ArtworkSource: Equatable {
        case artwork(Data)
        case loading
        case unavailable
    }

    let playback: Playback
    let allowsAnimation: Bool
    let centerX: CGFloat
    let radius: CGFloat
    let artworkCenterLift: CGFloat
    var showsWave = true

    @Environment(\.colorScheme) private var colorScheme
    @State private var artworkPalette: WavePalette?

    var body: some View {
        let track = playback.current
        let hasTrack = track != nil
        let isDark = colorScheme == .dark
        let source = artworkSource
        let palette = artworkPalette ?? .neutral

        GeometryReader { geometry in
            let size = geometry.size
            let center = CGPoint(x: centerX * size.width,
                                 y: size.height * 0.5 - (hasTrack ? artworkCenterLift : 0))
            let backdrop = palette.backdrop(isDark: isDark, hasArtwork: artworkPalette != nil)

            RadialGradient(colors: [backdrop.center, backdrop.edge],
                           center: UnitPoint(x: centerX, y: center.y / max(1, size.height)),
                           startRadius: 0, endRadius: max(1, radius * 3.1))
                .animation(allowsAnimation ? .easeInOut(duration: 0.55) : nil, value: artworkPalette?.background)
                .overlay {
                    if hasTrack && showsWave {
                        effect(palette: palette, isDark: isDark)
                            .frame(width: radius * 4.8, height: radius * 4.8)
                            .position(center)
                            .transition(.opacity)
                    }
                }
        }
        .task(id: source) {
            guard !Task.isCancelled else { return }
            switch source {
            case .loading:
                break
            case .unavailable:
                artworkPalette = nil
            case .artwork(let artwork):
                let target = await Task.detached(priority: .utility) {
                    WavePalette.extract(from: artwork)
                }.value
                guard !Task.isCancelled else { return }
                artworkPalette = target
            }
        }
    }

    private var artworkSource: ArtworkSource {
        if let artwork = playback.current?.artwork { return .artwork(artwork) }
        return playback.isLoadingArtwork ? .loading : .unavailable
    }

    @ViewBuilder
    private func effect(palette: WavePalette, isDark: Bool) -> some View {
        let colors = palette.adjusted(isDark: isDark)
        if let resources = WaveMetalView.Resources.shared {
            WaveMetalView(resources: resources, playback: playback, palette: colors,
                          isDark: isDark, allowsAnimation: allowsAnimation, isPlaying: playback.isPlaying,
                          side: radius * 4.8)
        } else {
            RadialGradient(colors: [Color(red: Double(colors.base.x), green: Double(colors.base.y),
                                         blue: Double(colors.base.z)).opacity(0.48), .clear],
                           center: .center, startRadius: radius * 0.35, endRadius: radius * 2.1)
        }
    }
}

private struct WaveMetalView: NSViewRepresentable {
    private static let framesPerSecond = 24
    let resources: Resources
    let playback: Playback
    let palette: WavePalette
    let isDark: Bool
    let allowsAnimation: Bool
    let isPlaying: Bool
    let side: CGFloat

    func makeCoordinator() -> Renderer {
        Renderer(resources: resources, playback: playback, palette: palette)
    }

    func makeNSView(context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: resources.device)
        view.isPaused = true
        view.enableSetNeedsDisplay = true
        view.preferredFramesPerSecond = Self.framesPerSecond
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
        let edge = min(256, max(1, Int(side.rounded(.up))))
        let size = CGSize(width: edge, height: edge)
        let sizeChanged = view.drawableSize != size
        let appearanceChanged = renderer.update(palette: palette, isDark: isDark,
                                                allowsAnimation: allowsAnimation, isPlaying: isPlaying)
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
            var shape: SIMD4<Float>
        }

        private let resources: Resources
        private let playback: Playback
        private var palette: WavePalette
        private var target: WavePalette
        private var isDark = false
        private var isPlaying = false
        private var light = SIMD3<Float>.zero
        private var shape = SIMD4<Float>.zero
        private var lastFrame: TimeInterval?
        private var time: Float = 0
        private var isAnimating: Bool {
            isPlaying || simd_reduce_max(light) > 0.012 || simd_reduce_max(shape) > 0.012
                || palette.differsVisibly(from: target)
        }

        init(resources: Resources, playback: Playback, palette: WavePalette) {
            self.resources = resources
            self.playback = playback
            self.palette = palette
            self.target = palette
        }

        func update(palette: WavePalette, isDark: Bool, allowsAnimation: Bool,
                    isPlaying: Bool) -> Bool {
            let playing = allowsAnimation && isPlaying
            let changed = target != palette || self.isDark != isDark || self.isPlaying != playing
            let wasAnimating = isAnimating
            target = palette
            self.isDark = isDark
            self.isPlaying = playing
            if !allowsAnimation || !isAnimating { settle() }
            return changed || wasAnimating != isAnimating
        }

        func updateDrawMode(for view: MTKView) {
            let paused = !isAnimating
            if view.isPaused != paused {
                view.enableSetNeedsDisplay = paused
                view.isPaused = paused
            }
        }

        private func settle() {
            lastFrame = nil
            light = .zero
            shape = .zero
            palette = target
        }

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

        func draw(in view: MTKView) {
            guard let pass = view.currentRenderPassDescriptor,
                  let drawable = view.currentDrawable,
                  let command = resources.queue.makeCommandBuffer(),
                  let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return }

            if isAnimating { advanceFrame() }
            var uniforms = Uniforms(motion: SIMD4(time, light.x, light.y, light.z),
                                    base: SIMD4(palette.base, isDark ? 1 : 0),
                                    highlight: SIMD4(palette.highlight, 0),
                                    accent: SIMD4(palette.accent, 0), shape: shape)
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
            let delta = lastFrame.map { Float(min(0.08, now - $0)) } ?? 1.0 / Float(WaveMetalView.framesPerSecond)
            lastFrame = now
            let spectrum = isPlaying ? playback.audioSpectrum() : .silence
            let bands = SIMD3(Float(spectrum.bass) * 0.8, Float(spectrum.middle), Float(spectrum.treble))
            let brightness = simd_min(bands * 2.35 + SIMD3(repeating: Float(spectrum.beat) * 0.38), .one)
            let peak = simd_reduce_max(bands)
            let relative = bands / max(0.025, peak)
            let deformation = relative * min(1, peak * 3.4)
            let expansion = Float(spectrum.bass) * 0.13 + Float(spectrum.beat) * 0.045
            shape += (SIMD4(deformation, expansion) - shape) * (1 - exp(-delta / 0.22))
            for band in 0..<3 {
                let response: Float = brightness[band] > light[band] ? 0.11 : 0.26
                light[band] += (brightness[band] - light[band]) * (1 - exp(-delta / response))
            }
            if isPlaying { time += delta * (0.32 + Float(spectrum.level) * 0.22) }
            palette.blend(toward: target, amount: 1 - exp(-delta / 0.68))
            if !isAnimating { settle() }
        }
    }
}

private struct WavePalette: Equatable, Sendable {
    let background: SIMD3<Float>
    var base: SIMD3<Float>
    var highlight: SIMD3<Float>
    var accent: SIMD3<Float>

    static let neutral = WavePalette(background: SIMD3(0.40, 0.43, 0.48),
                                     base: SIMD3(0.38, 0.48, 0.65),
                                     highlight: SIMD3(0.57, 0.64, 0.78),
                                     accent: SIMD3(0.43, 0.40, 0.64))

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

        var bins: [Int: Sample] = [:]
        var totalWeight: Float = 0
        for offset in stride(from: 0, to: side * rowBytes, by: 4) {
            let alpha = Float(bytes[offset + 3])
            guard alpha >= 64 else { continue }
            let rgb = SIMD3(Float(bytes[offset]), Float(bytes[offset + 1]), Float(bytes[offset + 2])) / alpha
            let weight = alpha / 255
            let key = min(5, Int(rgb.x * 6)) * 36 + min(5, Int(rgb.y * 6)) * 6 + min(5, Int(rgb.z * 6))
            bins[key, default: Sample()].add(rgb, weight: weight)
            totalWeight += weight
        }

        guard let dominant = bins.max(by: {
            $0.value.weight == $1.value.weight ? $0.key > $1.key : $0.value.weight < $1.value.weight
        }) else { return .neutral }
        let background = dominant.value.color
        // Ignore isolated pixels and prefer colors that contrast with the colors already selected.
        let candidates = bins.filter { $0.key != dominant.key && $0.value.weight >= totalWeight * 0.007 }
            .sorted { $0.key < $1.key }.map(\.value)
        var colors = [background]
        for _ in 0..<3 {
            var bestColor: SIMD3<Float>?
            var bestScore: Float = 0
            for sample in candidates {
                let color = sample.color
                let distance = colors.map { simd_distance_squared(color, $0) }.min() ?? 0
                guard distance >= 0.032 else { continue }
                let frequency = max(0.025, sample.weight / totalWeight)
                let score = distance * (0.7 + 0.3 * colorfulness(color)) / sqrt(frequency)
                if score > bestScore {
                    bestScore = score
                    bestColor = color
                }
            }
            guard let bestColor else { break }
            colors.append(bestColor)
        }

        return WavePalette(background: background, base: colors.dropFirst(3).first ?? background,
                           highlight: colors.dropFirst(2).first ?? background,
                           accent: colors.dropFirst().first ?? background)
    }

    func backdrop(isDark: Bool, hasArtwork: Bool) -> (center: Color, edge: Color) {
        let center = isDark ? SIMD3<Float>(0.145, 0.148, 0.163) : SIMD3(repeating: 0.96)
        let edge = isDark ? SIMD3<Float>(0.086, 0.089, 0.096) : SIMD3(0.951, 0.952, 0.955)
        let centerWeight: Float = hasArtwork ? (isDark ? 0.27 : 0.23) : 0
        let edgeWeight: Float = hasArtwork ? (isDark ? 0.19 : 0.15) : 0
        func color(_ rgb: SIMD3<Float>) -> Color {
            Color(red: Double(rgb.x), green: Double(rgb.y), blue: Double(rgb.z))
        }
        return (color(center + (background - center) * centerWeight),
                color(edge + (background - edge) * edgeWeight))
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
        return WavePalette(background: background, base: tint(base, level: isDark ? 0.38 : 0.34),
                           highlight: tint(highlight, level: hasWhite ? (isDark ? 0.82 : 0.79) : (isDark ? 0.68 : 0.60)),
                           accent: tint(accent, level: isDark ? 0.51 : 0.43))
    }

    mutating func blend(toward target: WavePalette, amount: Float) {
        base += (target.base - base) * amount
        highlight += (target.highlight - highlight) * amount
        accent += (target.accent - accent) * amount
    }

    func differsVisibly(from target: WavePalette) -> Bool {
        max(simd_distance_squared(base, target.base), simd_distance_squared(highlight, target.highlight),
            simd_distance_squared(accent, target.accent)) > 0.0001
    }

    private static func luminance(_ rgb: SIMD3<Float>) -> Float {
        simd_dot(rgb, SIMD3(0.2126, 0.7152, 0.0722))
    }

    private static func colorfulness(_ rgb: SIMD3<Float>) -> Float {
        max(rgb.x, rgb.y, rgb.z) - min(rgb.x, rgb.y, rgb.z)
    }
}
