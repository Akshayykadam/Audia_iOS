//
//  NativeAudioEngine.swift
//  Audia
//
//  Native iOS AVAudioEngine playback graph fed by FFmpeg (Libavformat +
//  Libavcodec + Libswresample with SoX resampler). Keeps AVAudioSession cleanly
//  in music (.default + .longFormAudio) mode, applies 10-band AVAudioUnitEQ,
//  Apple PeakLimiter true-peak protection, Haas/M-S spatial DSP, and variable
//  rate without pitch shift.
//

import CoreAudio
import AudioToolbox
import AVFoundation
import Foundation
import Libavcodec
import Libavformat
import Libavutil
import Libswresample
import os

// MARK: - iOS 16+ Atomic Compatibility Wrapper

private enum CompatAtomicOrdering {
    case relaxed
    case acquiring
    case releasing
    case acquiringAndReleasing
    case sequentiallyConsistent
}

private final class CompatAtomic<Value: Sendable>: @unchecked Sendable {
    private let lock: OSAllocatedUnfairLock<Value>

    init(_ initialValue: Value) {
        self.lock = OSAllocatedUnfairLock(initialState: initialValue)
    }

    func load(ordering: CompatAtomicOrdering) -> Value {
        lock.withLock { $0 }
    }

    func store(_ newValue: Value, ordering: CompatAtomicOrdering) {
        lock.withLock { $0 = newValue }
    }

    func exchange(_ newValue: Value, ordering: CompatAtomicOrdering) -> Value {
        lock.withLock { state in
            let old = state
            state = newValue
            return old
        }
    }
}

extension CompatAtomic where Value: FixedWidthInteger {
    @discardableResult
    func add(_ operand: Value, ordering: CompatAtomicOrdering) -> (oldValue: Value, newValue: Value) {
        lock.withLock { state in
            let old = state
            let next = state &+ operand
            state = next
            return (old, next)
        }
    }
}

// MARK: - FFmpeg Error & Interrupt Helpers

private let ffmpegErrorEOF: Int32 = -Int32(bitPattern: 0x2046_4F45) // FFERRTAG('E','O','F',' ')
private let ffmpegErrorAgain: Int32 = -Int32(EAGAIN)

private final class DecodeSessionState: @unchecked Sendable {
    let cancelled = CompatAtomic<Bool>(false)
    let pendingSeek = CompatAtomic<Int64>(-1)
    func cancel() {
        cancelled.store(true, ordering: .releasing)
    }
}

private func nativeAudioInterruptCallback(_ opaque: UnsafeMutableRawPointer?) -> Int32 {
    guard let opaque else { return 0 }
    let token = Unmanaged<DecodeSessionState>.fromOpaque(opaque).takeUnretainedValue()
    return token.cancelled.load(ordering: .acquiring) ? 1 : 0
}

// MARK: - Lock-Free SPSC Stereo Float32 Ring Buffer

private final class PCMFloatRingBuffer: @unchecked Sendable {
    let capacity: Int
    private let mask: Int
    private let left: UnsafeMutablePointer<Float>
    private let right: UnsafeMutablePointer<Float>
    private let writeIndex = CompatAtomic<Int>(0)
    private let readIndex = CompatAtomic<Int>(0)

    init(capacityPowerOfTwo: Int = 524_288) {
        self.capacity = capacityPowerOfTwo
        self.mask = capacityPowerOfTwo - 1
        self.left = .allocate(capacity: capacityPowerOfTwo)
        self.right = .allocate(capacity: capacityPowerOfTwo)
        self.left.initialize(repeating: 0, count: capacityPowerOfTwo)
        self.right.initialize(repeating: 0, count: capacityPowerOfTwo)
    }

    deinit {
        left.deallocate()
        right.deallocate()
    }

    var availableToRead: Int {
        let w = writeIndex.load(ordering: .acquiring)
        let r = readIndex.load(ordering: .acquiring)
        return max(0, w - r)
    }

    var availableToWrite: Int {
        let w = writeIndex.load(ordering: .acquiring)
        let r = readIndex.load(ordering: .acquiring)
        return max(0, capacity - (w - r))
    }

    /// Only call while the audio render callback is gated off (`isFlushing == true`).
    func reset() {
        readIndex.store(0, ordering: .releasing)
        writeIndex.store(0, ordering: .releasing)
    }

    func write(leftSrc: UnsafePointer<Float>, rightSrc: UnsafePointer<Float>, count: Int) -> Int {
        let r = readIndex.load(ordering: .acquiring)
        let w = writeIndex.load(ordering: .relaxed)
        let free = capacity - (w - r)
        let toWrite = min(count, free)
        guard toWrite > 0 else { return 0 }

        let start = w & mask
        let firstChunk = min(toWrite, capacity - start)
        (left + start).update(from: leftSrc, count: firstChunk)
        (right + start).update(from: rightSrc, count: firstChunk)

        let remainder = toWrite - firstChunk
        if remainder > 0 {
            left.update(from: leftSrc + firstChunk, count: remainder)
            right.update(from: rightSrc + firstChunk, count: remainder)
        }

        writeIndex.store(w &+ toWrite, ordering: .releasing)
        return toWrite
    }

    func read(leftDst: UnsafeMutablePointer<Float>, rightDst: UnsafeMutablePointer<Float>, count: Int) -> Int {
        let w = writeIndex.load(ordering: .acquiring)
        let r = readIndex.load(ordering: .relaxed)
        let avail = w - r
        let toRead = min(count, avail)
        guard toRead > 0 else { return 0 }

        let start = r & mask
        let firstChunk = min(toRead, capacity - start)
        leftDst.update(from: left + start, count: firstChunk)
        rightDst.update(from: right + start, count: firstChunk)

        let remainder = toRead - firstChunk
        if remainder > 0 {
            (leftDst + firstChunk).update(from: left, count: remainder)
            (rightDst + firstChunk).update(from: right, count: remainder)
        }

        readIndex.store(r &+ toRead, ordering: .releasing)
        return toRead
    }
}

// MARK: - Render DSP State (Realtime Safe)

private final class RenderDSPState: @unchecked Sendable {
    let ring = PCMFloatRingBuffer()
    let isPaused = CompatAtomic<Bool>(true)
    let isFlushing = CompatAtomic<Bool>(false)
    let inRender = CompatAtomic<Bool>(false)
    let decoderFinished = CompatAtomic<Bool>(false)
    let eofDelivered = CompatAtomic<Bool>(false)
    let isBuffering = CompatAtomic<Bool>(false)
    let decodeFailed = CompatAtomic<Bool>(false)
    let errorDelivered = CompatAtomic<Bool>(false)
    let requestedGeneration = CompatAtomic<Int>(0)
    let bufferedGeneration = CompatAtomic<Int>(0)

    // Clock tracking (source frames consumed at 48 kHz)
    let baseTimeHundredthsMs = CompatAtomic<Int64>(0) // time * 100_000 for lock-free double precision
    let framesRendered = CompatAtomic<Int64>(0)

    // Spatial DSP parameters (read lock-free on render thread)
    // modeRaw: 0 = off, 1 = natural, 2 = wideStereo, 3 = surround3D, 4 = concertHall
    let spatialMode = CompatAtomic<Int>(0)

    // Pre-allocated Haas crossfeed circular delay line (0.35 ms @ 48 kHz = 17 samples)
    private let delayCapacity = 64
    private let delaySamples = 17
    private let delayL: UnsafeMutablePointer<Float>
    private let delayR: UnsafeMutablePointer<Float>
    private var delayCursor = 0

    private let decodeCondition = NSCondition()

    init() {
        delayL = .allocate(capacity: delayCapacity)
        delayR = .allocate(capacity: delayCapacity)
        delayL.initialize(repeating: 0, count: delayCapacity)
        delayR.initialize(repeating: 0, count: delayCapacity)
    }

    deinit {
        delayL.deallocate()
        delayR.deallocate()
    }

    var currentTimeSeconds: TimeInterval {
        let base = Double(baseTimeHundredthsMs.load(ordering: .acquiring)) / 100_000.0
        let frames = Double(framesRendered.load(ordering: .acquiring))
        return max(0, base + frames / 48_000.0)
    }

    func setClockBase(_ seconds: TimeInterval) {
        framesRendered.store(0, ordering: .releasing)
        baseTimeHundredthsMs.store(Int64((max(0, seconds) * 100_000.0).rounded()), ordering: .releasing)
    }

    func wakeDecoder() {
        decodeCondition.lock()
        decodeCondition.broadcast()
        decodeCondition.unlock()
    }

    /// Blocks with zero wakeups while paused, or with a coarse interval while playing,
    /// waking immediately on cancel, seek, or unpause. Never called from the audio render thread.
    func waitForDecoder(
        session: DecodeSessionState,
        interval: TimeInterval = 0.15,
        until ready: () -> Bool
    ) {
        while !session.cancelled.load(ordering: .acquiring)
            && session.pendingSeek.load(ordering: .acquiring) < 0
            && !ready() {
            decodeCondition.lock()
            if session.cancelled.load(ordering: .acquiring)
                || session.pendingSeek.load(ordering: .acquiring) >= 0 {
                decodeCondition.unlock()
                break
            }
            if isPaused.load(ordering: .acquiring) {
                decodeCondition.wait()
            } else if !ready() {
                decodeCondition.wait(until: Date(timeIntervalSinceNow: interval))
            }
            decodeCondition.unlock()
        }
    }

    func beginFlush() {
        isFlushing.store(true, ordering: .sequentiallyConsistent)
        while inRender.load(ordering: .sequentiallyConsistent) {
            Thread.sleep(forTimeInterval: 0.0005)
        }
        ring.reset()
        delayL.initialize(repeating: 0, count: delayCapacity)
        delayR.initialize(repeating: 0, count: delayCapacity)
        delayCursor = 0
        decoderFinished.store(false, ordering: .releasing)
        eofDelivered.store(false, ordering: .releasing)
        isBuffering.store(true, ordering: .releasing)
    }

    func endFlush() {
        isFlushing.store(false, ordering: .sequentiallyConsistent)
    }

    func render(frameCount: Int, outL: UnsafeMutablePointer<Float>, outR: UnsafeMutablePointer<Float>) -> Int? {
        inRender.store(true, ordering: .sequentiallyConsistent)
        defer { inRender.store(false, ordering: .sequentiallyConsistent) }

        let generation = bufferedGeneration.load(ordering: .acquiring)
        if isFlushing.load(ordering: .sequentiallyConsistent)
            || generation != requestedGeneration.load(ordering: .acquiring)
            || isPaused.load(ordering: .acquiring) {
            outL.initialize(repeating: 0, count: frameCount)
            outR.initialize(repeating: 0, count: frameCount)
            return nil
        }

        var readCount = ring.read(leftDst: outL, rightDst: outR, count: frameCount)
        let finished = decoderFinished.load(ordering: .acquiring)
        if finished, readCount < frameCount {
            // A decoder can publish its final frames between the first read and EOF.
            readCount += ring.read(
                leftDst: outL + readCount,
                rightDst: outR + readCount,
                count: frameCount - readCount
            )
        }
        if readCount > 0 {
            isBuffering.store(false, ordering: .releasing)
            _ = framesRendered.add(Int64(readCount), ordering: .relaxed)
        }

        if readCount < frameCount {
            (outL + readCount).initialize(repeating: 0, count: frameCount - readCount)
            (outR + readCount).initialize(repeating: 0, count: frameCount - readCount)
            if !finished {
                isBuffering.store(true, ordering: .releasing)
            }
        }

        if readCount > 0 {
            applySpatialDSP(readCount, outL: outL, outR: outR)
        }
        if finished, readCount < frameCount,
           !eofDelivered.exchange(true, ordering: .acquiringAndReleasing) {
            return readCount
        }
        return nil
    }

    private func applySpatialDSP(_ readCount: Int, outL: UnsafeMutablePointer<Float>, outR: UnsafeMutablePointer<Float>) {
        let mode = spatialMode.load(ordering: .acquiring)
        guard mode != 0 else { return }

        switch mode {
        case 1:
            // Natural: subtle 0.35 ms Haas crossfeed for speaker-like imaging on headphones
            let mask = delayCapacity - 1
            for i in 0..<readCount {
                let l = outL[i]
                let r = outR[i]
                let readPos = (delayCursor - delaySamples) & mask
                let dR = delayR[readPos]
                let dL = delayL[readPos]
                delayL[delayCursor] = l
                delayR[delayCursor] = r
                delayCursor = (delayCursor + 1) & mask
                outL[i] = 0.94 * l + 0.06 * dR
                outR[i] = 0.94 * r + 0.06 * dL
            }
        case 2:
            // Wide Stereo: mid-preserving M/S lift
            for i in 0..<readCount {
                let l = outL[i]
                let r = outR[i]
                outL[i] = 1.02 * l - 0.06 * r
                outR[i] = -0.06 * l + 1.02 * r
            }
        case 3:
            // Surround 3D
            for i in 0..<readCount {
                let l = outL[i]
                let r = outR[i]
                outL[i] = 1.05 * l - 0.11 * r
                outR[i] = -0.11 * l + 1.05 * r
            }
        case 4:
            // Concert Hall
            for i in 0..<readCount {
                let l = outL[i]
                let r = outR[i]
                outL[i] = 1.05 * l - 0.13 * r
                outR[i] = -0.13 * l + 1.05 * r
            }
        default:
            break
        }
    }
}

private final class RenderOutput: @unchecked Sendable {
    private struct Tracks {
        var current: RenderDSPState
        var next: RenderDSPState?
    }

    private let tracks: OSAllocatedUnfairLock<Tracks>
    var onTransition: (@Sendable (RenderDSPState, RenderDSPState?) -> Void)?

    init(current: RenderDSPState) {
        tracks = OSAllocatedUnfairLock(initialState: Tracks(current: current))
    }

    func replaceCurrent(with dsp: RenderDSPState) {
        tracks.withLock { $0 = Tracks(current: dsp) }
    }

    func stage(_ dsp: RenderDSPState?) {
        tracks.withLock { $0.next = dsp }
    }

    func isRendering(_ dsp: RenderDSPState) -> Bool {
        tracks.withLock { $0.current === dsp }
    }

    func render(frameCount: Int, outL: UnsafeMutablePointer<Float>, outR: UnsafeMutablePointer<Float>) {
        let current = tracks.withLock { $0.current }
        guard let frames = current.render(frameCount: frameCount, outL: outL, outR: outR) else { return }

        let next = tracks.withLock { tracks -> RenderDSPState? in
            guard tracks.current === current, current.eofDelivered.load(ordering: .acquiring), let next = tracks.next,
                  !next.decodeFailed.load(ordering: .acquiring) else { return nil }
            let required = next.decoderFinished.load(ordering: .acquiring) ? frameCount - frames : max(frameCount, 4_096)
            guard next.ring.availableToRead >= required else { return nil }
            tracks.current = next
            tracks.next = nil
            return next
        }
        if let next {
            _ = next.render(frameCount: frameCount - frames, outL: outL + frames, outR: outR + frames)
        }
        onTransition?(current, next)
    }
}

// MARK: - NativeAudioEngine

@MainActor
final class NativeAudioEngine {
    nonisolated static let engineSampleRate: Double = 48_000

    private let engine = AVAudioEngine()
    private var dsp = RenderDSPState()
    private lazy var output = RenderOutput(current: dsp)
    private let eqNode = AVAudioUnitEQ(numberOfBands: equalizerFrequencies.count)
    private let timePitch = AVAudioUnitTimePitch()
    private let peakLimiter: AVAudioUnitEffect
    private var sourceNode: AVAudioSourceNode?
    private let graphFormat = AVAudioFormat(
        commonFormat: .pcmFormatFloat32,
        sampleRate: NativeAudioEngine.engineSampleRate,
        interleaved: false,
        channelLayout: AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_Stereo)!
    )

    private let decodeQueue = DispatchQueue(label: "com.akshayysk.NativeAudioEngine.decode", qos: .userInitiated)
    private var activeGeneration = 0
    private var activeSession: DecodeSessionState?
    private final class PreparedTrack: Sendable {
        let id: String
        let url: String
        let dsp = RenderDSPState()
        let session = DecodeSessionState()
        let duration = CompatAtomic<TimeInterval>(0)

        init(id: String, url: String) {
            self.id = id
            self.url = url
        }
    }
    private var preparedTrack: PreparedTrack?

    private(set) var isPlaying = false
    private(set) var isLoading = false
    private(set) var isSeeking = false
    private(set) var duration: TimeInterval = 0
    private(set) var currentSpeed: Double = 1.0
    private(set) var currentURL: String?

    var currentTime: TimeInterval {
        let t = dsp.currentTimeSeconds
        return duration > 0 ? min(duration, t) : t
    }

    var isBufferingOrSeeking: Bool {
        if isLoading || isSeeking { return true }
        return isPlaying && dsp.isBuffering.load(ordering: .acquiring)
    }

    var onLoaded: ((TimeInterval) -> Void)?
    var onEndOfFile: ((Bool) -> Void)? // isError
    var onGaplessTransition: ((String, TimeInterval) -> Void)?
    var onDurationUpdated: ((TimeInterval) -> Void)?

    init() {
        let limiterDesc = AudioComponentDescription(
            componentType: kAudioUnitType_Effect,
            componentSubType: kAudioUnitSubType_PeakLimiter,
            componentManufacturer: kAudioUnitManufacturer_Apple,
            componentFlags: 0,
            componentFlagsMask: 0
        )
        self.peakLimiter = AVAudioUnitEffect(audioComponentDescription: limiterDesc)

        setupGraph()
        observeEngineConfigChanges()
    }

    private func setupGraph() {
        let output = output
        let source = AVAudioSourceNode(format: graphFormat) { _, _, frameCount, audioBufferList -> OSStatus in
            let abl = UnsafeMutableAudioBufferListPointer(audioBufferList)
            guard abl.count >= 2,
                  let ptrL = abl[0].mData?.assumingMemoryBound(to: Float.self),
                  let ptrR = abl[1].mData?.assumingMemoryBound(to: Float.self) else {
                return noErr
            }
            output.render(frameCount: Int(frameCount), outL: ptrL, outR: ptrR)
            return noErr
        }
        self.sourceNode = source

        output.onTransition = { [weak self] previous, next in
            Task { @MainActor [weak self] in
                guard let self, self.dsp === previous,
                      previous.eofDelivered.load(ordering: .acquiring) else { return }
                previous.wakeDecoder()
                if let next, let prepared = self.preparedTrack, prepared.dsp === next {
                    self.preparedTrack = nil
                    self.activeGeneration &+= 1
                    self.dsp = next
                    self.activeSession = prepared.session
                    self.currentURL = prepared.url
                    self.duration = prepared.duration.load(ordering: .acquiring)
                    self.isSeeking = false
                    self.onGaplessTransition?(prepared.id, self.duration)
                    if next.decodeFailed.load(ordering: .acquiring) {
                        self.stopAfterDecodeError()
                    }
                    return
                }
                self.discardPreparedTrack()
                guard self.isPlaying else { return }
                self.isPlaying = false
                self.dsp.isPaused.store(true, ordering: .releasing)
                if self.engine.isRunning {
                    self.engine.stop()
                }
                self.onEndOfFile?(false)
            }
        }

        // Configure 10 parametric EQ bands
        for index in equalizerFrequencies.indices {
            guard eqNode.bands.indices.contains(index),
                  equalizerQFactors.indices.contains(index) else { continue }
            let band = eqNode.bands[index]
            band.filterType = .parametric
            band.frequency = Float(equalizerFrequencies[index])
            band.bandwidth = Float(Self.qToOctaveBandwidth(equalizerQFactors[index]))
            band.gain = 0
            band.bypass = true
        }
        eqNode.bypass = true

        timePitch.rate = 1.0
        timePitch.pitch = 0.0
        timePitch.bypass = true

        engine.attach(source)
        engine.attach(timePitch)
        engine.attach(eqNode)
        engine.attach(peakLimiter)

        engine.connect(source, to: timePitch, format: graphFormat)
        engine.connect(timePitch, to: eqNode, format: graphFormat)
        engine.connect(eqNode, to: peakLimiter, format: graphFormat)
        engine.connect(peakLimiter, to: engine.mainMixerNode, format: graphFormat)
        engine.mainMixerNode.pan = 0.0

        configurePeakLimiter()
    }

    private func configurePeakLimiter() {
        let au = peakLimiter.audioUnit
        // Transparent mastering safety-net settings (avoids 2ms/50ms pumping on loud masters).
        AudioUnitSetParameter(au, kLimiterParam_AttackTime, kAudioUnitScope_Global, 0, 0.012, 0)
        AudioUnitSetParameter(au, kLimiterParam_DecayTime, kAudioUnitScope_Global, 0, 0.120, 0)
        AudioUnitSetParameter(au, kLimiterParam_PreGain, kAudioUnitScope_Global, 0, 0.0, 0)
        peakLimiter.bypass = true
    }

    private static func qToOctaveBandwidth(_ q: Double) -> Double {
        let inv2Q = 1.0 / (2.0 * max(0.2, q))
        return (2.0 / log(2.0)) * asinh(inv2Q)
    }

    func logRouteDiagnostics(context: String) {
        let outFmt = engine.outputNode.outputFormat(forBus: 0)
        let mixFmt = engine.mainMixerNode.outputFormat(forBus: 0)
        Log.player.info(
            "AUDIO_GRAPH [\(context)] outCh=\(outFmt.channelCount) outSR=\(Int(outFmt.sampleRate)) " +
            "mixCh=\(mixFmt.channelCount) mixSR=\(Int(mixFmt.sampleRate)) " +
            "srcCh=\(graphFormat.channelCount) running=\(engine.isRunning) " +
            "eqBypass=\(eqNode.bypass) limBypass=\(peakLimiter.bypass) tpBypass=\(timePitch.bypass)"
        )
    }

    private func observeEngineConfigChanges() {
        NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.logRouteDiagnostics(context: "configChange-before")
                if self.isPlaying && !self.engine.isRunning {
                    self.startEngineIfNeeded()
                }
                self.logRouteDiagnostics(context: "configChange-after")
            }
        }
    }

    @discardableResult
    private func startEngineIfNeeded() -> Bool {
        guard !engine.isRunning else { return true }
        do {
            engine.prepare()
            try engine.start()
            logRouteDiagnostics(context: "start")
            return true
        } catch {
            Log.player.error("AVAudioEngine start failed: \(error.localizedDescription)")
            return false
        }
    }

    // MARK: - Public Control

    func loadAndPlay(url: String, startAt: TimeInterval = 0) -> Bool {
        discardPreparedTrack(force: true)
        activeGeneration &+= 1
        let gen = activeGeneration
        activeSession?.cancel()
        dsp.wakeDecoder()
        let spatialMode = dsp.spatialMode.load(ordering: .acquiring)
        dsp = RenderDSPState()
        dsp.spatialMode.store(spatialMode, ordering: .releasing)
        dsp.requestedGeneration.store(gen, ordering: .releasing)
        output.replaceCurrent(with: dsp)

        let session = DecodeSessionState()
        activeSession = session

        currentURL = url
        isLoading = true
        isSeeking = false
        isPlaying = true
        duration = 0

        dsp.isPaused.store(false, ordering: .releasing)

        guard startEngineIfNeeded() else {
            stop()
            return false
        }

        let dspRef = dsp
        let caPath = Bundle.main.path(forResource: "cacert", ofType: "pem")

        decodeQueue.async { [weak self] in
            guard !session.cancelled.load(ordering: .acquiring) else { return }
            // The previous decoder may still be writing when cancellation is requested.
            // Reset the buffer on the same queue after that decoder has exited.
            dspRef.beginFlush()
            dspRef.setClockBase(startAt)
            dspRef.bufferedGeneration.store(gen, ordering: .releasing)
            dspRef.endFlush()

            Self.runDecodeLoop(
                urlString: url,
                startAt: startAt,
                caPath: caPath,
                session: session,
                dsp: dspRef,
                onDuration: { dur in
                    Task { @MainActor [weak self] in
                        guard let self, self.activeGeneration == gen else { return }
                        self.duration = dur
                        self.onDurationUpdated?(dur)
                    }
                },
                onReady: { dur in
                    Task { @MainActor [weak self] in
                        guard let self, self.activeGeneration == gen else { return }
                        self.isLoading = false
                        if dur > 0 { self.duration = dur }
                        self.onLoaded?(dur)
                    }
                },
                onSeekCompleted: {
                    Task { @MainActor [weak self] in
                        guard let self, self.activeGeneration == gen else { return }
                        self.isSeeking = false
                    }
                },
                onError: {
                    Task { @MainActor [weak self] in
                        guard let self, self.activeGeneration == gen else { return }
                        self.stopAfterDecodeError()
                    }
                }
            )
        }
        return true
    }

    func prepareNext(id: String, url: String) {
        discardPreparedTrack()
        guard preparedTrack == nil else { return }
        let track = PreparedTrack(id: id, url: url)
        preparedTrack = track
        track.dsp.spatialMode.store(dsp.spatialMode.load(ordering: .acquiring), ordering: .releasing)
        track.dsp.isPaused.store(false, ordering: .releasing)
        output.stage(track.dsp)

        let caPath = Bundle.main.path(forResource: "cacert", ofType: "pem")
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard !track.session.cancelled.load(ordering: .acquiring) else { return }
            Self.runDecodeLoop(
                urlString: url,
                startAt: 0,
                caPath: caPath,
                session: track.session,
                dsp: track.dsp,
                onDuration: { track.duration.store($0, ordering: .releasing) },
                onReady: { track.duration.store($0, ordering: .releasing) },
                onSeekCompleted: {
                    Task { @MainActor [weak self] in
                        guard self?.dsp === track.dsp else { return }
                        self?.isSeeking = false
                    }
                },
                onError: {
                    track.dsp.decodeFailed.store(true, ordering: .releasing)
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        if self.dsp === track.dsp {
                            self.stopAfterDecodeError()
                        } else if self.preparedTrack === track, !self.output.isRendering(track.dsp) {
                            self.discardPreparedTrack()
                        }
                    }
                }
            )
        }
    }

    func discardPreparedTrack(force: Bool = false) {
        output.stage(nil)
        guard let track = preparedTrack, force || !output.isRendering(track.dsp) else { return }
        preparedTrack = nil
        track.session.cancel()
        track.dsp.wakeDecoder()
    }

    private func stopAfterDecodeError() {
        guard !dsp.errorDelivered.exchange(true, ordering: .acquiringAndReleasing) else { return }
        isLoading = false
        isSeeking = false
        isPlaying = false
        dsp.isPaused.store(true, ordering: .releasing)
        engine.stop()
        dsp.wakeDecoder()
        discardPreparedTrack()
        onEndOfFile?(true)
    }

    @discardableResult
    func setPaused(_ paused: Bool) -> Bool {
        guard paused || startEngineIfNeeded() else { return false }
        isPlaying = !paused
        dsp.isPaused.store(paused, ordering: .releasing)
        if let prepared = preparedTrack, output.isRendering(prepared.dsp) {
            prepared.dsp.isPaused.store(paused, ordering: .releasing)
        }
        if paused {
            if engine.isRunning {
                engine.stop()
            }
        } else {
            dsp.wakeDecoder()
        }
        return true
    }

    func stop() {
        discardPreparedTrack(force: true)
        activeGeneration &+= 1
        dsp.requestedGeneration.store(activeGeneration, ordering: .releasing)
        activeSession?.cancel()
        activeSession = nil
        isPlaying = false
        isLoading = false
        isSeeking = false
        currentURL = nil
        dsp.isPaused.store(true, ordering: .releasing)
        output.replaceCurrent(with: dsp)
        dsp.wakeDecoder()
        if engine.isRunning {
            engine.stop()
        }
    }

    func seek(to time: TimeInterval) {
        let clamped = max(0, duration > 0 ? min(duration, time) : time)
        isSeeking = true
        dsp.setClockBase(clamped)
        activeSession?.pendingSeek.store(Int64((clamped * 100_000.0).rounded()), ordering: .releasing)
        dsp.wakeDecoder()
    }

    func setSpeed(_ speed: Double) {
        let clamped = min(2.5, max(0.5, speed))
        currentSpeed = clamped
        timePitch.rate = Float(clamped)
        timePitch.bypass = abs(clamped - 1.0) < 0.001
    }

    func setVolume(_ volume: Double) {
        engine.mainMixerNode.outputVolume = Float(max(0, min(1, volume)))
    }

    func applyDSPSettings(
        eqEnabled: Bool,
        gains: [Double],
        preampDb: Double,
        normalizationDb: Double?,
        spatialMode: SpatialAudioMode
    ) {
        var totalGlobalDb = 0.0
        if let norm = normalizationDb, norm.isFinite {
            let normGain = norm <= -12.0 ? (-14.0 - norm) : -norm
            totalGlobalDb += max(-12.0, min(4.0, normGain))
        }

        if eqEnabled {
            // Apply full recommended pre-EQ headroom so boosted bands never clip or slam the limiter.
            let rawHeadroom = EqualizerDSP.recommendedHeadroomDb(gains: gains, sampleRate: Self.engineSampleRate)
            totalGlobalDb -= rawHeadroom
            totalGlobalDb += preampDb

            for index in equalizerFrequencies.indices {
                guard eqNode.bands.indices.contains(index),
                      gains.indices.contains(index),
                      equalizerQFactors.indices.contains(index) else { continue }
                let gain = gains[index]
                let band = eqNode.bands[index]
                band.frequency = Float(equalizerFrequencies[index])
                band.bandwidth = Float(Self.qToOctaveBandwidth(equalizerQFactors[index]))
                band.gain = Float(gain)
                band.bypass = abs(gain) < 0.05
            }
        } else {
            for band in eqNode.bands {
                band.gain = 0
                band.bypass = true
            }
        }

        if spatialMode == .concertHall {
            // Keep center warmth on band 0 if EQ isn't overriding it, or add gentle global headroom
            if !eqEnabled {
                eqNode.bands[0].frequency = 100
                eqNode.bands[0].bandwidth = 1.2
                eqNode.bands[0].gain = 1.2
                eqNode.bands[0].bypass = false
            }
        }

        totalGlobalDb += spatialMode.headroomDb
        let clampedGlobal = Float(max(-24.0, min(12.0, totalGlobalDb)))
        eqNode.globalGain = clampedGlobal
        eqNode.bypass = !(eqEnabled || abs(clampedGlobal) > 0.05 || spatialMode == .concertHall)
        // Bypass PeakLimiter completely when no EQ/positive boost is active for bit-exact stereo output.
        let needsLimiter = eqEnabled || clampedGlobal > 0.05 || spatialMode != .off
        peakLimiter.bypass = !needsLimiter

        let modeInt: Int
        switch spatialMode {
        case .off: modeInt = 0
        case .natural: modeInt = 1
        case .wideStereo: modeInt = 2
        case .surround3D: modeInt = 3
        case .concertHall: modeInt = 4
        }
        dsp.spatialMode.store(modeInt, ordering: .releasing)
        preparedTrack?.dsp.spatialMode.store(modeInt, ordering: .releasing)
    }

    // MARK: - FFmpeg Decode Worker

    nonisolated private static func runDecodeLoop(
        urlString: String,
        startAt: TimeInterval,
        caPath: String?,
        session: DecodeSessionState,
        dsp: RenderDSPState,
        onDuration: @Sendable @escaping (TimeInterval) -> Void,
        onReady: @Sendable @escaping (TimeInterval) -> Void,
        onSeekCompleted: @Sendable @escaping () -> Void,
        onError: @Sendable @escaping () -> Void
    ) {
        var fmtCtx: UnsafeMutablePointer<AVFormatContext>? = avformat_alloc_context()
        guard fmtCtx != nil else {
            onError()
            return
        }

        let tokenPtr = Unmanaged.passRetained(session).toOpaque()
        defer { Unmanaged<DecodeSessionState>.fromOpaque(tokenPtr).release() }

        fmtCtx!.pointee.interrupt_callback.callback = nativeAudioInterruptCallback
        fmtCtx!.pointee.interrupt_callback.opaque = tokenPtr

        let openPath: String
        if urlString.hasPrefix("file://"), let fileURL = URL(string: urlString) {
            openPath = fileURL.path
        } else {
            openPath = urlString
        }

        var dict: OpaquePointer?
        if openPath.hasPrefix("http") {
            if let caPath {
                av_dict_set(&dict, "cafile", caPath, 0)
            }
            let ua = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 " +
                "(KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"
            av_dict_set(&dict, "user_agent", ua, 0)
            av_dict_set(&dict, "reconnect", "1", 0)
            av_dict_set(&dict, "reconnect_streamed", "1", 0)
            av_dict_set(&dict, "reconnect_delay_max", "5", 0)
            av_dict_set(&dict, "rw_timeout", "15000000", 0)
            av_dict_set(&dict, "http_persistent", "1", 0)
            if let host = URL(string: openPath)?.host,
               host == "googlevideo.com" || host.hasSuffix(".googlevideo.com") {
                // Bounded byte ranges avoid YouTube's ~32 KB/s open-ended read throttle.
                av_dict_set(&dict, "request_size", "1048576", 0)
                av_dict_set(&dict, "short_seek_size", "524288", 0)
                av_dict_set(&dict, "multiple_requests", "1", 0)
            }
        }

        let openRet = avformat_open_input(&fmtCtx, openPath, nil, &dict)
        av_dict_free(&dict)

        guard openRet >= 0, let fmt = fmtCtx else {
            if fmtCtx != nil { avformat_close_input(&fmtCtx) }
            if !session.cancelled.load(ordering: .acquiring) {
                Log.player.error("FFmpeg open failed (\(openRet)) for \(openPath.prefix(80))")
                onError()
            }
            return
        }
        defer { avformat_close_input(&fmtCtx) }

        guard avformat_find_stream_info(fmt, nil) >= 0 else {
            if !session.cancelled.load(ordering: .acquiring) { onError() }
            return
        }

        var decoderPtr: UnsafePointer<AVCodec>?
        let streamIndex = av_find_best_stream(fmt, AVMEDIA_TYPE_AUDIO, -1, -1, &decoderPtr, 0)
        guard streamIndex >= 0,
              let stream = fmt.pointee.streams[Int(streamIndex)],
              let codecpar = stream.pointee.codecpar else {
            if !session.cancelled.load(ordering: .acquiring) { onError() }
            return
        }

        let codec = decoderPtr ?? avcodec_find_decoder(codecpar.pointee.codec_id)
        guard let codec else {
            if !session.cancelled.load(ordering: .acquiring) { onError() }
            return
        }

        var codecCtx: UnsafeMutablePointer<AVCodecContext>? = avcodec_alloc_context3(codec)
        guard let dec = codecCtx else {
            if !session.cancelled.load(ordering: .acquiring) { onError() }
            return
        }
        defer { avcodec_free_context(&codecCtx) }

        guard avcodec_parameters_to_context(dec, codecpar) >= 0,
              avcodec_open2(dec, codec, nil) >= 0 else {
            if !session.cancelled.load(ordering: .acquiring) { onError() }
            return
        }

        var totalDuration: TimeInterval = 0
        if fmt.pointee.duration > 0 {
            totalDuration = Double(fmt.pointee.duration) / Double(AV_TIME_BASE)
        } else if stream.pointee.duration > 0 {
            let tb = av_q2d(stream.pointee.time_base)
            totalDuration = Double(stream.pointee.duration) * tb
        }

        if startAt > 0 {
            let ts = Int64(startAt * Double(AV_TIME_BASE))
            _ = avformat_seek_file(fmt, -1, Int64.min, ts, ts, 0)
            avcodec_flush_buffers(dec)
        }

        onReady(totalDuration)
        if totalDuration > 0 {
            onDuration(totalDuration)
        }

        var packet: UnsafeMutablePointer<AVPacket>? = av_packet_alloc()
        var frame: UnsafeMutablePointer<AVFrame>? = av_frame_alloc()
        defer {
            av_packet_free(&packet)
            av_frame_free(&frame)
        }
        guard let pkt = packet, let frm = frame else { return }

        var swrCtx: OpaquePointer?
        defer { swr_free(&swrCtx) }
        var swrInSampleRate: Int32 = 0
        var swrInFormat: AVSampleFormat = AV_SAMPLE_FMT_NONE
        var swrInChannels: Int32 = 0

        let scratchCap = 16_384
        let scratchL = UnsafeMutablePointer<Float>.allocate(capacity: scratchCap)
        let scratchR = UnsafeMutablePointer<Float>.allocate(capacity: scratchCap)
        defer {
            scratchL.deallocate()
            scratchR.deallocate()
        }

        var outLayout = AVChannelLayout()
        av_channel_layout_default(&outLayout, 2)
        defer { av_channel_layout_uninit(&outLayout) }

        func ensureResampler(for frame: UnsafeMutablePointer<AVFrame>) -> Bool {
            let inRate = frame.pointee.sample_rate > 0 ? frame.pointee.sample_rate : dec.pointee.sample_rate
            let inFmt = AVSampleFormat(rawValue: frame.pointee.format)
            let inCh = frame.pointee.ch_layout.nb_channels > 0
                ? frame.pointee.ch_layout.nb_channels
                : dec.pointee.ch_layout.nb_channels

            if swrCtx != nil && swrInSampleRate == inRate && swrInFormat == inFmt && swrInChannels == inCh {
                return true
            }

            swr_free(&swrCtx)
            var inLayout = frame.pointee.ch_layout
            if inLayout.nb_channels <= 0 {
                av_channel_layout_default(&inLayout, max(1, inCh))
            }
            let ret = swr_alloc_set_opts2(
                &swrCtx,
                &outLayout,
                AV_SAMPLE_FMT_FLTP,
                Int32(NativeAudioEngine.engineSampleRate),
                &inLayout,
                inFmt,
                inRate,
                0,
                nil
            )
            guard ret >= 0, let swr = swrCtx else {
                Log.player.error("swr_alloc_set_opts2 failed: \(ret)")
                return false
            }
            // High-quality Kaiser-windowed sinc resampling in libswresample (libsoxr is not bundled in MPVKit).
            av_opt_set_int(UnsafeMutableRawPointer(swr), "filter_size", 32, 0)
            av_opt_set_int(UnsafeMutableRawPointer(swr), "phase_shift", 10, 0)
            av_opt_set_double(UnsafeMutableRawPointer(swr), "cutoff", 0.98, 0)
            let initRet = swr_init(swr)
            guard initRet >= 0 else {
                Log.player.error("swr_init failed: \(initRet)")
                swr_free(&swrCtx)
                return false
            }

            swrInSampleRate = inRate
            swrInFormat = inFmt
            swrInChannels = inCh
            return true
        }

        var loggedDecodeFormat = false
        var loggedLRStats = false
        var statSamples = 0
        var statSumL2 = 0.0
        var statSumR2 = 0.0
        var statSumD2 = 0.0
        var outPlanes: [UnsafeMutablePointer<UInt8>?] = [
            UnsafeMutableRawPointer(scratchL).assumingMemoryBound(to: UInt8.self),
            UnsafeMutableRawPointer(scratchR).assumingMemoryBound(to: UInt8.self)
        ]

        func pushStereoToRing(left: UnsafePointer<Float>, right: UnsafePointer<Float>, count: Int) {
            if !loggedLRStats && count > 0 {
                let sampleCount = min(count, 48_000 - statSamples)
                for i in 0..<sampleCount {
                    let l = Double(left[i])
                    let r = Double(right[i])
                    statSumL2 += l * l
                    statSumR2 += r * r
                    let d = l - r
                    statSumD2 += d * d
                }
                statSamples += sampleCount
                if statSamples >= 48_000 {
                    loggedLRStats = true
                    let n = Double(statSamples)
                    let rmsL = sqrt(statSumL2 / n)
                    let rmsR = sqrt(statSumR2 / n)
                    let rmsD = sqrt(statSumD2 / n)
                    Log.player.info(
                        "DECODE_LR samples=\(statSamples) rmsL=\(String(format: "%.4f", rmsL)) " +
                        "rmsR=\(String(format: "%.4f", rmsR)) rmsDiff=\(String(format: "%.4f", rmsD))"
                    )
                }
            }
            var offset = 0
            samplesWritten += Int64(count)
            while offset < count && !session.cancelled.load(ordering: .acquiring) {
                if session.pendingSeek.load(ordering: .acquiring) >= 0 { break }
                let written = dsp.ring.write(
                    leftSrc: left + offset,
                    rightSrc: right + offset,
                    count: count - offset
                )
                offset += written
                if offset < count {
                    dsp.waitForDecoder(session: session, interval: 0.05) {
                        dsp.ring.availableToWrite > 0
                    }
                }
            }
        }

        func writeDecodedFrame(_ frame: UnsafeMutablePointer<AVFrame>) {
            let inRate = frame.pointee.sample_rate > 0 ? frame.pointee.sample_rate : dec.pointee.sample_rate
            let inFmt = AVSampleFormat(rawValue: frame.pointee.format)
            let inCh = frame.pointee.ch_layout.nb_channels > 0
                ? frame.pointee.ch_layout.nb_channels
                : dec.pointee.ch_layout.nb_channels
            let nbSamples = Int(frame.pointee.nb_samples)
            guard nbSamples > 0 else { return }

            let isDirectStereoFLTP = inFmt == AV_SAMPLE_FMT_FLTP
                && inRate == Int32(NativeAudioEngine.engineSampleRate)
                && inCh == 2

            if !loggedDecodeFormat {
                loggedDecodeFormat = true
                Log.player.info(
                    "DECODE_FMT codec=\(codec.pointee.name.map { String(cString: $0) } ?? "?") " +
                    "sr=\(inRate) ch=\(inCh) fmt=\(inFmt.rawValue) directStereo=\(isDirectStereoFLTP)"
                )
            }

            // Bit-exact fast path for native 48 kHz planar float stereo (e.g. YouTube Opus itag=251).
            if isDirectStereoFLTP,
               let ext = frame.pointee.extended_data,
               let rawL = ext[0],
               let rawR = ext[1] {
                let ptrL = UnsafeRawPointer(rawL).assumingMemoryBound(to: Float.self)
                let ptrR = UnsafeRawPointer(rawR).assumingMemoryBound(to: Float.self)
                pushStereoToRing(left: ptrL, right: ptrR, count: nbSamples)
                return
            }

            guard ensureResampler(for: frame), let swr = swrCtx else { return }

            let maxOut = Int(av_rescale_rnd(
                swr_get_delay(swr, Int64(swrInSampleRate)) + Int64(frame.pointee.nb_samples),
                Int64(NativeAudioEngine.engineSampleRate),
                Int64(swrInSampleRate),
                AV_ROUND_UP
            ))
            let outSamples = min(scratchCap, max(0, maxOut))
            guard outSamples > 0 else { return }

            let converted: Int32 = outPlanes.withUnsafeMutableBufferPointer { outBuf in
                let inPtr = UnsafePointer<UnsafePointer<UInt8>?>(OpaquePointer(frame.pointee.extended_data))
                return swr_convert(swr, outBuf.baseAddress, Int32(outSamples), inPtr, frame.pointee.nb_samples)
            }
            guard converted > 0 else { return }

            pushStereoToRing(left: scratchL, right: scratchR, count: Int(converted))
        }

        var reachedEOF = false
        var packetsRead = 0
        var framesDecoded = 0
        var samplesWritten: Int64 = 0
        var currentStreamBaseSec: TimeInterval = startAt
        let isGoogleVideoStream: Bool = {
            guard let host = URL(string: openPath)?.host else { return false }
            return host == "googlevideo.com" || host.hasSuffix(".googlevideo.com")
        }()
        while !session.cancelled.load(ordering: .acquiring) {
            let pendingSeek = session.pendingSeek.exchange(-1, ordering: .acquiringAndReleasing)
            if pendingSeek >= 0 {
                let targetSec = Double(pendingSeek) / 100_000.0
                let ts = Int64(targetSec * Double(AV_TIME_BASE))
                dsp.beginFlush()
                _ = avformat_seek_file(fmt, -1, Int64.min, ts, ts, 0)
                avcodec_flush_buffers(dec)
                if let swr = swrCtx { _ = swr_init(swr) }
                dsp.setClockBase(targetSec)
                dsp.endFlush()
                currentStreamBaseSec = targetSec
                samplesWritten = 0
                reachedEOF = false
                onSeekCompleted()
            }

            if reachedEOF {
                // Keep thread alive briefly only if user seeks back before EOF drains
                if dsp.eofDelivered.load(ordering: .acquiring) { break }
                dsp.waitForDecoder(session: session, interval: 0.1) {
                    dsp.eofDelivered.load(ordering: .acquiring)
                }
                continue
            }

            if dsp.ring.availableToWrite < 16_384 {
                dsp.waitForDecoder(session: session, interval: 0.15) {
                    dsp.ring.availableToWrite >= 16_384
                }
            }
            if session.pendingSeek.load(ordering: .acquiring) >= 0 { continue }
            if session.cancelled.load(ordering: .acquiring) { break }

            let readRet = av_read_frame(fmt, pkt)
            if readRet < 0 {
                if readRet == ffmpegErrorEOF {
                    // Drain decoder + resampler
                    _ = avcodec_send_packet(dec, nil)
                    while avcodec_receive_frame(dec, frm) >= 0 {
                        framesDecoded += 1
                        writeDecodedFrame(frm)
                        av_frame_unref(frm)
                    }
                    if let swr = swrCtx {
                        var outPtrs: (UnsafeMutablePointer<UInt8>?, UnsafeMutablePointer<UInt8>?) = (
                            UnsafeMutableRawPointer(scratchL).assumingMemoryBound(to: UInt8.self),
                            UnsafeMutableRawPointer(scratchR).assumingMemoryBound(to: UInt8.self)
                        )
                        let flushed: Int32 = withUnsafeMutablePointer(to: &outPtrs) { tuplePtr in
                            tuplePtr.withMemoryRebound(to: UnsafeMutablePointer<UInt8>?.self, capacity: 2) { outArr in
                                swr_convert(swr, outArr, Int32(scratchCap), nil, 0)
                            }
                        }
                        if flushed > 0 {
                            samplesWritten += Int64(flushed)
                            var off = 0
                            while off < Int(flushed) && !session.cancelled.load(ordering: .acquiring) {
                                if session.pendingSeek.load(ordering: .acquiring) >= 0 { break }
                                off += dsp.ring.write(leftSrc: scratchL + off, rightSrc: scratchR + off, count: Int(flushed) - off)
                                if off < Int(flushed) {
                                    dsp.waitForDecoder(session: session, interval: 0.05) {
                                        dsp.ring.availableToWrite > 0
                                    }
                                }
                            }
                        }
                    }
                    let decodedEndSec = currentStreamBaseSec + Double(samplesWritten) / NativeAudioEngine.engineSampleRate
                    if isGoogleVideoStream,
                       totalDuration > 20,
                       packetsRead > 0,
                       decodedEndSec < totalDuration - 15,
                       !session.cancelled.load(ordering: .acquiring) {
                        Log.player.error(
                            "FFmpeg premature EOF at \(String(format: "%.1f", decodedEndSec))s / " +
                            "\(String(format: "%.1f", totalDuration))s packets=\(packetsRead)"
                        )
                        onError()
                        return
                    }
                    Log.player.debug(
                        "FFmpeg EOF packets=\(packetsRead) frames=\(framesDecoded) samples=\(samplesWritten)"
                    )
                    dsp.decoderFinished.store(true, ordering: .releasing)
                    reachedEOF = true
                    continue
                } else if !session.cancelled.load(ordering: .acquiring) {
                    Log.player.error("FFmpeg av_read_frame failed: \(readRet) packets=\(packetsRead)")
                    onError()
                    return
                }
                break
            }

            packetsRead += 1
            defer { av_packet_unref(pkt) }
            guard pkt.pointee.stream_index == streamIndex else { continue }

            let sendRet = avcodec_send_packet(dec, pkt)
            if sendRet < 0 && sendRet != ffmpegErrorAgain { continue }

            while true {
                let recvRet = avcodec_receive_frame(dec, frm)
                if recvRet == ffmpegErrorAgain || recvRet == ffmpegErrorEOF || recvRet < 0 {
                    break
                }
                framesDecoded += 1
                writeDecodedFrame(frm)
                av_frame_unref(frm)
            }
        }
    }
}
