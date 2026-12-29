import MurmurCore
import SwiftUI

struct WaveformSettings: View {
    let model: AppModel
    @AppStorage(PillPlacement.Position.key) private var position = PillPlacement.Position.bottom
    @AppStorage(FlowPill.enabledKey) private var enabled = true
    @AppStorage(LevelMeter.sensitivityKey) private var sensitivity = 0.5
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        display
        SettingsGroup {
            Toggle("Show waveform while dictating", isOn: $enabled)
            Divider()
            LabeledContent("Position") {
                Picker("Position", selection: $position) {
                    Text("Bottom center").tag(PillPlacement.Position.bottom)
                    Text("Screen center").tag(PillPlacement.Position.center)
                    Text("Above text field").tag(PillPlacement.Position.field)
                }
                .labelsHidden()
            }
            .disabled(!enabled)
            Divider()
            LabeledContent("Sensitivity") {
                Slider(value: $sensitivity, in: 0...1) { Text("Sensitivity") } minimumValueLabel: {
                    Text("Low").font(.caption)
                } maximumValueLabel: {
                    Text("High").font(.caption)
                }
                .labelsHidden().frame(maxWidth: 235)
            }
            .disabled(!enabled)
        }
        HStack(spacing: 12) {
            Text(position == .field ? "Falls back to bottom center when the field is unavailable." : "The preview uses sample levels. Your microphone stays off.")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button("Preview on Screen") { model.dictation.pill.preview(position) }
                .disabled(!enabled || model.dictation.state != .idle || position == .field)
        }
    }

    private var display: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let height = proxy.size.height
            let fieldCenter = CGPoint(x: width * 0.66, y: height - 46)
            ZStack {
                LinearGradient(colors: [Color(red: 0.12, green: 0.28, blue: 0.32),
                                        Color(red: 0.28, green: 0.51, blue: 0.49)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                RoundedRectangle(cornerRadius: 10)
                    .fill(.white.opacity(0.14))
                    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.white.opacity(0.22)))
                    .frame(width: width * 0.76, height: height - 64)
                    .overlay(alignment: .topLeading) {
                        HStack(spacing: 4) {
                            ForEach(0..<3) { _ in Circle().fill(.white.opacity(0.5)).frame(width: 5) }
                        }
                        .frame(height: 6)
                        .padding(10)
                    }
                    .position(x: width / 2, y: height / 2 - 12)
                if position == .field {
                    RoundedRectangle(cornerRadius: 6).fill(.white.opacity(0.22))
                        .frame(width: width * 0.35, height: 22)
                        .overlay(alignment: .leading) { Rectangle().fill(.white).frame(width: 1, height: 12).padding(.leading, 9) }
                        .position(fieldCenter)
                }
                if enabled {
                    sample
                        .position(x: position == .field ? fieldCenter.x : width / 2,
                                  y: position == .field ? fieldCenter.y - 40 : position == .center ? height / 2 : height - 30)
                }
            }
            .clipShape(.rect(cornerRadius: 14))
            .animation(reduceMotion ? nil : .snappy(duration: 0.27), value: position)
        }
        .frame(height: 196)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Sample waveform position")
    }

    private var sample: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 24, paused: reduceMotion)) { context in
            let t = reduceMotion ? 0.0 : context.date.timeIntervalSinceReferenceDate
            let strength = 0.48 + sensitivity * 0.46
            let level = Float(strength * (0.83 + 0.17 * sin(t * 5)))
            WaveformBars(phase: .preview, level: level, time: t)
                .frame(width: 106, height: 40)
                .background(Color(white: 0.08), in: Capsule())
                .shadow(color: .black.opacity(0.28), radius: 5, y: 3)
        }
    }
}
