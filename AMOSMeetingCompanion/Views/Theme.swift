import SwiftUI

enum AmosTheme {
    static let background = Color(red: 0.025, green: 0.045, blue: 0.045)
    static let surface = Color(red: 0.065, green: 0.09, blue: 0.085)
    static let mint = Color(red: 0.65, green: 0.94, blue: 0.78)
    static let secondary = Color(red: 0.51, green: 0.59, blue: 0.55)
    static let orange = Color(red: 0.95, green: 0.70, blue: 0.44)
}

struct AmosBackdrop: View {
    var body: some View {
        ZStack {
            AmosTheme.background
            RadialGradient(colors: [AmosTheme.mint.opacity(0.055), .clear],
                           center: .init(x: 0.5, y: 0.38), startRadius: 10, endRadius: 360)
        }.ignoresSafeArea()
    }
}

struct AmosWordmark: View {
    var body: some View {
        HStack(spacing: 9) {
            Image("AmosMark").resizable().scaledToFit().frame(width: 28, height: 28)
            Text("AMOS").font(.system(size: 17, weight: .semibold, design: .monospaced)).tracking(4)
        }.foregroundStyle(.white.opacity(0.9)).accessibilityElement(children: .combine)
    }
}

struct MintButtonStyle: ButtonStyle {
    var quiet = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 17, weight: .semibold))
            .frame(maxWidth: .infinity).frame(minHeight: 58)
            .foregroundStyle(quiet ? .white.opacity(0.85) : AmosTheme.background)
            .background(quiet ? AmosTheme.surface : AmosTheme.mint,
                        in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20).stroke(.white.opacity(quiet ? 0.07 : 0), lineWidth: 1))
            .opacity(configuration.isPressed ? 0.7 : 1)
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
    }
}

/// Live local input/output levels animate the orb; no audio is retained.
struct SessionOrb: View {
    let word: String
    var level: Double = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    private var color: Color { word == "Paused" ? AmosTheme.orange : AmosTheme.mint }
    private var active: Bool { ["Listening", "Hearing you", "Speaking", "Thinking", "Preparing", "Reconnecting"].contains(word) }
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30,
                                paused: reduceMotion || !active || scenePhase != .active)) { timeline in
            let time = reduceMotion ? 0 : timeline.date.timeIntervalSinceReferenceDate
            let breath = (sin(time * 1.7) + 1) / 2
            let amplitude = reduceMotion ? 0.12 : min(1, max(0, level))
            let engaged = word == "Hearing you" || word == "Speaking"
            ZStack {
                Circle().fill(RadialGradient(colors: [color.opacity(engaged ? 0.22 : 0.10), .clear],
                                            center: .center, startRadius: 12, endRadius: 145))
                    .frame(width: 290, height: 290)
                    .scaleEffect(1 + amplitude * 0.1)
                ForEach(0..<4) { ring in
                    Circle()
                        .trim(from: 0.02 + Double(ring) * 0.018, to: 0.91 - Double(ring) * 0.012)
                        .stroke(AngularGradient(colors: [color.opacity(0.04), color.opacity(engaged ? 0.95 : 0.55),
                                                          color.opacity(0.15), color.opacity(0.04)], center: .center),
                                style: StrokeStyle(lineWidth: ring == 1 ? 2 : 0.8, lineCap: .round))
                        .frame(width: CGFloat(172 + ring * 16), height: CGFloat(172 + ring * 16))
                        .rotationEffect(.degrees(Double(ring * 63) + (word == "Thinking" ? time * 40 : sin(time * 0.5) * 18)))
                        .scaleEffect(0.98 + breath * 0.025 + amplitude * 0.05)
                }
                if ["Listening", "Hearing you", "Speaking"].contains(word) {
                    Canvas { context, size in
                        for layer in 0..<3 {
                            var path = Path()
                            for step in 0...160 {
                                let x = Double(step) / 160
                                let envelope = pow(sin(x * .pi), 1.5)
                                let height = (4 + amplitude * 36) * envelope
                                let y = size.height / 2 + sin(x * .pi * 5 + time * (word == "Speaking" ? 8 : 4) + Double(layer) * 0.8) * height
                                let point = CGPoint(x: x * size.width, y: y)
                                if step == 0 { path.move(to: point) } else { path.addLine(to: point) }
                            }
                            context.stroke(path, with: .color(color.opacity(layer == 0 ? 0.95 : 0.27)),
                                           style: StrokeStyle(lineWidth: layer == 0 ? 2.5 : 1, lineCap: .round))
                        }
                    }.frame(width: 150, height: 100)
                } else {
                    Circle().fill(color.opacity(0.85)).frame(width: 7, height: 7)
                        .shadow(color: color.opacity(0.7), radius: 12)
                }
            }.frame(width: 290, height: 290)
        }.accessibilityHidden(true)
    }
}

struct SessionStatusView: View {
    let session: SessionState
    let prompt: String
    var level: Double = 0
    var body: some View {
        VStack(spacing: -4) {
            SessionOrb(word: session.word, level: level)
            Text(session.word)
                .font(.system(size: session.word == "Reconnecting" ? 40 : 53, weight: .medium))
                .tracking(-1.7).minimumScaleFactor(0.6).lineLimit(1)
                .foregroundStyle(session.capture == .paused ? AmosTheme.orange : .white.opacity(0.95))
                .padding(.horizontal, 22)
            Text(prompt)
                .font(.system(size: 15)).foregroundStyle(AmosTheme.secondary)
                .multilineTextAlignment(.center).padding(.horizontal, 28).padding(.top, 18)
        }
    }
}
