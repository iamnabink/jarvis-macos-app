import SwiftUI
import AppKit

/// The JARVIS mark — a HUD aperture, drawn from primitives so it reads at every
/// size the app needs it at.
///
/// One geometry, three renderings:
///   • `JarvisMark`        full colour, in-app (windows, onboarding, settings)
///   • `StatusIcon`        monochrome template, for the menu bar
///   • `Icon/icon.svg`     the same construction as vector, for `AppIcon.icns`
///
/// The proportions below are the master's, expressed as fractions of the box so
/// they hold at any size. Keep them in step with `Icon/icon.svg` — that file and
/// this one are the same drawing.
enum MarkGeometry {
    static let bezelDiameter: CGFloat  = 0.74   // outer ring, slate
    static let bezelStroke: CGFloat    = 1.0 / 128
    static let signalDiameter: CGFloat = 0.52   // amber ring
    static let signalStroke: CGFloat   = 2.0 / 128
    static let coreDiameter: CGFloat   = 0.30
    static let tickWidth: CGFloat      = 2.0 / 128
    static let tickTop: CGFloat        = 0.06
    static let tickHeight: CGFloat     = 0.11

    /// Below roughly 40px the bezel and the tick close up into noise, so the
    /// small rendering drops them and widens the signal ring to carry the shape.
    static let smallSignalDiameter: CGFloat = 0.56
    static let smallSignalStroke: CGFloat   = 1.0 / 32
}

enum MarkColor {
    static let bezel  = Color(red: 0.341, green: 0.396, blue: 0.455)  // #576574
    static let signal = Color(red: 0.886, green: 0.557, blue: 0.227)  // #e28e3a
    static let coreIn = Color(red: 1.000, green: 0.875, blue: 0.647)  // #ffdfa5
    static let coreOut = Color(red: 0.922, green: 0.486, blue: 0.200) // #eb7c33
    static let fieldWarm = Color(red: 0.141, green: 0.102, blue: 0.071) // #241a12
    static let fieldMid  = Color(red: 0.063, green: 0.067, blue: 0.078) // #101114
    static let fieldEdge = Color(red: 0.043, green: 0.047, blue: 0.055) // #0b0c0e
}

// MARK: - In-app mark

/// The full-colour mark. `field` draws the icon's dark background disc behind it;
/// turn it off to sit the aperture on whatever is already there.
struct JarvisMark: View {
    var size: CGFloat = 44
    var field = true
    /// 0…1, drives the core's glow. Wire it to the engine's amplitude and the
    /// mark breathes with JARVIS's voice.
    var energy: CGFloat = 0

    var body: some View {
        ZStack {
            if field {
                RoundedRectangle(cornerRadius: size * 0.225, style: .continuous)
                    .fill(
                        RadialGradient(
                            colors: [MarkColor.fieldWarm, MarkColor.fieldMid, MarkColor.fieldEdge],
                            center: UnitPoint(x: 0.5, y: 0.44),
                            startRadius: 0,
                            endRadius: size * 0.75
                        )
                    )
            }

            Circle()
                .strokeBorder(MarkColor.bezel, lineWidth: max(0.5, size * MarkGeometry.bezelStroke))
                .frame(width: size * MarkGeometry.bezelDiameter,
                       height: size * MarkGeometry.bezelDiameter)

            Circle()
                .strokeBorder(MarkColor.signal, lineWidth: max(0.75, size * MarkGeometry.signalStroke))
                .frame(width: size * MarkGeometry.signalDiameter,
                       height: size * MarkGeometry.signalDiameter)

            Circle()
                .fill(
                    RadialGradient(
                        colors: [MarkColor.coreIn, MarkColor.coreOut],
                        center: .center,
                        startRadius: 0,
                        endRadius: size * MarkGeometry.coreDiameter * 0.707
                    )
                )
                .frame(width: size * MarkGeometry.coreDiameter,
                       height: size * MarkGeometry.coreDiameter)
                .shadow(color: MarkColor.signal.opacity(0.35 + energy * 0.5),
                        radius: size * (0.05 + energy * 0.12))

            Rectangle()
                .fill(MarkColor.signal)
                .frame(width: max(1, size * MarkGeometry.tickWidth),
                       height: size * MarkGeometry.tickHeight)
                .offset(y: -size * (0.5 - MarkGeometry.tickTop - MarkGeometry.tickHeight / 2))
        }
        .frame(width: size, height: size)
    }
}

// MARK: - Menu bar

/// The status-bar glyph: the same aperture, reduced and drawn as a template so
/// AppKit tints it for a light or dark menu bar the way it does every other icon
/// up there.
///
/// It stays a status readout — each state gets its own treatment, so a glance at
/// the menu bar still says what JARVIS is doing:
///
///   idle       hollow ring          — awake, nothing happening
///   listening  ring + core          — the core lights up when you are heard
///   thinking   segmented ring       — broken into ticks, visibly working
///   speaking   ring + core + arcs   — radiating
enum StatusIcon {

    /// Menu bar icons are 18pt tall by convention; AppKit renders the handler at
    /// the screen's backing scale, so this stays crisp on Retina.
    private static let side: CGFloat = 18

    static func image(for state: JarvisState) -> NSImage {
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            draw(state: state, in: rect)
            return true
        }
        // The whole point: AppKit recolours a template to match the menu bar,
        // including the inverted look while the menu is open.
        image.isTemplate = true
        return image
    }

    private static func draw(state: JarvisState, in rect: NSRect) {
        let s = min(rect.width, rect.height)
        let centre = NSPoint(x: rect.midX, y: rect.midY)
        NSColor.black.setStroke()
        NSColor.black.setFill()

        let ringRadius = s * MarkGeometry.smallSignalDiameter / 2
        let ringWidth = s * MarkGeometry.smallSignalStroke * 1.4
        let ring = circle(at: centre, radius: ringRadius - ringWidth / 2)
        ring.lineWidth = ringWidth

        switch state {
        case .idle:
            // Hollow, and a touch dimmer — present without demanding attention.
            ring.stroke()

        case .listening:
            ring.stroke()
            core(at: centre, radius: s * MarkGeometry.coreDiameter / 2).fill()

        case .thinking:
            // A broken ring reads as "working" at 18pt where a spinner would not.
            ring.setLineDash([ringWidth * 2.2, ringWidth * 1.8], count: 2, phase: 0)
            ring.lineCapStyle = .butt
            ring.stroke()
            core(at: centre, radius: s * MarkGeometry.coreDiameter / 2 * 0.7).fill()

        case .speaking:
            ring.stroke()
            core(at: centre, radius: s * MarkGeometry.coreDiameter / 2).fill()
            // Two short arcs outside the ring — sound leaving the aperture.
            for side in [CGFloat(1), -1] {
                let arc = NSBezierPath()
                arc.appendArc(
                    withCenter: centre,
                    radius: s * 0.44,
                    startAngle: side > 0 ? -28 : 152,
                    endAngle: side > 0 ? 28 : 208
                )
                arc.lineWidth = ringWidth * 0.9
                arc.lineCapStyle = .round
                arc.stroke()
            }
        }
    }

    private static func circle(at centre: NSPoint, radius: CGFloat) -> NSBezierPath {
        NSBezierPath(ovalIn: NSRect(x: centre.x - radius, y: centre.y - radius,
                                    width: radius * 2, height: radius * 2))
    }

    private static func core(at centre: NSPoint, radius: CGFloat) -> NSBezierPath {
        circle(at: centre, radius: radius)
    }
}
