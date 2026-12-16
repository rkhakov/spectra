import SpectraCore
import SwiftUI

/// Settings as a glass card over the board, drawn with the game's own balls and colors.
struct SettingsPanel: View {
    @Bindable var audio: Audio
    @Bindable var model: GameModel
    @State private var confirmsReset = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text("SETTINGS")
                    .font(.system(size: 22, weight: .black, design: .rounded))
                    .tracking(5)
                    .foregroundStyle(spectral)
                Spacer()
                Button(action: model.toggleSettings) {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .bold))
                        .frame(width: 28, height: 28)
                        .background(.white.opacity(0.08), in: Circle())
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
            }

            Group {
                Caption("SOUND")
                Row(icon: "sparkles", title: "Sound effects", color: .yellow) {
                    BallToggle(isOn: $audio.effectsOn, color: .yellow)
                }
                BallSlider(value: $audio.effectsVolume, color: .yellow).disabled(!audio.effectsOn)
                Row(icon: "music.note", title: "Music", color: .violet) {
                    BallToggle(isOn: $audio.musicOn, color: .violet)
                }
                BallSlider(value: $audio.musicVolume, color: .violet).disabled(!audio.musicOn)
            }

            Group {
                Caption("GAMEPLAY").padding(.top, 4)
                #if os(macOS)
                // The preview follows the pointer, so it only exists where there is one.
                Row(icon: "point.topleft.down.to.point.bottomright.curvepath", title: "Path preview", color: .cyan) {
                    BallToggle(isOn: $model.showsPathPreview, color: .cyan)
                }
                #endif
                Row(icon: "trophy.fill", title: "Best \(model.best.formatted())", color: .red) {
                    Button(confirmsReset ? "Sure?" : "Reset") {
                        if confirmsReset {
                            model.resetBest()
                            confirmsReset = false
                        } else {
                            withAnimation(.snappy) { confirmsReset = true }
                        }
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 13, weight: .bold, design: .rounded))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(confirmsReset ? BallColor.red.swiftUI.opacity(0.8) : .white.opacity(0.08), in: Capsule())
                    .disabled(model.best == 0)
                    .opacity(model.best == 0 ? 0.4 : 1)
                }
            }
        }
        .padding(26)
        .frame(width: 340)
        .glassCard(cornerRadius: 28)
        .shadow(color: .black.opacity(0.45), radius: 30, y: 12)
        .task(id: confirmsReset) {
            guard confirmsReset else { return }
            try? await Task.sleep(for: .seconds(3))
            withAnimation(.snappy) { confirmsReset = false }
        }
    }

}

private struct Row<Control: View>: View {
    let icon: String
    let title: String
    let color: BallColor
    @ViewBuilder let control: Control

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(color.swiftUI)
                .frame(width: 30, height: 30)
                .background(color.swiftUI.opacity(0.16), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            Text(title).font(.system(size: 15, weight: .semibold, design: .rounded))
            Spacer()
            control
        }
    }
}

/// A small glossy ball, the same look as the pieces on the board.
struct GlossBall: View {
    let color: Color
    let size: CGFloat

    var body: some View {
        Circle()
            .fill(RadialGradient(colors: [color.mix(with: .white, by: 0.55), color, color.mix(with: .black, by: 0.6)],
                                 center: UnitPoint(x: 0.35, y: 0.3), startRadius: 0, endRadius: size * 0.75))
            .overlay(alignment: .topLeading) {
                Ellipse()
                    .fill(.white.opacity(0.85))
                    .frame(width: size * 0.32, height: size * 0.2)
                    .blur(radius: size * 0.04)
                    .offset(x: size * 0.2, y: size * 0.14)
            }
            .frame(width: size, height: size)
            .shadow(color: color.opacity(0.55), radius: size * 0.3)
            .shadow(color: .black.opacity(0.4), radius: 2, y: 2)
    }
}

private struct BallToggle: View {
    @Binding var isOn: Bool
    let color: BallColor

    var body: some View {
        Button {
            withAnimation(.spring(duration: 0.35, bounce: 0.45)) { isOn.toggle() }
        } label: {
            ZStack(alignment: isOn ? .trailing : .leading) {
                Capsule()
                    .fill(isOn ? color.swiftUI.opacity(0.35) : .white.opacity(0.08))
                    .overlay(Capsule().strokeBorder(isOn ? color.swiftUI.opacity(0.6) : .white.opacity(0.12)))
                GlossBall(color: isOn ? color.swiftUI : Color(white: 0.55), size: 22).padding(3)
            }
            .frame(width: 52, height: 28)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(.isToggle)
        .accessibilityValue(isOn ? "On" : "Off")
    }
}

private struct BallSlider: View {
    @Binding var value: Double
    let color: BallColor
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "speaker.fill").font(.system(size: 10)).foregroundStyle(.tertiary)
            GeometryReader { geo in
                let knob: CGFloat = 18
                let x = CGFloat(value) * (geo.size.width - knob)
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.08)).frame(height: 6)
                    Capsule()
                        .fill(LinearGradient(colors: [color.swiftUI.opacity(0.4), color.swiftUI], startPoint: .leading, endPoint: .trailing))
                        .frame(width: x + knob / 2, height: 6)
                    GlossBall(color: color.swiftUI, size: knob).offset(x: x)
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                    value = min(1, max(0, (g.location.x - knob / 2) / (geo.size.width - knob)))
                })
            }
            .frame(height: 22)
            Image(systemName: "speaker.wave.3.fill").font(.system(size: 10)).foregroundStyle(.tertiary)
        }
        .padding(.leading, 42)
        .opacity(isEnabled ? 1 : 0.35)
        .accessibilityRepresentation {
            Slider(value: $value, in: 0...1) { Text("Volume") }
        }
    }
}
