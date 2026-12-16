#if os(iOS)
import OpenClawKit
import SwiftUI

struct ChatModelPickerEffort: View {
    let viewModel: OpenClawChatViewModel
    @State private var preview = ChatEffortPreview()

    var body: some View {
        let options = self.viewModel.showsThinkingPicker ? self.viewModel.thinkingLevelOptions : []
        let selected = options.firstIndex {
            OpenClawChatViewModel.normalizedThinkingLevel($0.id) == OpenClawChatViewModel
                .normalizedThinkingLevel(self.viewModel.thinkingLevel)
        }
        let index = self.preview.index(in: options) ?? selected
        let level = index.map { options[$0].displayLabel } ?? self.viewModel.phoneEffortLevel
        let lock = self.viewModel.composerPhoneEffortLockReason
        VStack(spacing: 0) {
            if !options.isEmpty {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) {
                        self.speed.hidden()
                        Spacer(minLength: 0)
                        self.title(level)
                        Spacer(minLength: 0)
                        self.speed
                    }
                    HStack {
                        self.title(level)
                        Spacer(minLength: 4)
                        self.speed
                    }
                    VStack(spacing: 0) {
                        self.title(level)
                        self.speed
                    }
                }
                .frame(minHeight: 44)
                if options.count > 1 {
                    ChatModelLevelSlider(
                        count: options.count,
                        index: index,
                        level: level,
                        preview: { next in self.preview.levelID = next.map { options[$0].id } },
                        commit: { selection in
                            guard let next = self.preview.finish(selection, in: options) else { return }
                            self.commit(next, selected: selected, options: options)
                        })
                        .frame(height: 44)
                        .overlay {
                            HStack(spacing: 0) {
                                ForEach(options.indices, id: \.self) { stop in
                                    if stop > 0 { Spacer(minLength: 0) }
                                    Circle()
                                        .fill(stop < (index ?? 0) ? Color(uiColor: .lightText) : Color
                                            .primary.opacity(0.24))
                                        .frame(width: 3.5, height: 3.5)
                                        .opacity(stop == (index ?? 0) ? 0 : 1)
                                }
                            }
                            .padding(.horizontal, 16)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                        }
                        .sensoryFeedback(.selection, trigger: self.preview.levelID) { _, new in new != nil }
                        .disabled(lock != nil)
                }
            } else {
                self.speed.frame(maxWidth: .infinity, alignment: .trailing)
            }
            if let lock {
                Text(verbatim: lock)
                    .font(OpenClawChatTypography.settingsFootnote)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("chat-effort-bar-locked")
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 6)
        .onChange(of: options) { _, levels in self.preview.reconcile(with: levels) }
    }

    private func commit(_ index: Int, selected: Int?, options: [OpenClawChatThinkingLevelOption]) {
        guard index != selected || self.viewModel.thinkingOverrideIsInherited else { return }
        self.viewModel.selectThinkingLevel(options[index].id)
    }

    private func title(_ level: String) -> some View {
        Text(verbatim: level)
            .font(OpenClawChatTypography.body(size: 16, weight: .semibold, relativeTo: .callout))
            .accessibilityIdentifier("chat-effort-bar-level")
    }

    @ViewBuilder private var speed: some View {
        if self.viewModel.selectedModelSupportsFastMode {
            let selection = self.viewModel.composerSpeedSelection
            Menu {
                ChatEffortSpeedPicker(viewModel: self.viewModel, showsMenuIcons: true)
                    .pickerStyle(.inline)
                    .labelsHidden()
            } label: {
                HStack(spacing: 4) {
                    if let bolt = ChatSpeedBolt(rawValue: selection) {
                        bolt.image.resizable().scaledToFit().frame(width: 15, height: 15)
                    }
                    Text(verbatim: ChatEffortBar.speedLabel(selection))
                        .font(OpenClawChatTypography.body(size: 14, weight: .medium, relativeTo: .subheadline))
                    Image(systemName: "chevron.down").font(OpenClawChatTypography.composerChevronGlyph)
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 7)
                .background(.primary.opacity(0.065), in: Capsule())
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .menuOrder(.fixed)
            .buttonStyle(.plain)
            .disabled(self.viewModel.composerPhoneEffortLockReason != nil)
            .accessibilityLabel(Text("Speed"))
            .accessibilityValue(Text(verbatim: ChatEffortBar.speedLabel(selection)))
            .accessibilityIdentifier("chat-model-picker-speed")
        }
    }
}

private struct ChatModelLevelSlider: UIViewRepresentable {
    let count: Int
    let index: Int?
    let level: String
    let preview: (Int?) -> Void
    let commit: (ChatEffortPreview.Selection) -> Void

    func makeUIView(context _: Context) -> LevelSlider {
        let slider = LevelSlider()
        slider.minimumTrackTintColor = OpenClawIOSBrand.accent
        slider.accessibilityIdentifier = "chat-effort-bar-slider"
        slider.accessibilityLabel = String(localized: "Effort")
        slider.addTarget(slider, action: #selector(LevelSlider.changed), for: .valueChanged)
        slider.addTarget(slider, action: #selector(LevelSlider.released), for: [.touchUpInside, .touchUpOutside])
        slider.addTarget(slider, action: #selector(LevelSlider.cancelled), for: .touchCancel)
        return slider
    }

    func updateUIView(_ slider: LevelSlider, context: Context) {
        slider.control = self
        slider.isEnabled = context.environment.isEnabled
        if !slider.isTracking {
            slider.value = Float(self.index ?? 0) / Float(self.count - 1)
        }
    }

    final class LevelSlider: UISlider {
        var control: ChatModelLevelSlider?

        override var accessibilityValue: String? {
            get { self.control?.level }
            set { super.accessibilityValue = newValue }
        }

        override func trackRect(forBounds bounds: CGRect) -> CGRect {
            let rect = super.trackRect(forBounds: bounds)
            return CGRect(x: rect.minX, y: bounds.midY - 13.5, width: rect.width, height: 27)
        }

        @objc func changed() {
            guard let control else { return }
            let next = Int((self.value * Float(control.count - 1)).rounded())
            self.value = Float(next) / Float(control.count - 1)
            if self.isTracking { control.preview(next) } else { control.commit(.adjustment(next)) }
        }

        @objc func released() {
            self.control?.commit(.release)
        }

        override func accessibilityIncrement() {
            guard let control else { return }
            control.commit(.adjustment((control.index ?? 0) + 1))
        }

        override func accessibilityDecrement() {
            guard let control else { return }
            control.commit(.adjustment((control.index ?? 0) - 1))
        }

        @objc func cancelled() {
            self.control?.preview(nil)
        }
    }
}
#endif
