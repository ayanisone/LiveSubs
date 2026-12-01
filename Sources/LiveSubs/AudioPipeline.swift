import AVFoundation
import Foundation
import TapCapture

/// Sources (system tap and/or mic) → each to mono 16 kHz → summed → gate (with pre-roll)
/// → leveller → 100 ms Int16 chunks.
///
/// The gate keeps silence (and therefore billing) off the STT socket: audio is only
/// sent while the input is above the threshold, plus a 1.5 s release so the STT's
/// own end-of-speech detection still sees the pause. A 400 ms look-back buffer is
/// sent first when the gate opens, so the first syllable isn't clipped.
final class AudioPipeline {
    /// 16 kHz mono signed 16-bit little-endian PCM, 100 ms per chunk. Called on the audio queue.
    var onChunk: ((Data) -> Void)?
    /// Input level in dBFS (pre-leveller) and whether the gate is open. Called on the audio queue.
    var onLevel: ((Float, Bool) -> Void)?

    /// Gate threshold in dBFS. Set from any thread; applied on the audio queue.
    var gateDB: Float {
        get { queue.sync { threshold } }
        set { queue.async { self.threshold = newValue } }
    }

    private(set) var deviceName = ""

    /// One capture (system tap or mic) with its own resampler and FIFO, so two
    /// devices on different clocks can be lined up before they're summed.
    private final class Source {
        let capture = TapCapture()
        var inFormat: AVAudioFormat?
        var converter: AVAudioConverter?
        var fifo: [Float] = []
    }

    private let queue = DispatchQueue(label: "livesubs.audio", qos: .userInitiated)
    private let outFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)!
    private var sources: [Source] = []
    private var threshold: Float = -50

    private var preroll: [[Float]] = []
    private var gateOpen = false
    private var holdChunks = 0
    private var leveller: Float = 1
    private var speechRMS: Float = 0

    private let chunkFrames = 1600       // 100 ms at 16 kHz
    private let releaseChunks = 15       // 1.5 s gate release
    private let prerollChunks = 4        // 400 ms look-back
    private let maxFifo = 8000           // 0.5 s: caps drift between two devices

    /// systemUID: nil = off, "" = default output, else an output device UID.
    /// micUID: nil = off, "" = default input, else an input device UID.
    func start(systemUID: String?, micUID: String?) throws {
        stop()
        var made: [Source] = []
        if systemUID != nil { made.append(Source()) }
        if micUID != nil { made.append(Source()) }
        queue.sync { sources = made }

        var names: [String] = []
        do {
            var i = 0
            if let s = systemUID {
                let src = made[i]; i += 1
                try src.capture.start(withDeviceUID: s.isEmpty ? nil : s, handler: handler(for: src))
                names.append(src.capture.tappedDeviceName)
            }
            if let m = micUID {
                let src = made[i]
                try src.capture.startInput(withDeviceUID: m.isEmpty ? nil : m, handler: handler(for: src))
                names.append(src.capture.tappedDeviceName)
            }
        } catch {
            stop()
            throw error
        }
        deviceName = names.joined(separator: " + ")
    }

    func stop() {
        let old: [Source] = queue.sync {
            let s = sources
            sources = []
            return s
        }
        for s in old { s.capture.stop() }
        queue.sync {
            preroll.removeAll()
            gateOpen = false
            holdChunks = 0
        }
    }

    private func handler(for src: Source) -> TapSamplesHandler {
        return { [weak self, weak src] samples, count, rate in
            guard let self = self, let src = src, count > 0 else { return }
            let copy = Array(UnsafeBufferPointer(start: samples, count: Int(count)))
            self.queue.async { self.process(copy, rate: rate, source: src) }
        }
    }

    // MARK: - Audio queue

    private func process(_ samples: [Float], rate: Double, source src: Source) {
        guard rate > 0, !samples.isEmpty, sources.contains(where: { $0 === src }) else { return }
        if src.converter == nil || src.inFormat?.sampleRate != rate {
            guard let f = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false) else { return }
            src.inFormat = f
            src.converter = AVAudioConverter(from: f, to: outFormat)
        }
        guard let converter = src.converter, let inFormat = src.inFormat,
              let inBuf = AVAudioPCMBuffer(pcmFormat: inFormat, frameCapacity: AVAudioFrameCount(samples.count)) else { return }
        inBuf.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { p in
            if let dst = inBuf.floatChannelData?[0], let base = p.baseAddress {
                dst.update(from: base, count: samples.count)
            }
        }

        let capacity = AVAudioFrameCount(Double(samples.count) * outFormat.sampleRate / rate) + 64
        guard let outBuf = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: capacity) else { return }
        var fed = false
        var error: NSError?
        let status = converter.convert(to: outBuf, error: &error) { _, inputStatus in
            if fed {
                inputStatus.pointee = .noDataNow
                return nil
            }
            fed = true
            inputStatus.pointee = .haveData
            return inBuf
        }
        guard status != .error, outBuf.frameLength > 0, let out = outBuf.floatChannelData?[0] else { return }
        src.fifo.append(contentsOf: UnsafeBufferPointer(start: out, count: Int(outBuf.frameLength)))
        mix()
    }

    /// Sum the sources a chunk at a time. If one device stalls (unplugged, asleep),
    /// the other carries on alone after 400 ms instead of waiting for it.
    private func mix() {
        let live = sources
        guard !live.isEmpty else { return }
        while true {
            if live.allSatisfy({ $0.fifo.count >= chunkFrames }) {
                var chunk = [Float](repeating: 0, count: chunkFrames)
                for s in live {
                    for i in 0..<chunkFrames { chunk[i] += s.fifo[i] }
                    s.fifo.removeFirst(chunkFrames)
                }
                handle(chunk)
            } else if live.count > 1, let lead = live.first(where: { $0.fifo.count >= chunkFrames * 4 }) {
                var chunk = Array(lead.fifo[0..<chunkFrames])
                lead.fifo.removeFirst(chunkFrames)
                for s in live where s !== lead {
                    let n = min(chunkFrames, s.fifo.count)
                    for i in 0..<n { chunk[i] += s.fifo[i] }
                    s.fifo.removeFirst(n)
                }
                handle(chunk)
            } else {
                break
            }
        }
        for s in live where s.fifo.count > maxFifo {
            s.fifo.removeFirst(s.fifo.count - maxFifo)
        }
    }

    private func handle(_ chunk: [Float]) {
        var sum: Float = 0
        for s in chunk { sum += s * s }
        let rms = (sum / Float(chunk.count)).squareRoot()
        let db = 20 * log10(max(rms, 1e-7))

        if db > threshold {
            if !gateOpen {
                gateOpen = true
                for c in preroll { emit(c) }
                preroll.removeAll()
            }
            holdChunks = releaseChunks
            speechRMS = speechRMS == 0 ? rms : speechRMS * 0.9 + rms * 0.1
        } else if gateOpen {
            holdChunks -= 1
            if holdChunks <= 0 { gateOpen = false }
        }

        if gateOpen {
            emit(chunk)
        } else {
            preroll.append(chunk)
            if preroll.count > prerollChunks { preroll.removeFirst() }
        }
        onLevel?(db, gateOpen)
    }

    /// Slow leveller: pulls speech towards about -20 dBFS with at most +24 dB of gain,
    /// so a quiet tap (e.g. 2 live channels averaged with 6 silent ones) still reads well.
    private func emit(_ chunk: [Float]) {
        if speechRMS > 0 {
            let target: Float = min(16, max(0.5, 0.1 / speechRMS))
            leveller += (target - leveller) * 0.05
        }
        let gain = leveller
        var data = Data(count: chunk.count * 2)
        data.withUnsafeMutableBytes { raw in
            let out = raw.bindMemory(to: Int16.self)
            for i in 0..<chunk.count {
                let v = max(-1, min(1, chunk[i] * gain))
                out[i] = Int16(v * 32767)
            }
        }
        onChunk?(data)
    }
}
