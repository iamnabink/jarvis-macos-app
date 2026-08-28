import SwiftUI
import MetalKit

/// SwiftUI wrapper around the Metal orb.
struct OrbView: NSViewRepresentable {
    var state: JarvisState
    var levels: [Float]

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> MTKView {
        let view = MTKView()
        view.device = MTLCreateSystemDefaultDevice()
        view.colorPixelFormat = .bgra8Unorm
        view.framebufferOnly = true
        view.isPaused = false
        view.enableSetNeedsDisplay = false
        view.preferredFramesPerSecond = 60
        // Transparent so the overlay window shows the desktop through the orb.
        view.layer?.isOpaque = false
        view.clearColor = MTLClearColorMake(0, 0, 0, 0)

        if let device = view.device, let renderer = OrbRenderer(device: device) {
            context.coordinator.renderer = renderer
            view.delegate = renderer
        } else {
            Log.orb.error("No Metal device — the orb cannot render")
        }
        return view
    }

    func updateNSView(_ view: MTKView, context: Context) {
        context.coordinator.renderer?.state = state
        context.coordinator.renderer?.update(levels: levels)
    }

    final class Coordinator {
        var renderer: OrbRenderer?
    }
}

/// The overlay's content: the orb, with the status line beneath it.
struct OrbOverlayView: View {
    @ObservedObject var engine: JarvisEngine

    var body: some View {
        ZStack {
            Color.clear
            OrbView(state: engine.state, levels: engine.levels)
                .ignoresSafeArea()

            VStack {
                Spacer()
                if !engine.statusText.isEmpty {
                    Text(engine.statusText)
                        .font(.system(size: 13, weight: .medium, design: .rounded))
                        .foregroundStyle(.white.opacity(0.55))
                        .shadow(color: .black.opacity(0.6), radius: 6)
                }
                if !engine.errorText.isEmpty {
                    Text(engine.errorText)
                        .font(.system(size: 12))
                        .foregroundStyle(.orange.opacity(0.9))
                        .shadow(color: .black.opacity(0.6), radius: 6)
                        .padding(.top, 4)
                }
            }
            .padding(.bottom, 70)
            .animation(.easeInOut(duration: 0.25), value: engine.statusText)
        }
    }
}
