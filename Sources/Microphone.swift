import AVFoundation
import CoreAudio
import OSLog

@MainActor
protocol MicrophoneInput: AnyObject {
    var isRunning: Bool { get }
    var isBluetooth: Bool { get }
    func start(tap: @escaping AVAudioNodeTapBlock) throws
    func stop()
}

@MainActor
final class SystemMicrophone: MicrophoneInput {
    private var engine: AVAudioEngine?
    private var tapped: AVAudioInputNode?
    var isRunning: Bool { engine?.isRunning == true }
    var isBluetooth: Bool {
        guard let input = AVCaptureDevice.default(for: .audio) else { return true }
        let transport = UInt32(bitPattern: input.transportType)
        return transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE
    }

    func start(tap: @escaping AVAudioNodeTapBlock) throws {
        // An interrupted engine can retain the previous route's input format.
        let engine = AVAudioEngine()
        self.engine = engine
        let node = engine.inputNode
        let format = node.outputFormat(forBus: 0)
        guard format.channelCount > 0, format.sampleRate > 0 else {
            throw AppError("No audio input. Connect a microphone and try again.")
        }
        // Bluetooth can renegotiate the format between querying the device and starting it.
        node.installTap(onBus: 0, bufferSize: 1024, format: nil, block: tap)
        tapped = node
        engine.prepare()
        try engine.start()
    }

    func stop() {
        engine?.stop()
        tapped?.removeTap(onBus: 0)
        tapped = nil
        engine = nil
    }
}

// A route change can stop AVAudioEngine without failing start(). A running engine
// can also stop delivering buffers. Monitor both, independent of sound level.
@MainActor
final class Microphone {
    private let device: any MicrophoneInput
    private let log = Logger(subsystem: "com.nagy135.typealoud", category: "Microphone")
    private var monitor: Task<Void, Never>?
    private var tap: AVAudioNodeTapBlock?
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

    func start(tap: @escaping AVAudioNodeTapBlock) {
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
        bluetooth = device.isBluetooth
        connectedAt = .now
        do {
            try device.start(tap: tap)
        } catch {
            log.warning("Microphone start failed, retrying")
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
        let settled = !bluetooth || consecutiveFrames >= 5_120 // 320 ms at 16 kHz
        // Noise gates can output exact zeros until the user speaks. Allow a
        // sustained stream in that case, never a timer without input.
        ready = (settled && nonzeroBuffers >= 2) || consecutiveFrames >= 24_000
        return ready
    }

    func check(now: ContinuousClock.Instant = .now) {
        guard !paused, tap != nil, !device.isRunning || now - lastBuffer > .seconds(2) else { return }
        if retries >= 3 {
            stop()
            failed(AppError("No audio is arriving. Check the microphone in System Settings → Sound → Input, then reopen TypeAloud."))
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
