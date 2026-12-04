//
//  DriftCorrector.swift
//  Audia
//

import AVFoundation
import Combine
import Foundation
import Observation

struct DriftStatus: Equatable, Sendable {
    var isInSync: Bool = true
    var driftMs: Int64 = 0
    var appliedSpeed: Float = 1.0
    var isMacroSeeking: Bool = false
}

@Observable
@MainActor
final class DriftCorrector {
    private let timeSyncEngine: TimeSyncEngine
    private(set) var driftStatus = DriftStatus()

    private static let tightSyncToleranceMs: Int64 = 55
    private static let enterCorrectionThresholdMs: Int64 = 80
    private static let exitCorrectionThresholdMs: Int64 = 35
    private static let microDriftThresholdMs: Int64 = 250
    private static let moderateDriftThresholdMs: Int64 = 1200

    private static let speedMicroSlowdown: Double = 0.985
    private static let speedMicroSpeedup: Double = 1.015
    private static let speedFastSlowdown: Double = 0.96
    private static let speedFastSpeedup: Double = 1.04
    private static let speedNormal: Double = 1.0

    private static let macroSeekCooldownMs: Int64 = 4500
    private static let postSeekSettleMs: Int64 = 1800
    private static let bluetoothLatencyCompensationMs: Int64 = 140

    private var lastMacroSeekTimeMs: Int64 = 0
    private var smoothedDrift: Double?
    private var isActivelyCorrecting = false
    private var consecutiveMacroDriftCount = 0

    init(timeSyncEngine: TimeSyncEngine) {
        self.timeSyncEngine = timeSyncEngine
    }

    func getEstimatedOutputLatencyMs() -> Int64 {
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
        let isBluetooth = outputs.contains { port in
            port.portType == .bluetoothA2DP ||
            port.portType == .bluetoothHFP ||
            port.portType == .bluetoothLE
        }
        return isBluetooth ? Self.bluetoothLatencyCompensationMs : 0
    }

    func calculateExpectedPosition(
        targetPositionMs: Int64,
        serverTimestampMs: Int64,
        targetIsPlaying: Bool,
        targetSpeed: Float = 1.0,
        outputLatencyMs: Int64 = 0
    ) -> Int64 {
        guard targetIsPlaying else { return max(0, targetPositionMs) }
        let currentServerTime = timeSyncEngine.toServerTime()
        if currentServerTime < serverTimestampMs {
            return max(0, targetPositionMs)
        }
        let elapsedSinceSample = currentServerTime - serverTimestampMs
        let expectedPosition = targetPositionMs + Int64(Double(elapsedSinceSample) * Double(targetSpeed)) + outputLatencyMs
        return max(0, expectedPosition)
    }

    func evaluateAndCorrect(
        player: PlayerController,
        targetPositionMs: Int64,
        serverTimestampMs: Int64,
        targetIsPlaying: Bool,
        targetSpeed: Float = 1.0,
        outputLatencyMs: Int64 = 0,
        allowAutoplay: Bool = true
    ) {
        if !targetIsPlaying {
            if player.playState.value == .playing {
                player.setPaused(true)
            }
            if abs(player.currentSpeed - Self.speedNormal) > 0.001 {
                player.setSpeed(Self.speedNormal)
            }
            smoothedDrift = nil
            isActivelyCorrecting = false
            consecutiveMacroDriftCount = 0
            let currentPosMs = Int64(player.currentTime * 1000.0)
            let pauseDrift = currentPosMs - targetPositionMs
            if abs(pauseDrift) > 60 {
                player.seek(to: Double(max(0, targetPositionMs)) / 1000.0)
            }
            driftStatus = DriftStatus(
                isInSync: abs(pauseDrift) <= Self.tightSyncToleranceMs,
                driftMs: pauseDrift,
                appliedSpeed: Float(Self.speedNormal),
                isMacroSeeking: false
            )
            return
        }

        if allowAutoplay && player.playState.value != .playing && player.currentVideoId != nil {
            player.setPaused(false)
        }

        guard player.currentVideoId != nil else { return }

        // Do not fight mpv while it is loading, seeking, or buffering a stream.
        if player.isBufferingOrSeeking {
            smoothedDrift = nil
            consecutiveMacroDriftCount = 0
            return
        }

        let now = TimeSyncEngine.currentEpochMs()
        if now - lastMacroSeekTimeMs < Self.postSeekSettleMs {
            return
        }

        let currentServerTime = timeSyncEngine.toServerTime()

        if currentServerTime < serverTimestampMs {
            if abs(player.currentSpeed - Self.speedNormal) > 0.001 {
                player.setSpeed(Self.speedNormal)
            }
            isActivelyCorrecting = false
            consecutiveMacroDriftCount = 0
            return
        }

        let elapsedSinceSample = max(0, currentServerTime - serverTimestampMs)
        let expectedPosition = targetPositionMs + Int64(Double(elapsedSinceSample) * Double(targetSpeed)) + outputLatencyMs
        let currentLocalPosMs = Int64(player.currentTime * 1000.0)
        let rawDrift = currentLocalPosMs - expectedPosition

        let drift: Int64
        if let prevSmoothed = smoothedDrift, abs(Double(rawDrift) - prevSmoothed) <= 350.0 {
            let newSmoothed = prevSmoothed * 0.7 + Double(rawDrift) * 0.3
            smoothedDrift = newSmoothed
            drift = Int64(newSmoothed)
        } else {
            smoothedDrift = Double(rawDrift)
            drift = rawDrift
        }

        let absDrift = abs(drift)
        let deadbandThreshold = isActivelyCorrecting ? Self.exitCorrectionThresholdMs : Self.enterCorrectionThresholdMs

        if absDrift <= deadbandThreshold {
            isActivelyCorrecting = false
            consecutiveMacroDriftCount = 0
            applySpeedIfNeeded(player, Self.speedNormal)
            driftStatus = DriftStatus(
                isInSync: absDrift <= Self.tightSyncToleranceMs,
                driftMs: drift,
                appliedSpeed: Float(Self.speedNormal),
                isMacroSeeking: false
            )
        } else if absDrift <= Self.microDriftThresholdMs {
            isActivelyCorrecting = true
            consecutiveMacroDriftCount = 0
            let targetRate = drift > 0 ? Self.speedMicroSlowdown : Self.speedMicroSpeedup
            applySpeedIfNeeded(player, targetRate)
            driftStatus = DriftStatus(isInSync: true, driftMs: drift, appliedSpeed: Float(targetRate), isMacroSeeking: false)
        } else if absDrift <= Self.moderateDriftThresholdMs {
            isActivelyCorrecting = true
            consecutiveMacroDriftCount = 0
            let targetRate = drift > 0 ? Self.speedFastSlowdown : Self.speedFastSpeedup
            applySpeedIfNeeded(player, targetRate)
            driftStatus = DriftStatus(isInSync: false, driftMs: drift, appliedSpeed: Float(targetRate), isMacroSeeking: false)
        } else {
            isActivelyCorrecting = true
            consecutiveMacroDriftCount += 1
            if consecutiveMacroDriftCount >= 2 && now - lastMacroSeekTimeMs > Self.macroSeekCooldownMs {
                lastMacroSeekTimeMs = now
                consecutiveMacroDriftCount = 0
                smoothedDrift = nil
                applySpeedIfNeeded(player, Self.speedNormal)
                player.seek(to: Double(max(0, expectedPosition)) / 1000.0)
                driftStatus = DriftStatus(isInSync: false, driftMs: drift, appliedSpeed: Float(Self.speedNormal), isMacroSeeking: true)
            } else {
                let targetRate = drift > 0 ? Self.speedFastSlowdown : Self.speedFastSpeedup
                applySpeedIfNeeded(player, targetRate)
                driftStatus = DriftStatus(isInSync: false, driftMs: drift, appliedSpeed: Float(targetRate), isMacroSeeking: false)
            }
        }
    }

    private func applySpeedIfNeeded(_ player: PlayerController, _ target: Double) {
        if abs(player.currentSpeed - target) > 0.001 {
            player.setSpeed(target)
        }
    }

    func reset(player: PlayerController? = nil) {
        smoothedDrift = nil
        isActivelyCorrecting = false
        consecutiveMacroDriftCount = 0
        if let player, abs(player.currentSpeed - Self.speedNormal) > 0.001 {
            player.setSpeed(Self.speedNormal)
        }
        driftStatus = DriftStatus()
    }
}
