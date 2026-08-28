import Foundation
import MetalKit
import simd

/// Metal renderer for the particle orb.
///
/// A shell of points that rotates, wobbles, and ripples with the live spectrum. All
/// motion is derived in the vertex shader from a static particle buffer, so a frame
/// costs one draw call and an 80-byte uniform write — cheap enough to leave running
/// behind everything else the user is doing.
final class OrbRenderer: NSObject, MTKViewDelegate {

    /// Laid out as six bare floats to match Metal's `packed_float3` struct exactly.
    /// A `SIMD3<Float>` here would be 16-byte aligned — 32 bytes of stride against
    /// the shader's 24 — and every particle after the first would be read from the
    /// wrong offset, collapsing the sphere into a line.
    private struct Particle {
        var baseX: Float
        var baseY: Float
        var baseZ: Float
        var phase: Float
        var radius: Float
        var band: Float
    }

    private struct Uniforms {
        var viewProjection: simd_float4x4
        var time: Float
        var amplitude: Float
        var state: Float
        var pointScale: Float
    }

    static let particleCount = 2600

    /// Vertical field of view. Shared by the projection matrix and the point
    /// sizing below — they have to agree or the particles scale wrongly.
    private static let fieldOfView: Float = 45 * .pi / 180

    /// Radius of one particle, in the same world units as the shell (~22–29).
    /// Deliberately small: the glow comes from additive overlap, not from size.
    private static let particleWorldRadius: Float = 0.42

    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private var pipeline: MTLRenderPipelineState?
    private let particleBuffer: MTLBuffer
    private let bandBuffer: MTLBuffer

    private var aspect: Float = 1
    private var startTime = CFAbsoluteTimeGetCurrent()

    /// Written from the main actor; read on the render thread. Both are plain
    /// floats and a torn read costs at most one frame of staleness.
    var state: JarvisState = .idle
    private var targetBands = [Float](repeating: 0, count: SpectrumAnalyzer.bandCount)
    private var smoothBands = [Float](repeating: 0, count: SpectrumAnalyzer.bandCount)
    private var amplitude: Float = 0

    init?(device: MTLDevice) {
        guard let queue = device.makeCommandQueue() else { return nil }
        self.device = device
        self.queue = queue

        var particles: [Particle] = []
        particles.reserveCapacity(Self.particleCount)
        for index in 0..<Self.particleCount {
            // Even distribution over the sphere: uniform in cos(phi), not in phi,
            // otherwise the poles bunch up.
            let theta = Float.random(in: 0..<(2 * .pi))
            let cosPhi = Float.random(in: -1...1)
            let sinPhi = (1 - cosPhi * cosPhi).squareRoot()
            let direction = SIMD3<Float>(sinPhi * cos(theta), sinPhi * sin(theta), cosPhi)

            particles.append(Particle(
                baseX: direction.x,
                baseY: direction.y,
                baseZ: direction.z,
                phase: Float.random(in: 0..<1000),
                radius: pow(Float.random(in: 0...1), 0.5),
                // Low bands carry the voice, so weight the shell toward them.
                band: Float(min(SpectrumAnalyzer.bandCount - 1,
                                Int(pow(Float(index % SpectrumAnalyzer.bandCount) / Float(SpectrumAnalyzer.bandCount), 1.4)
                                    * Float(SpectrumAnalyzer.bandCount))))
            ))
        }

        guard let particleBuffer = device.makeBuffer(
                bytes: particles,
                length: MemoryLayout<Particle>.stride * particles.count,
                options: .storageModeShared),
              let bandBuffer = device.makeBuffer(
                length: MemoryLayout<Float>.stride * SpectrumAnalyzer.bandCount,
                options: .storageModeShared)
        else { return nil }

        self.particleBuffer = particleBuffer
        self.bandBuffer = bandBuffer
        super.init()

        assert(MemoryLayout<Particle>.stride == 24, "Particle layout must match the shader's")
        assert(MemoryLayout<Uniforms>.stride == 80, "Uniforms layout must match the shader's")
        buildPipeline()
    }

    private func buildPipeline() {
        // default.metallib is compiled by build.sh into the app bundle's Resources.
        let library = (try? device.makeDefaultLibrary(bundle: .main)) ?? device.makeDefaultLibrary()
        guard let library,
              let vertexFunction = library.makeFunction(name: "orb_vertex"),
              let fragmentFunction = library.makeFunction(name: "orb_fragment")
        else {
            Log.orb.error("Metal library missing — the orb will not render")
            return
        }

        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = vertexFunction
        descriptor.fragmentFunction = fragmentFunction

        let attachment = descriptor.colorAttachments[0]!
        attachment.pixelFormat = .bgra8Unorm
        // Additive blending is what turns overlapping points into the glow.
        attachment.isBlendingEnabled = true
        attachment.rgbBlendOperation = .add
        attachment.alphaBlendOperation = .add
        attachment.sourceRGBBlendFactor = .one
        attachment.sourceAlphaBlendFactor = .one
        attachment.destinationRGBBlendFactor = .one
        attachment.destinationAlphaBlendFactor = .one

        do {
            pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
        } catch {
            Log.orb.error("Pipeline failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: - Input from the audio layer

    func update(levels: [Float]) {
        guard levels.count == SpectrumAnalyzer.bandCount else { return }
        targetBands = levels
    }

    // MARK: - MTKViewDelegate

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        aspect = size.height > 0 ? Float(size.width / size.height) : 1
    }

    func draw(in view: MTKView) {
        guard let pipeline,
              let drawable = view.currentDrawable,
              let descriptor = view.currentRenderPassDescriptor,
              let commandBuffer = queue.makeCommandBuffer(),
              let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: descriptor)
        else { return }

        // Ease toward the incoming spectrum so the orb never snaps between frames.
        var sum: Float = 0
        let pointer = bandBuffer.contents().bindMemory(to: Float.self, capacity: SpectrumAnalyzer.bandCount)
        for index in 0..<SpectrumAnalyzer.bandCount {
            smoothBands[index] += (targetBands[index] - smoothBands[index]) * 0.28
            pointer[index] = smoothBands[index]
            sum += smoothBands[index]
        }
        amplitude = min(1, sum / Float(SpectrumAnalyzer.bandCount) * 2.2)

        var uniforms = Uniforms(
            viewProjection: viewProjectionMatrix(),
            time: Float(CFAbsoluteTimeGetCurrent() - startTime),
            amplitude: amplitude,
            state: Float(stateIndex),
            // Projected size of `particleWorldRadius` at one world unit of depth;
            // the shader divides by w. The old constant produced ~0.03px, so
            // every point fell back on the 1.5px floor and the orb rendered as
            // dust at any window size.
            pointScale: Float(view.drawableSize.height) * Self.particleWorldRadius
                        / (2 * tan(Self.fieldOfView / 2))
        )

        encoder.setRenderPipelineState(pipeline)
        encoder.setVertexBuffer(particleBuffer, offset: 0, index: 0)
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 1)
        encoder.setVertexBuffer(bandBuffer, offset: 0, index: 2)
        encoder.drawPrimitives(type: .point, vertexStart: 0, vertexCount: Self.particleCount)
        encoder.endEncoding()

        commandBuffer.present(drawable)
        commandBuffer.commit()
    }

    private var stateIndex: Int {
        switch state {
        case .idle: return 0
        case .listening: return 1
        case .thinking: return 2
        case .speaking: return 3
        }
    }

    private func viewProjectionMatrix() -> simd_float4x4 {
        let projection = Self.perspective(fovyRadians: Self.fieldOfView, aspect: aspect, near: 1, far: 500)
        let view = Self.translation(SIMD3<Float>(0, 0, -95))
        return projection * view
    }

    private static func perspective(fovyRadians: Float, aspect: Float, near: Float, far: Float) -> simd_float4x4 {
        let y = 1 / tan(fovyRadians * 0.5)
        let x = y / max(aspect, 0.0001)
        let z = far / (near - far)
        return simd_float4x4(columns: (
            SIMD4<Float>(x, 0, 0, 0),
            SIMD4<Float>(0, y, 0, 0),
            SIMD4<Float>(0, 0, z, -1),
            SIMD4<Float>(0, 0, z * near, 0)
        ))
    }

    private static func translation(_ offset: SIMD3<Float>) -> simd_float4x4 {
        var matrix = matrix_identity_float4x4
        matrix.columns.3 = SIMD4<Float>(offset.x, offset.y, offset.z, 1)
        return matrix
    }
}
