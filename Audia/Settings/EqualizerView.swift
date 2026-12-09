//
//  EqualizerView.swift
//  Audia
//
//  Created by Audia.
//

import AVFAudio
import SwiftUI

/// Minimal 10-band interactive equalizer with preset picker, smooth spline curve,
/// tone/preamp sliders, spatial sound, and per-output profiles.
struct EqualizerView: View {
    var isSheet: Bool = false

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject private var settings: SettingsStore
    @State private var dragIndex: Int?
    @State private var showSavePresetPrompt = false
    @State private var newPresetName = ""
    @State private var currentRoute: AudioOutputRoute = AudioOutputRoute.current()

    private var effectiveAccent: Color {
        settings.accentName == AccentPreset.all.first?.name ? AudiaTheme.primary : settings.accentColor
    }

    private var isFlat: Bool {
        settings.equalizerPresetID == "flat"
            && abs(settings.equalizerPreampDb) < 0.05
            && settings.spatialAudioMode == .off
            && settings.equalizerGains.allSatisfy { abs($0) < 0.05 }
    }

    private var currentPresetTitle: String {
        if let builtIn = EqualizerPresets.all.first(where: { $0.id == settings.equalizerPresetID }) {
            return builtIn.name
        }
        if let custom = settings.equalizerCustomPresets.first(where: { $0.id == settings.equalizerPresetID }) {
            return custom.name
        }
        return "Custom"
    }

    private var selectedCustomPreset: EqualizerPreset? {
        settings.equalizerCustomPresets.first(where: { $0.id == settings.equalizerPresetID })
    }

    private var customTopBar: some View {
        HStack(spacing: 10) {
            Button(action: {
                Haptics.light()
                dismiss()
            }) {
                Image(systemName: "chevron.left")
                    .font(.satoshi(size: 16, weight: .semibold))
                    .foregroundStyle(AudiaTheme.textPrimary)
                    .frame(width: 40, height: 40)
                    .contentShape(Circle())
                    .audiaGlassCircle()
            }
            .buttonStyle(BouncyScaleButtonStyle(scale: 0.9))
            .accessibilityLabel("Back")

            Text("Equalizer")
                .font(.satoshi(size: 20, weight: .bold))
                .foregroundStyle(AudiaTheme.textPrimary)
                .lineLimit(1)
                .padding(.horizontal, 16)
                .frame(height: 40)
                .audiaGlassCapsule(isInteractive: false)

            Spacer()

            Button {
                Haptics.light()
                settings.resetEqualizer()
                PlayerController.shared.applyPlaybackSettings()
            } label: {
                Image(systemName: "arrow.counterclockwise")
                    .font(.satoshi(size: 15, weight: .semibold))
                    .foregroundStyle(isFlat ? AudiaTheme.textMuted : AudiaTheme.textPrimary)
                    .frame(width: 40, height: 40)
                    .contentShape(Circle())
                    .audiaGlassCircle()
            }
            .buttonStyle(BouncyScaleButtonStyle(scale: 0.9))
            .disabled(isFlat)
            .accessibilityLabel("Reset Equalizer")
        }
        .padding(.horizontal, 16)
        .padding(.top, isSheet ? 14 : 8)
        .padding(.bottom, 6)
        .background(alignment: .top) {
            if !isSheet {
                AudiaTopFadeScrim()
            }
        }
    }

    var body: some View {
        ZStack(alignment: .top) {
            VStack(spacing: 12) {
                presetRow
                    .padding(.horizontal, 16)

                equalizerCard
                    .padding(.horizontal, 16)

                ScrollView(showsIndicators: false) {
                    controlsSection
                        .padding(.horizontal, 16)
                        .padding(.bottom, isSheet ? 18 : 0)
                        .modifier(ConditionalBottomClearance(enabled: !isSheet))
                }
            }
            .padding(.top, isSheet ? 64 : 58)

            customTopBar
        }
        .background {
            if !isSheet {
                AudiaTheme.background.ignoresSafeArea()
            } else {
                Color.clear
            }
        }
        .audiaNavigationClearBackground()
        .toolbar(.hidden, for: .navigationBar)
        .textPrompt(
            "Save Custom Preset",
            isPresented: $showSavePresetPrompt,
            placeholder: "Preset name (e.g. AirPods)",
            text: $newPresetName,
            okTitle: "Save"
        ) {
            settings.saveCustomEqualizerPreset(name: newPresetName)
            newPresetName = ""
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)) { _ in
            currentRoute = AudioOutputRoute.current()
        }
    }

    // MARK: - Preset Picker

    private var presetRow: some View {
        HStack(spacing: 10) {
            Menu {
                Section("Built-in") {
                    ForEach(EqualizerPresets.all, id: \.id) { preset in
                        Button {
                            selectPreset(preset)
                        } label: {
                            if settings.equalizerPresetID == preset.id {
                                Label(LocalizedStringKey(preset.name), systemImage: "checkmark")
                            } else {
                                Text(LocalizedStringKey(preset.name))
                            }
                        }
                    }
                }

                if !settings.equalizerCustomPresets.isEmpty {
                    Section("Custom") {
                        ForEach(settings.equalizerCustomPresets, id: \.id) { preset in
                            Button {
                                selectPreset(preset)
                            } label: {
                                if settings.equalizerPresetID == preset.id {
                                    Label(preset.name, systemImage: "checkmark")
                                } else {
                                    Text(preset.name)
                                }
                            }
                        }
                    }
                }

                Divider()

                Button {
                    Haptics.light()
                    newPresetName = ""
                    showSavePresetPrompt = true
                } label: {
                    Label("Save Current Curve…", systemImage: "plus.circle")
                }

                if let custom = selectedCustomPreset {
                    Button(role: .destructive) {
                        Haptics.light()
                        settings.deleteCustomEqualizerPreset(id: custom.id)
                    } label: {
                        Label("Delete \"\(custom.name)\"", systemImage: "trash")
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "slider.horizontal.3")
                        .font(.satoshi(size: 14, weight: .semibold))
                        .foregroundStyle(effectiveAccent)
                    Text(LocalizedStringKey(currentPresetTitle))
                        .font(.satoshi(size: 15, weight: .semibold))
                        .foregroundStyle(AudiaTheme.textPrimary)
                        .lineLimit(1)
                    Spacer()
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(AudiaTheme.textSecondary)
                }
                .padding(.horizontal, 14)
                .frame(height: 42)
                .contentShape(Capsule())
                .audiaGlassCapsule()
            }

            if settings.equalizerPresetID == "custom" {
                Button {
                    Haptics.light()
                    newPresetName = ""
                    showSavePresetPrompt = true
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "plus")
                            .font(.satoshi(size: 13, weight: .bold))
                        Text("Save")
                            .font(.satoshi(size: 13.5, weight: .semibold))
                    }
                    .foregroundStyle(AudiaTheme.textPrimary)
                    .padding(.horizontal, 14)
                    .frame(height: 42)
                    .contentShape(Capsule())
                    .audiaGlassCapsule()
                }
                .buttonStyle(BouncyScaleButtonStyle(scale: 0.94))
            } else if let custom = selectedCustomPreset {
                Button {
                    Haptics.light()
                    settings.deleteCustomEqualizerPreset(id: custom.id)
                } label: {
                    Image(systemName: "trash")
                        .font(.satoshi(size: 14, weight: .semibold))
                        .foregroundStyle(.red)
                        .frame(width: 42, height: 42)
                        .contentShape(Circle())
                        .audiaGlassCircle()
                }
                .buttonStyle(BouncyScaleButtonStyle(scale: 0.9))
                .accessibilityLabel("Delete custom preset")
            }
        }
    }

    private func selectPreset(_ preset: EqualizerPreset) {
        Haptics.selection()
        withAnimation(.spring(response: 0.3, dampingFraction: 0.84)) {
            settings.equalizerGains = preset.gains
            settings.equalizerPresetID = preset.id
            if !settings.equalizerEnabled && preset.id != "flat" {
                settings.equalizerEnabled = true
            }
        }
        settings.saveCurrentEqualizerProfileIfNeeded()
        PlayerController.shared.applyPlaybackSettings()
    }

    // MARK: - Equalizer Card

    private var equalizerCard: some View {
        VStack(spacing: 10) {
            HStack {
                Text(LocalizedStringKey(settings.equalizerEnabled ? "Equalizer On" : "Equalizer Off"))
                    .font(.satoshi(size: 15, weight: .semibold))
                    .foregroundStyle(AudiaTheme.textPrimary)
                Spacer()
                Toggle("", isOn: $settings.equalizerEnabled)
                    .labelsHidden()
                    .toggleStyle(.amoled)
            }

            EqualizerGraph(
                gains: $settings.equalizerGains,
                accentColor: effectiveAccent,
                isEnabled: settings.equalizerEnabled,
                activeDrag: $dragIndex
            )
            .frame(height: isSheet ? 148 : 168)
            .opacity(settings.equalizerEnabled ? 1.0 : 0.42)
            .animation(.easeInOut(duration: 0.2), value: settings.equalizerEnabled)

            HStack(spacing: 0) {
                ForEach(Array(equalizerFrequencyLabels.enumerated()), id: \.offset) { index, label in
                    Text(label)
                        .font(.satoshi(size: 10.5, weight: dragIndex == index ? .bold : .medium))
                        .foregroundStyle(dragIndex == index ? effectiveAccent : AudiaTheme.textSecondary)
                        .frame(maxWidth: .infinity)
                }
            }
            .padding(.horizontal, 4)

            HStack {
                Text("-12 dB")
                Spacer()
                Text("0 dB")
                Spacer()
                Text("+12 dB")
            }
            .font(.satoshi(size: 10.5, weight: .medium))
            .foregroundStyle(AudiaTheme.textMuted)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background {
            cardBackground(cornerRadius: 18)
        }
        .onChange(of: settings.equalizerEnabled) { _ in
            Haptics.light()
            PlayerController.shared.applyPlaybackSettings()
        }
    }

    // MARK: - Controls

    private var controlsSection: some View {
        VStack(spacing: 12) {
            // Bass, Treble & Volume Boost
            VStack(spacing: 12) {
                minimalSliderRow(
                    title: "Bass",
                    value: bassBinding(),
                    range: -12...12,
                    step: 1,
                    format: { abs($0) < 0.25 ? "0 dB" : String(format: "%+.0f dB", $0) }
                )

                Divider().opacity(0.45)

                minimalSliderRow(
                    title: "Treble",
                    value: trebleBinding(),
                    range: -12...12,
                    step: 1,
                    format: { abs($0) < 0.25 ? "0 dB" : String(format: "%+.0f dB", $0) }
                )

                Divider().opacity(0.45)

                minimalSliderRow(
                    title: "Volume Boost",
                    value: $settings.equalizerPreampDb,
                    range: -12...12,
                    step: 0.5,
                    format: { abs($0) < 0.05 ? "0 dB" : String(format: "%+.1f dB", $0) }
                )
                .onChange(of: settings.equalizerPreampDb) { newVal in
                    if abs(newVal) < 0.05 {
                        Haptics.light()
                    } else {
                        Haptics.selection()
                    }
                    if !settings.equalizerEnabled && abs(newVal) > 0.05 {
                        settings.equalizerEnabled = true
                    }
                    settings.saveCurrentEqualizerProfileIfNeeded()
                    PlayerController.shared.applyPlaybackSettings()
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background {
                cardBackground(cornerRadius: 18)
            }

            // Spatial Sound & Auto-Switch
            VStack(spacing: 0) {
                HStack {
                    Text("Spatial Sound")
                        .font(.satoshi(size: 15, weight: .semibold))
                        .foregroundStyle(AudiaTheme.textPrimary)

                    Spacer()

                    Menu {
                        ForEach(SpatialAudioMode.allCases) { mode in
                            Button {
                                Haptics.selection()
                                settings.spatialAudioMode = mode
                                settings.saveCurrentEqualizerProfileIfNeeded()
                                PlayerController.shared.applyPlaybackSettings()
                            } label: {
                                if settings.spatialAudioMode == mode {
                                    Label(mode.displayName, systemImage: "checkmark")
                                } else {
                                    Text(mode.displayName)
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Text(settings.spatialAudioMode.displayName)
                                .font(.satoshi(size: 14, weight: .semibold))
                                .foregroundStyle(settings.spatialAudioMode == .off ? AudiaTheme.textSecondary : effectiveAccent)
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(AudiaTheme.textSecondary)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)

                Divider()
                    .opacity(0.45)
                    .padding(.horizontal, 14)

                HStack {
                    Text("Auto-Switch by Device")
                        .font(.satoshi(size: 15, weight: .semibold))
                        .foregroundStyle(AudiaTheme.textPrimary)
                        .lineLimit(1)

                    Spacer()

                    Toggle("", isOn: $settings.equalizerPerOutputEnabled)
                        .labelsHidden()
                        .toggleStyle(.amoled)
                        .onChange(of: settings.equalizerPerOutputEnabled) { enabled in
                            Haptics.light()
                            if enabled {
                                settings.saveCurrentEqualizerProfileIfNeeded(for: currentRoute)
                            }
                        }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
            .background {
                cardBackground(cornerRadius: 18)
            }
        }
    }

    private func minimalSliderRow(
        title: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double,
        format: (Double) -> String
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                    .font(.satoshi(size: 14.5, weight: .semibold))
                    .foregroundStyle(AudiaTheme.textPrimary)
                Spacer()
                let isActive = abs(value.wrappedValue) >= 0.05
                Text(format(value.wrappedValue))
                    .font(.satoshi(size: 13, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(isActive ? effectiveAccent : AudiaTheme.textSecondary)
            }

            Slider(value: value, in: range, step: step)
                .tint(effectiveAccent)
        }
    }

    private func bassBinding() -> Binding<Double> {
        Binding(
            get: {
                guard settings.equalizerGains.indices.contains(0) else { return 0 }
                return settings.equalizerGains[0]
            },
            set: { newValue in
                var gains = settings.equalizerGains
                guard gains.count >= 4 else { return }
                let clamped = min(equalizerMaxGain, max(equalizerMinGain, newValue)).rounded()
                guard gains[0] != clamped else { return }
                if clamped == 0 {
                    Haptics.light()
                } else {
                    Haptics.selection()
                }
                gains[0] = clamped
                gains[1] = (clamped * 0.75).rounded()
                gains[2] = (clamped * 0.25).rounded()
                applyMacroBands(gains)
            }
        )
    }

    private func trebleBinding() -> Binding<Double> {
        Binding(
            get: {
                guard settings.equalizerGains.indices.contains(9) else { return 0 }
                return settings.equalizerGains[9]
            },
            set: { newValue in
                var gains = settings.equalizerGains
                guard gains.count >= 10 else { return }
                let clamped = min(equalizerMaxGain, max(equalizerMinGain, newValue)).rounded()
                guard gains[9] != clamped else { return }
                if clamped == 0 {
                    Haptics.light()
                } else {
                    Haptics.selection()
                }
                gains[6] = (clamped * 0.25).rounded()
                gains[7] = (clamped * 0.60).rounded()
                gains[8] = (clamped * 0.85).rounded()
                gains[9] = clamped
                applyMacroBands(gains)
            }
        )
    }

    private func applyMacroBands(_ gains: [Double]) {
        settings.equalizerGains = gains
        if !settings.equalizerEnabled {
            settings.equalizerEnabled = true
        }
        settings.equalizerPresetID = "custom"
        settings.saveCurrentEqualizerProfileIfNeeded()
        PlayerController.shared.applyPlaybackSettings()
    }

    // MARK: - Styling Helpers

    @ViewBuilder
    private func cardBackground(cornerRadius: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if isSheet {
            shape
                .fill(colorScheme == .dark ? Color.white.opacity(0.06) : Color.black.opacity(0.04))
                .overlay(
                    shape.stroke(
                        colorScheme == .dark ? Color.white.opacity(0.10) : Color.black.opacity(0.07),
                        lineWidth: 0.8
                    )
                )
        } else {
            shape
                .fill(Color.clear)
                .audiaGlassCard(cornerRadius: cornerRadius)
        }
    }
}

private struct ConditionalBottomClearance: ViewModifier {
    let enabled: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled {
            content.appBottomClearance()
        } else {
            content
        }
    }
}

/// Minimal smooth-spline interactive band graph with live floating dB tooltip.
private struct EqualizerGraph: View {
    @Binding var gains: [Double]
    let accentColor: Color
    let isEnabled: Bool
    @Binding var activeDrag: Int?

    @Environment(\.colorScheme) private var colorScheme

    private let horizontalInset: CGFloat = 14
    private let verticalInset: CGFloat = 18

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let drawWidth = max(1, size.width - horizontalInset * 2)
            let drawHeight = max(1, size.height - verticalInset * 2)
            let zeroY = verticalInset + drawHeight * 0.5
            let points = gains.enumerated().map { index, gain -> CGPoint in
                let x = horizontalInset + drawWidth * CGFloat(index) / CGFloat(max(1, gains.count - 1))
                let normalized = (gain - equalizerMinGain) / (equalizerMaxGain - equalizerMinGain)
                let y = verticalInset + drawHeight * CGFloat(1 - normalized)
                return CGPoint(x: x, y: y)
            }

            ZStack {
                graphGrid(size: size, drawWidth: drawWidth, drawHeight: drawHeight, zeroY: zeroY)

                if points.count >= 2 {
                    let minY = verticalInset
                    let maxY = verticalInset + drawHeight
                    zeroAnchoredFillPath(points, minY: minY, maxY: maxY, zeroY: zeroY)
                        .fill(
                            LinearGradient(
                                stops: [
                                    .init(color: accentColor.opacity(0.20), location: 0.0),
                                    .init(color: accentColor.opacity(0.03), location: 0.5),
                                    .init(color: accentColor.opacity(0.16), location: 1.0)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )

                    splinePath(points, minY: minY, maxY: maxY)
                        .stroke(
                            accentColor.opacity(isEnabled ? 0.92 : 0.60),
                            style: StrokeStyle(lineWidth: 2.4, lineCap: .round, lineJoin: .round)
                        )
                }

                ForEach(Array(points.enumerated()), id: \.offset) { index, point in
                    let isActive = activeDrag == index
                    Circle()
                        .fill(colorScheme == .dark ? Color(white: 0.14) : .white)
                        .frame(width: isActive ? 17 : 13, height: isActive ? 17 : 13)
                        .overlay(Circle().stroke(accentColor, lineWidth: isActive ? 3 : 2))
                        .shadow(color: .black.opacity(0.18), radius: isActive ? 4 : 2, y: 1)
                        .position(point)
                        .animation(.spring(response: 0.2, dampingFraction: 0.72), value: isActive)
                }

                if let dragIdx = activeDrag,
                   points.indices.contains(dragIdx),
                   gains.indices.contains(dragIdx),
                   equalizerFrequencyLabels.indices.contains(dragIdx) {
                    let pt = points[dragIdx]
                    let g = Int(gains[dragIdx].rounded())
                    let freq = equalizerFrequencyLabels[dragIdx]
                    let clampedX = min(max(pt.x, 48), size.width - 48)
                    let tooltipY = pt.y > 42 ? pt.y - 26 : pt.y + 26

                    Text("\(g > 0 ? "+" : "")\(g) dB · \(freq) Hz")
                        .font(.satoshi(size: 11, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(AudiaTheme.textPrimary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .audiaGlassCapsule(isInteractive: false)
                        .position(x: clampedX, y: tooltipY)
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let index = bandIndex(for: value.location, drawWidth: drawWidth)
                        let gain = gain(for: value.location, drawHeight: drawHeight)
                        activeDrag = index
                        setGain(gain, at: index)
                    }
                    .onEnded { _ in
                        activeDrag = nil
                    }
            )
        }
    }

    // MARK: - Drawing helpers

    private func graphGrid(size: CGSize, drawWidth: CGFloat, drawHeight: CGFloat, zeroY: CGFloat) -> some View {
        Canvas { context, _ in
            for i in 0..<max(1, gains.count) {
                let x = horizontalInset + drawWidth * CGFloat(i) / CGFloat(max(1, gains.count - 1))
                var v = Path()
                v.move(to: CGPoint(x: x, y: verticalInset))
                v.addLine(to: CGPoint(x: x, y: verticalInset + drawHeight))
                context.stroke(v, with: .color(.secondary.opacity(0.08)), lineWidth: 1)
            }

            var zeroLine = Path()
            zeroLine.move(to: CGPoint(x: horizontalInset, y: zeroY))
            zeroLine.addLine(to: CGPoint(x: horizontalInset + drawWidth, y: zeroY))
            context.stroke(
                zeroLine,
                with: .color(.secondary.opacity(0.28)),
                style: StrokeStyle(lineWidth: 1, dash: [4, 4])
            )
        }
        .allowsHitTesting(false)
    }

    private func splinePath(_ points: [CGPoint], minY: CGFloat, maxY: CGFloat) -> Path {
        var path = Path()
        guard points.count >= 2 else { return path }
        path.move(to: points[0])

        for i in 0..<(points.count - 1) {
            let p0 = i > 0 ? points[i - 1] : points[i]
            let p1 = points[i]
            let p2 = points[i + 1]
            let p3 = i + 2 < points.count ? points[i + 2] : points[i + 1]

            let cp1 = CGPoint(
                x: p1.x + (p2.x - p0.x) / 6.0,
                y: min(maxY, max(minY, p1.y + (p2.y - p0.y) / 6.0))
            )
            let cp2 = CGPoint(
                x: p2.x - (p3.x - p1.x) / 6.0,
                y: min(maxY, max(minY, p2.y - (p3.y - p1.y) / 6.0))
            )
            path.addCurve(to: p2, control1: cp1, control2: cp2)
        }
        return path
    }

    private func zeroAnchoredFillPath(_ points: [CGPoint], minY: CGFloat, maxY: CGFloat, zeroY: CGFloat) -> Path {
        var path = splinePath(points, minY: minY, maxY: maxY)
        if let last = points.last, let first = points.first {
            path.addLine(to: CGPoint(x: last.x, y: zeroY))
            path.addLine(to: CGPoint(x: first.x, y: zeroY))
            path.closeSubpath()
        }
        return path
    }

    // MARK: - Hit testing

    private func bandIndex(for location: CGPoint, drawWidth: CGFloat) -> Int {
        let x = max(0, min(1, (location.x - horizontalInset) / drawWidth))
        let raw = x * CGFloat(gains.count - 1)
        return min(max(0, Int(raw.rounded())), gains.count - 1)
    }

    private func gain(for location: CGPoint, drawHeight: CGFloat) -> Double {
        let y = max(0, min(1, (location.y - verticalInset) / drawHeight))
        let gain = equalizerMinGain + (1 - Double(y)) * (equalizerMaxGain - equalizerMinGain)
        return min(equalizerMaxGain, max(equalizerMinGain, gain.rounded()))
    }

    private func setGain(_ gain: Double, at index: Int) {
        guard gains.indices.contains(index), gains[index] != gain else { return }
        if gain == 0 {
            Haptics.light()
        } else {
            Haptics.selection()
        }
        gains[index] = gain
        let settings = SettingsStore.shared
        if !settings.equalizerEnabled {
            settings.equalizerEnabled = true
        }
        settings.equalizerPresetID = "custom"
        settings.saveCurrentEqualizerProfileIfNeeded()
        PlayerController.shared.applyPlaybackSettings()
    }
}
