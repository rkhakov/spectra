import SpectraCore
import SwiftUI

extension BallColor {
    var swiftUI: Color { Color(red: Double(srgb.x), green: Double(srgb.y), blue: Double(srgb.z)) }
}

let spectral = LinearGradient(colors: BallColor.allCases.filter { $0 != .pearl }.map(\.swiftUI), startPoint: .leading, endPoint: .trailing)

extension View {
    /// Liquid Glass where the OS has it, a material elsewhere.
    @ViewBuilder func glassCard(cornerRadius: CGFloat = 18) -> some View {
        if #available(macOS 26.0, iOS 26.0, *) {
            glassEffect(.regular, in: .rect(cornerRadius: cornerRadius, style: .continuous))
        } else {
            background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).strokeBorder(.white.opacity(0.1)))
        }
    }
}

struct ContentView: View {
    let model: GameModel

    var body: some View {
        VStack(spacing: 18) {
            header
            Spacer(minLength: 0)
            BoardView(model: model)
            Spacer(minLength: 0)
            Text("\(tapVerb) a ball, then an empty cell.\nLine up five of a color.")
                .font(.callout)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .opacity(model.hasMoved ? 0 : 1)
                .animation(.easeOut, value: model.hasMoved)
        }
        .padding(.horizontal, horizontalPadding)
        .padding(.bottom, 18)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay {
            if model.showsSettings {
                ZStack {
                    Color.black.opacity(0.35)
                        .ignoresSafeArea()
                        .onTapGesture(perform: model.toggleSettings)
                        .transition(.opacity)
                    SettingsPanel(audio: model.audio, model: model)
                        .transition(.scale(scale: 0.9).combined(with: .opacity))
                }
            }
        }
        .background { Backdrop() }
        .preferredColorScheme(.dark)
        #if os(macOS)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) { controls }
        }
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        #endif
    }

    #if os(macOS)
    private let tapVerb = "Click"
    private let horizontalPadding: CGFloat = 24
    #else
    private let tapVerb = "Tap"
    private let horizontalPadding: CGFloat = 8
    #endif

    @ViewBuilder private var controls: some View {
        Button("Undo", systemImage: "arrow.uturn.backward", action: model.undo)
            .disabled(!model.canUndo)
            .help("Undo last move (⌘Z)")
        Button("New Game", systemImage: "arrow.clockwise", action: model.newGame)
            .help("New game (⌘N)")
        Button("Settings", systemImage: "gearshape", action: model.toggleSettings)
            .help("Settings (⌘,)")
    }

    private var header: some View {
        VStack(spacing: 14) {
            HStack(spacing: 10) {
                Text("SPECTRA")
                    .font(.system(size: 26, weight: .black, design: .rounded))
                    .tracking(6)
                    .foregroundStyle(spectral)
                    .fixedSize()
                Spacer(minLength: 8)
                #if os(iOS)
                controls.labelStyle(.iconOnly).buttonStyle(GlassCircleButtonStyle())
                #endif
            }
            HStack(alignment: .bottom, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Caption("NEXT")
                    MetalView(makeFrame: model.scene.previewFrame).frame(width: 96, height: 32)
                }
                Spacer(minLength: 8)
                Stat(title: "BEST", value: model.best, large: false)
                Stat(title: "SCORE", value: model.shownScore, large: true)
            }
        }
        .padding(.horizontal, 24 - horizontalPadding)
    }
}

private struct GlassCircleButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 16, weight: .semibold))
            .frame(width: 44, height: 44)
            .glassCard(cornerRadius: 22)
            .opacity(isEnabled ? 1 : 0.4)
            .scaleEffect(configuration.isPressed ? 0.9 : 1)
            .animation(.spring(duration: 0.25, bounce: 0.5), value: configuration.isPressed)
    }
}

private struct Stat: View {
    let title: String
    let value: Int
    let large: Bool

    var body: some View {
        VStack(alignment: .trailing, spacing: 0) {
            Caption(title)
            Text(value, format: .number)
                .font(.system(size: large ? 32 : 22, weight: .heavy, design: .rounded))
                .monospacedDigit()
                .contentTransition(.numericText(value: Double(value)))
                .foregroundStyle(large ? .primary : .secondary)
        }
        .frame(minWidth: large ? 96 : 64, alignment: .trailing)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .glassCard()
    }
}

struct Caption: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text)
            .font(.system(size: 10, weight: .bold, design: .rounded))
            .tracking(2)
            .foregroundStyle(.tertiary)
    }
}

struct BoardView: View {
    let model: GameModel

    var body: some View {
        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height)
            ZStack {
                MetalView(makeFrame: model.scene.boardFrame)
                ForEach(model.popups) { popup in
                    PopupLabel(popup: popup).position(point(popup.at, side))
                }
                if model.showsGameOver {
                    GameOverCard(model: model).transition(.scale(scale: 0.85).combined(with: .opacity))
                }
            }
            .frame(width: side, height: side)
            .contentShape(Rectangle())
            .onTapGesture { location in
                if let cell = cell(at: location, side) { model.tap(cell) }
            }
            .onContinuousHover { phase in
                if case .active(let location) = phase { model.hover(cell(at: location, side)) } else { model.hover(nil) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(.spring(duration: 0.5, bounce: 0.3), value: model.showsGameOver)
        }
        .aspectRatio(1, contentMode: .fit)
    }

    private func cell(at p: CGPoint, _ side: CGFloat) -> Cell? {
        let unit = side / CGFloat(BoardScene.extent)
        let col = Int(floor(p.x / unit - CGFloat(BoardScene.margin)))
        let row = Int(floor(p.y / unit - CGFloat(BoardScene.margin)))
        return (0..<Game.size).contains(col) && (0..<Game.size).contains(row) ? Cell(row: row, col: col) : nil
    }

    private func point(_ b: SIMD2<Float>, _ side: CGFloat) -> CGPoint {
        let unit = side / CGFloat(BoardScene.extent)
        return CGPoint(x: CGFloat(b.x + BoardScene.margin) * unit, y: CGFloat(b.y + BoardScene.margin) * unit)
    }
}

private struct PopupLabel: View {
    let popup: ScorePopup
    @State private var risen = false

    var body: some View {
        Text("+\(popup.points)")
            .font(.system(size: 30, weight: .black, design: .rounded))
            .foregroundStyle(.white)
            .shadow(color: popup.color.swiftUI, radius: 12)
            .shadow(color: popup.color.swiftUI.opacity(0.6), radius: 24)
            .scaleEffect(risen ? 1 : 0.4)
            .offset(y: risen ? -46 : 0)
            .opacity(risen ? 0 : 1)
            .onAppear {
                withAnimation(.spring(duration: 0.35, bounce: 0.5)) { risen = true }
            }
            .animation(.easeIn(duration: 1.0).delay(0.15), value: risen)
            .allowsHitTesting(false)
    }
}

private struct GameOverCard: View {
    let model: GameModel

    var body: some View {
        VStack(spacing: 12) {
            Text("GAME OVER")
                .font(.system(size: 22, weight: .black, design: .rounded))
                .tracking(5)
                .foregroundStyle(spectral)
            Text(model.shownScore, format: .number)
                .font(.system(size: 52, weight: .heavy, design: .rounded))
            if model.shownScore > 0 && model.shownScore == model.best {
                Caption("NEW BEST")
            }
            HStack(spacing: 10) {
                if model.canUndo {
                    Button("Undo", action: model.undo).controlSize(.large)
                }
                Button("Play Again", action: model.newGame)
                    .controlSize(.large)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.top, 4)
        }
        .padding(.horizontal, 36)
        .padding(.vertical, 28)
        .glassCard(cornerRadius: 28)
        .shadow(color: .black.opacity(0.4), radius: 30, y: 12)
    }
}

/// Slowly drifting dark mesh gradient behind everything, tinted with the ball colors.
private struct Backdrop: View {
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30)) { context in
            let t = Float(context.date.timeIntervalSinceReferenceDate)
            MeshGradient(
                width: 3, height: 3,
                points: [
                    [0, 0], [0.5 + 0.1 * sin(t * 0.13), 0], [1, 0],
                    [0, 0.5 + 0.1 * cos(t * 0.11)], [0.5 + 0.15 * sin(t * 0.21), 0.5 + 0.12 * cos(t * 0.17)], [1, 0.5 + 0.1 * sin(t * 0.09)],
                    [0, 1], [0.5 + 0.1 * cos(t * 0.15), 1], [1, 1],
                ],
                colors: [
                    Color(red: 0.10, green: 0.04, blue: 0.20), Color(red: 0.03, green: 0.03, blue: 0.08), Color(red: 0.14, green: 0.03, blue: 0.14),
                    Color(red: 0.02, green: 0.08, blue: 0.14), Color(red: 0.03, green: 0.02, blue: 0.07), Color(red: 0.04, green: 0.03, blue: 0.10),
                    Color(red: 0.01, green: 0.10, blue: 0.11), Color(red: 0.06, green: 0.03, blue: 0.14), Color(red: 0.12, green: 0.03, blue: 0.10),
                ]
            )
        }
        .ignoresSafeArea()
    }
}
