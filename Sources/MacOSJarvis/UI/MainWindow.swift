import SwiftUI
import AppKit

/// The app's main window — the orb, full size, with the conversation under it.
///
/// The menu bar is still there and still does everything it did; this is the
/// front door. The orb overlay on the desktop is a *different* thing: that one
/// is click-through and lives above the wallpaper, this one you can actually
/// sit in front of and talk to.
struct MainWindowView: View {
    @ObservedObject var model: AppModel
    @ObservedObject private var engine: JarvisEngine

    init(model: AppModel) {
        self.model = model
        self.engine = model.engine
    }

    /// Loudest band, smoothed by the renderer already — enough to make the mark
    /// and the halo breathe with the voice.
    private var energy: CGFloat {
        CGFloat(engine.levels.max() ?? 0)
    }

    var body: some View {
        ZStack {
            field
            VStack(spacing: 0) {
                titleBar
                orbStage
                if !engine.transcript.isEmpty { transcript }
                controlBar
            }
        }
        .frame(minWidth: 620, minHeight: 520)
        .preferredColorScheme(.dark)
    }

    // MARK: Background

    /// The icon's field, at window scale. Near-black and flat: a wide warm
    /// gradient here reads as brown fog and washes the particles out, so the
    /// only warmth in the window is the halo directly behind the orb.
    private var field: some View {
        MarkColor.fieldEdge.ignoresSafeArea()
    }

    // MARK: Title bar

    private var titleBar: some View {
        HStack(spacing: 10) {
            JarvisMark(size: 22, field: false, energy: energy)
            Text("JARVIS")
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .tracking(2.6)
                .foregroundStyle(.white.opacity(0.82))

            statePill

            if engine.workMode.isActive {
                chip("WORK · \(engine.workMode.projectName)")
            }

            Spacer()
        }
        // Leaves room for the traffic lights — the title bar is hidden, not gone.
        .padding(.leading, 88)
        .padding(.trailing, 18)
        .frame(height: 52)
    }

    private var statePill: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(engine.isMuted ? Color.white.opacity(0.3) : MarkColor.signal)
                .frame(width: 5, height: 5)
            Text(displayState.uppercased())
                .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                .tracking(1.4)
                .foregroundStyle(.white.opacity(0.62))
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(Capsule().fill(.white.opacity(0.06)))
        .overlay(Capsule().strokeBorder(.white.opacity(0.09)))
        .animation(.easeInOut(duration: 0.2), value: engine.state)
    }

    private var displayState: String {
        if engine.isMuted { return "muted" }
        if !model.config.isConfigured { return "no api key" }
        if !model.permissions.essentialsGranted { return "needs mic" }
        return engine.state.label.isEmpty ? "listening" : engine.state.label
            .replacingOccurrences(of: "…", with: "")
    }

    private func chip(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 9.5, weight: .medium, design: .monospaced))
            .tracking(1.2)
            .foregroundStyle(MarkColor.signal.opacity(0.9))
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(Capsule().fill(MarkColor.signal.opacity(0.12)))
    }

    // MARK: Orb

    private var orbStage: some View {
        ZStack {
            OrbView(state: engine.state, levels: engine.levels)

            VStack {
                Spacer()
                if !engine.lastHeard.isEmpty && engine.state != .speaking {
                    Text(engine.lastHeard)
                        .font(.system(size: 15, weight: .regular, design: .rounded))
                        .foregroundStyle(.white.opacity(0.72))
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .padding(.horizontal, 60)
                        .transition(.opacity)
                }
                if !engine.errorText.isEmpty {
                    Text(engine.errorText)
                        .font(.system(size: 12))
                        .foregroundStyle(MarkColor.signal)
                        .padding(.top, 8)
                        .padding(.horizontal, 60)
                        .multilineTextAlignment(.center)
                }
            }
            .padding(.bottom, 18)
            .animation(.easeInOut(duration: 0.22), value: engine.lastHeard)
        }
        // The stage takes what is left after the fixed bars — so it must not
        // claim a minimum of its own. The halo goes in `.background`, which is
        // sized by the stage rather than sizing it: as a ZStack sibling its
        // fixed 520pt frame became the stage's minimum height, and 52 + 520 +
        // 190 + 54 overflows the window, pushing both bars off-screen.
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(halo)
        .clipped()
    }

    /// A glow under the particles so the orb still reads as lit when the
    /// spectrum is flat and almost nothing is being drawn.
    private var halo: some View {
        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height) * 0.92
            Circle()
                .fill(
                    RadialGradient(
                        colors: [MarkColor.signal.opacity(0.13 + energy * 0.20),
                                 MarkColor.coreOut.opacity(0.04 + energy * 0.06),
                                 .clear],
                        center: .center, startRadius: 0, endRadius: side * 0.5
                    )
                )
                .frame(width: side, height: side)
                .blur(radius: 44)
                .position(x: geo.size.width / 2, y: geo.size.height / 2)
                .animation(.easeOut(duration: 0.18), value: energy)
        }
    }

    // MARK: Transcript

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(engine.transcript) { turn in
                        row(turn).id(turn.id)
                    }
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 16)
            }
            .defaultScrollAnchor(.bottom)
            .frame(maxHeight: 170)
            .background(.white.opacity(0.025))
            .overlay(alignment: .top) {
                Rectangle().fill(.white.opacity(0.07)).frame(height: 1)
            }
            .onChange(of: engine.transcript.count) {
                guard let last = engine.transcript.last else { return }
                withAnimation(.easeOut(duration: 0.25)) {
                    proxy.scrollTo(last.id, anchor: .bottom)
                }
            }
        }
    }

    private func row(_ turn: JarvisEngine.Turn) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Text(turn.speaker == .user ? "YOU" : "JARVIS")
                .font(.system(size: 9, weight: .semibold, design: .monospaced))
                .tracking(1.2)
                .foregroundStyle(turn.speaker == .user
                                 ? .white.opacity(0.32)
                                 : MarkColor.signal.opacity(0.75))
                .frame(width: 52, alignment: .leading)
                .padding(.top, 2)

            Text(turn.text)
                .font(.system(size: 13.5, design: .rounded))
                .foregroundStyle(.white.opacity(turn.speaker == .user ? 0.62 : 0.9))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 0)
        }
    }

    // MARK: Controls

    private var controlBar: some View {
        HStack(spacing: 10) {
            control(engine.isMuted ? "mic.slash.fill" : "mic.fill",
                    label: engine.isMuted ? "Unmute" : "Mute",
                    on: !engine.isMuted) {
                engine.isMuted.toggle()
            }

            control("circle.hexagongrid.fill",
                    label: model.overlay.isVisible ? "Hide desktop orb" : "Show desktop orb",
                    on: model.overlay.isVisible) {
                model.toggleOverlay()
            }

            if !engine.transcript.isEmpty {
                control("arrow.counterclockwise", label: "Clear conversation", on: false) {
                    engine.clearConversation()
                }
            }

            Spacer()

            // Settings lives in the menu bar (and ⌘,) rather than here: a button
            // in this window has to reach the SwiftUI `Settings` scene through
            // the responder chain, which our own NSWindow is not part of.
            Text(model.config.isConfigured
                 ? "Settings in the menu bar"
                 : "Add your API keys in Settings to bring JARVIS online")
                .font(.system(size: 11))
                .foregroundStyle(model.config.isConfigured
                                 ? .white.opacity(0.28)
                                 : MarkColor.signal.opacity(0.85))
        }
        .padding(.horizontal, 18)
        .frame(height: 54)
        .background(.black.opacity(0.25))
        .overlay(alignment: .top) {
            Rectangle().fill(.white.opacity(0.07)).frame(height: 1)
        }
    }

    private func control(_ symbol: String, label: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12))
                .foregroundStyle(on ? MarkColor.signal : .white.opacity(0.5))
                .frame(width: 30, height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 7)
                        .fill(on ? MarkColor.signal.opacity(0.14) : .white.opacity(0.05))
                )
        }
        .buttonStyle(.plain)
        .help(label)
    }
}
