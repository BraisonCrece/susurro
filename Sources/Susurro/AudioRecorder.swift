import AVFoundation

/// A finished capture: the WAV on disk, trimmed to the span with speech, plus the signal
/// stats of the whole take the app uses to discard recordings that contain no speech
/// (Whisper hallucinates phrases on silent audio).
struct Recording {
    let fileURL: URL
    /// Length of the whole take as captured, before trimming.
    let duration: TimeInterval
    /// Loudest per-buffer RMS seen during the capture, linear 0…1.
    let peakLevel: Float
    /// Seconds of audio whose buffers exceeded the speech threshold. Speech has sustained
    /// energy; sparse transients (key clicks, a cough) barely accumulate any.
    let activeDuration: TimeInterval
}

extension Recording {
    private static let minDuration: TimeInterval = 0.4
    private static let minPeakLevel = Loudness.speechThreshold
    private static let minActiveDuration: TimeInterval = 0.2

    /// Below any of these thresholds there was no speech — an accidental tap, room noise
    /// or a couple of key clicks. Whisper hallucinates on speechless audio ("You're
    /// welcome", "¡Suscríbete al canal!") and reports it as confident speech
    /// (no_speech_prob = 0), so the only reliable gate is client-side, before the API.
    var hasSpeech: Bool {
        duration >= Self.minDuration
            && peakLevel >= Self.minPeakLevel
            && activeDuration >= Self.minActiveDuration
    }

    func removeFile() {
        try? FileManager.default.removeItem(at: fileURL)
    }
}

/// Captures the microphone and resamples to 16 kHz mono 16-bit PCM (the sweet spot for
/// speech APIs: tiny payloads, no quality loss for ASR). On stop, writes the span with
/// speech as a WAV file.
final class AudioRecorder {
    enum RecorderError: Error { case noInput, unsupportedFormat }

    private let engine = AVAudioEngine()
    /// Recreated on the fly when the input device changes mid-recording, so it is read
    /// under the lock by the tap thread.
    private var converter: AVAudioConverter?
    private let targetFormat = AVAudioFormat(commonFormat: .pcmFormatInt16,
                                             sampleRate: 16000,
                                             channels: 1,
                                             interleaved: true)!
    private var samples: [Int16] = []
    private var peakRMS: Float = 0
    private var activeSamples = 0
    private let lock = NSLock()
    private var isRecording = false
    private var configChangeObserver: Any?

    /// Normalized 0…1 input level per buffer, for the recording overlay. Called off the main thread.
    var onLevel: ((Float) -> Void)?

    init() {
        // When the input route changes mid-recording (AirPods die, default input switches)
        // the engine halts and the tap goes silent for the rest of the take. Rebuilding on
        // the new device keeps appending to the same 16 kHz stream — a seamless splice.
        configChangeObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { [weak self] _ in
            // The HAL needs a beat to settle the new device before it reports a real format.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                self?.rebuildCaptureAfterRouteChange()
            }
        }
    }

    deinit {
        if let configChangeObserver { NotificationCenter.default.removeObserver(configChangeObserver) }
    }

    /// Allocates the audio plumbing ahead of time (HAL unit, render resources) WITHOUT
    /// starting the hardware — no orange mic indicator — so start() skips most of the
    /// cold-start cost and fewer first syllables are lost. Safe to call repeatedly.
    func prewarm() {
        guard !isRecording else { return }
        _ = engine.inputNode.inputFormat(forBus: 0)
        engine.prepare()
    }

    func start() throws {
        guard !isRecording else { return }
        lock.lock(); samples.removeAll(keepingCapacity: true); peakRMS = 0; activeSamples = 0; lock.unlock()

        let input = engine.inputNode
        var inputFormat = input.inputFormat(forBus: 0)
        // Fresh out of sleep the HAL can report 0 Hz for a beat; a brief blocking retry
        // (worst case 0.5 s, only on that degenerate path) beats failing the dictation.
        var retries = 0
        while inputFormat.sampleRate <= 0, retries < 5 {
            usleep(100_000)
            inputFormat = input.inputFormat(forBus: 0)
            retries += 1
        }
        guard inputFormat.sampleRate > 0 else { throw RecorderError.noInput }
        guard let converter = AVAudioConverter(from: inputFormat, to: targetFormat) else {
            throw RecorderError.unsupportedFormat
        }
        lock.lock(); self.converter = converter; lock.unlock()

        input.installTap(onBus: 0, bufferSize: 4096, format: inputFormat) { [weak self] buffer, _ in
            self?.append(buffer)
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            // Leave the node clean: a leftover tap makes the next installTap throw an
            // Objective-C exception (uncatchable from Swift) and crash the app.
            input.removeTap(onBus: 0)
            throw error
        }
        isRecording = true
    }

    /// Reinstalls tap + converter on whatever device the engine reconnected to. If no
    /// usable input remains (mic unplugged, nothing else), the take keeps what it captured.
    private func rebuildCaptureAfterRouteChange() {
        guard isRecording else { return }
        let input = engine.inputNode
        input.removeTap(onBus: 0)
        engine.stop()

        let inputFormat = input.inputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0,
              let converter = AVAudioConverter(from: inputFormat, to: targetFormat) else {
            NSLog("[Susurro] input device lost mid-recording, keeping captured audio")
            return
        }
        lock.lock(); self.converter = converter; lock.unlock()

        input.installTap(onBus: 0, bufferSize: 4096, format: inputFormat) { [weak self] buffer, _ in
            self?.append(buffer)
        }
        engine.prepare()
        do {
            try engine.start()
            NSLog("[Susurro] capture rebuilt on new input device (%.0f Hz)", inputFormat.sampleRate)
        } catch {
            input.removeTap(onBus: 0)
            NSLog("[Susurro] capture rebuild failed: \(error)")
        }
    }

    func stop() -> Recording? {
        guard isRecording else { return nil }
        isRecording = false
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        lock.lock(); let take = samples; let peak = peakRMS; let active = activeSamples; lock.unlock()
        guard !take.isEmpty else { return nil }
        let speech = SpeechSpan(in: take, sampleRate: targetFormat.sampleRate).trim(take)
        NSLog("[Susurro] trimmed take to its speech: %.2fs of %.2fs",
              seconds(speech.count), seconds(take.count))
        guard let url = writeWav(speech) else { return nil }
        return Recording(fileURL: url,
                         duration: seconds(take.count),
                         peakLevel: peak,
                         activeDuration: seconds(active))
    }

    private func seconds(_ sampleCount: Int) -> TimeInterval {
        Double(sampleCount) / targetFormat.sampleRate
    }

    private func append(_ buffer: AVAudioPCMBuffer) {
        lock.lock(); let converter = self.converter; lock.unlock()
        guard let converter else { return }
        let ratio = targetFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 1024
        guard let out = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else { return }

        var fed = false
        var error: NSError?
        let status = converter.convert(to: out, error: &error) { _, inputStatus in
            if fed {
                inputStatus.pointee = .noDataNow
                return nil
            }
            fed = true
            inputStatus.pointee = .haveData
            return buffer
        }
        guard status != .error, let channel = out.int16ChannelData, out.frameLength > 0 else { return }
        let chunk = Array(UnsafeBufferPointer(start: channel[0], count: Int(out.frameLength)))
        let rms = Loudness.rms(of: chunk)

        lock.lock()
        samples.append(contentsOf: chunk)
        peakRMS = max(peakRMS, rms)
        if Loudness.isSpeech(rms) { activeSamples += chunk.count }
        lock.unlock()

        onLevel?(rms)
    }

    private func writeWav(_ pcm: ArraySlice<Int16>) -> URL? {
        let sampleRate: UInt32 = 16000
        let channels: UInt16 = 1
        let bitsPerSample: UInt16 = 16
        let byteRate = sampleRate * UInt32(channels) * UInt32(bitsPerSample / 8)
        let blockAlign = channels * (bitsPerSample / 8)
        let dataSize = UInt32(pcm.count * MemoryLayout<Int16>.size)

        var out = Data()
        out.appendASCII("RIFF")
        out.appendLE(UInt32(36) + dataSize)
        out.appendASCII("WAVE")
        out.appendASCII("fmt ")
        out.appendLE(UInt32(16))
        out.appendLE(UInt16(1))                // PCM
        out.appendLE(channels)
        out.appendLE(sampleRate)
        out.appendLE(byteRate)
        out.appendLE(blockAlign)
        out.appendLE(bitsPerSample)
        out.appendASCII("data")
        out.appendLE(dataSize)
        out.append(pcm.withUnsafeBufferPointer { Data(buffer: $0) })

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("susurro-\(UUID().uuidString).wav")
        do {
            try out.write(to: url)
            return url
        } catch {
            return nil
        }
    }
}

private extension Data {
    mutating func appendASCII(_ s: String) {
        if let d = s.data(using: .ascii) { append(d) }
    }
    mutating func appendLE(_ v: UInt16) {
        var x = v.littleEndian
        append(Data(bytes: &x, count: MemoryLayout<UInt16>.size))
    }
    mutating func appendLE(_ v: UInt32) {
        var x = v.littleEndian
        append(Data(bytes: &x, count: MemoryLayout<UInt32>.size))
    }
}
