//
//  MusicSleepTimer.swift
//  Audia
//

import Combine
import Foundation
import SwiftUI

@MainActor
final class MusicSleepTimer: ObservableObject {
    static let shared = MusicSleepTimer()

    enum Option: Hashable, Identifiable, CaseIterable {
        case off
        case minutes15
        case minutes30
        case minutes45
        case minutes60
        case endOfSong

        var id: String {
            switch self {
            case .off: return "off"
            case .minutes15: return "15"
            case .minutes30: return "30"
            case .minutes45: return "45"
            case .minutes60: return "60"
            case .endOfSong: return "endOfSong"
            }
        }

        var label: String {
            switch self {
            case .off: return "Off"
            case .minutes15: return "15 minutes"
            case .minutes30: return "30 minutes"
            case .minutes45: return "45 minutes"
            case .minutes60: return "1 hour"
            case .endOfSong: return "End of song"
            }
        }

        var durationSeconds: TimeInterval? {
            switch self {
            case .minutes15: return 15 * 60
            case .minutes30: return 30 * 60
            case .minutes45: return 45 * 60
            case .minutes60: return 60 * 60
            case .off, .endOfSong: return nil
            }
        }
    }

    @Published private(set) var option: Option = .off
    @Published private(set) var remaining: TimeInterval?

    private var fireDate: Date?
    private var timerTask: Task<Void, Never>?

    var isActive: Bool { option != .off }

    var badgeText: String? {
        switch option {
        case .off:
            return nil
        case .endOfSong:
            return "End of song"
        default:
            guard let remaining, remaining > 0 else { return nil }
            let total = Int(ceil(remaining))
            let hours = total / 3600
            let mins = (total % 3600) / 60
            let secs = total % 60
            if hours > 0 {
                return String(format: "%d:%02d:%02d", hours, mins, secs)
            }
            return String(format: "%d:%02d", mins, secs)
        }
    }

    var menuSubtitle: String {
        switch option {
        case .off: return "Pause music automatically"
        case .endOfSong: return "Pauses after current song"
        default:
            if let badge = badgeText {
                return "\(badge) remaining"
            }
            return option.label
        }
    }

    private init() {}

    func set(_ newOption: Option) {
        timerTask?.cancel()
        timerTask = nil
        option = newOption
        fireDate = nil
        remaining = nil

        guard let duration = newOption.durationSeconds else { return }
        let target = Date().addingTimeInterval(duration)
        fireDate = target
        remaining = duration

        timerTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled, let self, let target = self.fireDate else { return }
                let left = target.timeIntervalSinceNow
                if left <= 0 {
                    self.triggerSleep()
                    return
                }
                self.remaining = left
            }
        }
    }

    /// Returns `true` if the sleep timer paused playback and the player should NOT advance.
    func consumeEndOfSongIfNeeded() -> Bool {
        guard option == .endOfSong else { return false }
        triggerSleep()
        return true
    }

    private func triggerSleep() {
        timerTask?.cancel()
        timerTask = nil
        option = .off
        fireDate = nil
        remaining = nil
        PlayerController.shared.setPaused(true)
        Haptics.soft()
    }
}

/// Minimal countdown label shown only while the music sleep timer is active.
struct MusicSleepTimerBadge: View {
    var alignment: Alignment = .center
    @ObservedObject private var sleepTimer = MusicSleepTimer.shared

    var body: some View {
        if let badge = sleepTimer.badgeText {
            Button {
                Haptics.light()
                sleepTimer.set(.off)
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "moon.zzz.fill")
                        .font(.system(size: 9, weight: .regular))
                    Text(badge)
                        .font(.satoshi(size: 10, weight: .medium))
                }
                .foregroundStyle(AudiaTheme.primary.opacity(0.9))
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity, alignment: alignment)
            .accessibilityLabel("Cancel sleep timer")
        }
    }
}
