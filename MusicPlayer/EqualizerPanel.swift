import SwiftUI

struct EqualizerPanel: View {
    @Bindable var playback: Playback
    let close: () -> Void
    @State private var presetName = ""
    @State private var enteringName = false
    @FocusState private var nameFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var selectedPresetName: String {
        (Playback.builtInPresets + playback.presets).first {
            $0.gains == playback.gains && $0.preamp == playback.preamp
        }?.name ?? "Вручную"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(alignment: .firstTextBaseline) {
                Text("Эквалайзер").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                Toggle("Эквалайзер", isOn: $playback.equalizerEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .help("Включить или выключить эквалайзер")
            }

            HStack(spacing: 13) {
                VStack(spacing: 8) {
                    EqualizerRail(value: $playback.preamp, title: "Предусиление")
                    Text("Предус.").font(.caption2).foregroundStyle(.secondary)
                }
                .frame(width: 43)
                Divider().frame(height: 145).padding(.bottom, 16)
                VStack(spacing: 8) {
                    VStack {
                        Text("+12")
                        Spacer()
                        Text("0")
                        Spacer()
                        Text("−12")
                    }
                    .frame(height: 128)
                    .padding(.vertical, 8)
                    .font(.caption2.monospacedDigit())
                    Text("дБ").font(.caption2)
                }
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
                HStack(spacing: 5) {
                    ForEach(Playback.frequencies.indices, id: \.self) { index in
                        let frequency = Playback.frequencies[index]
                        let label = frequency < 1000 ? String(Int(frequency)) : "\(Int(frequency) / 1000) к"
                        VStack(spacing: 8) {
                            EqualizerRail(value: $playback.gains[index], title: "\(Int(frequency)) Гц")
                            Text(label).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                                .fixedSize().accessibilityHidden(true)
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
                .zIndex(1)
            }
            .padding(.horizontal, 13).padding(.vertical, 14)
            .background(.primary.opacity(0.035), in: .rect(cornerRadius: 16))
            .disabled(!playback.equalizerEnabled)

            HStack(spacing: 10) {
                Menu {
                    Section("Готовые") {
                        ForEach(Playback.builtInPresets) { preset in
                            Button(preset.name) { apply(preset) }
                        }
                    }
                    if !playback.presets.isEmpty {
                        Section("Мои пресеты") {
                            ForEach(playback.presets) { preset in
                                Button(preset.name) { apply(preset) }
                            }
                            Menu("Удалить пресет") {
                                ForEach(playback.presets) { preset in
                                    Button(preset.name, role: .destructive) {
                                        playback.presets.removeAll { $0.id == preset.id }
                                    }
                                }
                            }
                        }
                    }
                } label: {
                    Text(selectedPresetName)
                        .contentTransition(.opacity)
                }
                .accessibilityLabel("Пресеты")
                Spacer()
                Button("Сохранить пресет…") {
                    setNameEditor(true)
                    presetName = ""
                    nameFocused = true
                }
                .disabled(enteringName)
            }

            if enteringName {
                HStack {
                    TextField("Название пресета", text: $presetName)
                        .focused($nameFocused)
                        .onSubmit(save)
                    Button("Отмена") { setNameEditor(false) }
                    Button("Сохранить", action: save)
                        .disabled(presetName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .transition(reduceMotion ? .opacity : .offset(y: -6).combined(with: .opacity))
            }
            Divider()
            HStack {
                Text(playback.equalizerEnabled ? "Настройки применяются сразу" : "Эквалайзер выключен")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Готово", action: close).keyboardShortcut(.defaultAction)
            }
        }
        .padding(23)
        .frame(width: 484)
        .animation(reduceMotion ? nil : PlayerMotion.feedback, value: playback.equalizerEnabled)
    }

    private func save() {
        guard !presetName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        playback.savePreset(presetName)
        setNameEditor(false)
    }

    private func apply(_ preset: EqualizerPreset) {
        withAnimation(reduceMotion ? nil : PlayerMotion.selection) { playback.apply(preset) }
    }

    private func setNameEditor(_ visible: Bool) {
        withAnimation(reduceMotion ? nil : PlayerMotion.feedback) { enteringName = visible }
    }
}

private struct EqualizerRail: View {
    @Binding var value: Float
    let title: String
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focused: Bool
    @Namespace private var railSpace
    @GestureState private var dragging = false
    private let railHeight: CGFloat = 144
    private let inset: CGFloat = 8

    var body: some View {
        let travel = SliderTravel(length: railHeight, inset: inset)
        let thumb = travel.coordinate(at: Double((12 - value) / 24))
        let middle = railHeight / 2
        let thumbColor: Color = dragging || focused ? .accentColor : .primary.opacity(enabled ? 0.9 : 0.55)
        return GeometryReader { geometry in
            let center = geometry.size.width / 2
            ZStack {
                Capsule().fill(.primary.opacity(enabled ? 0.28 : 0.20))
                    .frame(width: 4, height: travel.span)
                    .position(x: center, y: middle)
                Capsule().fill(enabled ? Color.accentColor : .primary.opacity(0.35))
                    .frame(width: 4, height: abs(thumb - middle))
                    .position(x: center, y: (thumb + middle) / 2)
                Capsule().fill(thumbColor)
                    .frame(width: 16, height: 8)
                    .position(x: center, y: thumb)
                if dragging {
                    SliderReadout(label: "\(Int(value).formatted(.number.sign(strategy: .always()))) дБ")
                        .position(x: center, y: thumb < 25 ? thumb + 26 : thumb - 26)
                }
            }
            .frame(width: geometry.size.width, height: railHeight)
            .contentShape(.rect)
            .coordinateSpace(name: railSpace)
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named(railSpace))
                .updating($dragging) { _, state, _ in state = true }
                .onChanged { drag in
                    focused = true
                    let gain = Float((12 - 24 * travel.fraction(at: drag.location.y)).rounded())
                    if gain != value { value = gain }
                })
        }
        .frame(height: railHeight)
        .zIndex(dragging ? 1 : 0)
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onKeyPress(.upArrow) { adjust(1); return .handled }
        .onKeyPress(.downArrow) { adjust(-1); return .handled }
        .help("\(title): \(Int(value)) дБ")
        .accessibilityLabel(title)
        .accessibilityValue("\(Int(value)) дБ")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: adjust(1)
            case .decrement: adjust(-1)
            @unknown default: break
            }
        }
    }

    private func adjust(_ step: Float) {
        guard enabled else { return }
        withAnimation(reduceMotion ? nil : PlayerMotion.feedback) {
            value = min(12, max(-12, value + step))
        }
    }
}
