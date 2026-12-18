import AVFoundation
import AudioToolbox
import CoreAudio
import OSLog

typealias MicrophoneTap = @Sendable (AVAudioPCMBuffer) -> Void

@MainActor
protocol MicrophoneInput: AnyObject {
    var isRunning: Bool { get }
    var isBluetooth: Bool { get }
    func start(tap: @escaping MicrophoneTap) throws
    func stop()
}

@MainActor
final class SystemMicrophone: MicrophoneInput {
    private var queue: AudioQueueRef?
    // Disposal waits for callbacks, so these must never run on the main queue.
    private let callbacks = DispatchQueue(label: "com.nagy135.typealoud.input", qos: .userInitiated)

    var isRunning: Bool {
        guard let queue else { return false }
        var running: UInt32 = 0
        var size = UInt32(MemoryLayout.size(ofValue: running))
        return AudioQueueGetProperty(queue, kAudioQueueProperty_IsRunning, &running, &size) == noErr && running != 0
    }

    var isBluetooth: Bool {
        guard let input = AVCaptureDevice.default(for: .audio) else { return true }
        let transport = UInt32(bitPattern: input.transportType)
        return transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE
    }

    func start(tap: @escaping MicrophoneTap) throws {
        // Capture input only. Bluetooth can change the playback format when
        // the headset mic opens, which interrupted the old duplex engine.
        let format = try Dictation.inputFormat()
        var description = format.streamDescription.pointee
        // AudioQueue requires interleaved PCM. The layout is identical for mono.
        description.mFormatFlags &= ~kAudioFormatFlagIsNonInterleaved
        var input: AudioQueueRef?
        try check(AudioQueueNewInputWithDispatchQueue(&input, &description, 0, callbacks,
                                                       Self.callback(format: format, tap: tap)))
        guard let input else { throw AppError("Cannot create the microphone queue.") }
        queue = input
        do {
            // Five 20 ms buffers at 16 kHz. Deliver each as soon as it fills.
            for _ in 0..<5 {
                var buffer: AudioQueueBufferRef?
                try check(AudioQueueAllocateBuffer(input, 320 * description.mBytesPerFrame, &buffer))
                guard let buffer else { throw AppError("Cannot allocate the microphone buffer.") }
                try check(AudioQueueEnqueueBuffer(input, buffer, 0, nil))
            }
            try check(AudioQueueStart(input, nil))
        } catch {
            stop()
            throw error
        }
    }

    private func check(_ status: OSStatus) throws {
        if status != noErr { throw AppError("Cannot start microphone input (\(status)).") }
    }

    nonisolated private static func callback(format: AVAudioFormat, tap: @escaping MicrophoneTap)
        -> AudioQueueInputCallbackBlock {
        { queue, buffer, _, _, _ in
            defer { AudioQueueEnqueueBuffer(queue, buffer, 0, nil) }
            let bytes = buffer.pointee.mAudioDataByteSize
            let frames = bytes / UInt32(MemoryLayout<Int16>.stride)
            guard frames > 0, let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames),
                  let samples = pcm.int16ChannelData else { return }
            // The queue reuses this memory as soon as the buffer is enqueued.
            pcm.frameLength = frames
            samples[0].update(from: buffer.pointee.mAudioData.assumingMemoryBound(to: Int16.self), count: Int(frames))
            tap(pcm)
        }
    }

    func stop() {
        guard let queue else { return }
        self.queue = nil
        AudioQueueStop(queue, true)
        AudioQueueDispose(queue, true)
    }
}

// Monitor both a stopped queue and a running queue that no longer delivers buffers.
@MainActor
final class Microphone {
    private let device: any MicrophoneInput
    private let log = Logger(subsystem: "com.nagy135.typealoud", category: "Microphone")
    private var monitor: Task<Void, Never>?
    private var tap: MicrophoneTap?
    private var lastBuffer = ContinuousClock.now
    private var paused = false
    private var retries = 0
    private var consecutiveFrames = 0
    private var connectedAt: ContinuousClock.Instant?
    private var bluetooth = false
    private var nonzeroBuffers = 0
    private var ready = false
    var reconnecting: () -> Void = {}
    var failed: (Error) -> Void = { _ in }

    init(device: any MicrophoneInput = SystemMicrophone()) {
        self.device = device
    }

    func start(tap: @escaping MicrophoneTap) {
        self.tap = tap
        if !paused { activate() }
    }

    // Keep the tap closure and recognizer alive, but release the input device.
    // A pending permission request can complete while the editor is open.
    func setPaused(_ value: Bool) {
        guard paused != value else { return }
        paused = value
        guard tap != nil else { return }
        if paused { deactivate() } else { activate() }
    }

    private func activate() {
        retries = 0
        connect()
        monitor = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                self?.check()
            }
        }
    }

    private func connect() {
        guard let tap else { return }
        consecutiveFrames = 0
        nonzeroBuffers = 0
        ready = false
        connectedAt = .now
        do {
            try device.start(tap: tap)
            bluetooth = device.isBluetooth
        } catch {
            log.warning("Microphone start failed, retrying: \(error.localizedDescription)")
            device.stop()
        }
        lastBuffer = .now
    }

    // Only the readiness cue waits. Every buffer still goes to the recognizer.
    @discardableResult
    func received(frames: Int, nonzero: Bool, capturedAt: ContinuousClock.Instant = .now) -> Bool {
        guard !paused else { return false }
        if let connectedAt {
            // Queued buffers from the old tap must not light the dot after a restart.
            guard capturedAt >= connectedAt, device.isRunning else { return false }
        }
        lastBuffer = .now
        consecutiveFrames += frames
        if consecutiveFrames >= 16_000 { retries = 0 }
        if ready { return true }

        // Bluetooth can deliver digital silence while switching to the headset
        // profile. Require consecutive live buffers, even below the meter floor.
        nonzeroBuffers = nonzero ? nonzeroBuffers + 1 : 0
        let live = bluetooth ? consecutiveFrames >= 5_120 && nonzeroBuffers >= 2 : nonzero
        // Noise gates can output exact zeros until the user speaks. Allow a
        // sustained stream in that case, never a timer without input.
        ready = live || consecutiveFrames >= 24_000
        return ready
    }

    func check(now: ContinuousClock.Instant = .now) {
        guard !paused, tap != nil, !device.isRunning || now - lastBuffer > .seconds(2) else { return }
        if retries >= 3 {
            stop()
            failed(AppError("No audio is arriving. Check the microphone in System Settings → Sound → Input, then start a new dictation."))
            return
        }
        retries += 1
        log.warning("Reconnecting microphone, attempt \(self.retries)")
        reconnecting()
        device.stop()
        connect()
    }

    private func deactivate() {
        monitor?.cancel()
        monitor = nil
        device.stop()
    }

    func stop() {
        guard tap != nil else { return }
        tap = nil
        if !paused { deactivate() }
    }
}
