import Accelerate
import AppKit
import CoreAudio

extension Notification.Name {
    /// Niveaux par bande (0…1) du son réellement joué, ~25 fois par seconde.
    static let audioLevels = Notification.Name("DynamicIsland.audioLevels")
}

/// Analyse le son du système (process tap non coupant, macOS 14.2+) pour animer l'égaliseur au rythme réel.
/// Ne tourne que pendant la lecture ; aucun son n'est enregistré ni modifié.
final class AudioLevelMeter: @unchecked Sendable {
    static let shared = AudioLevelMeter()
    static let bands = 6

    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?
    private let ioQueue = DispatchQueue(label: "dynamicisland.levels.io", qos: .userInitiated)

    // Analyse (fil audio uniquement).
    private let n = 1024
    private var ring: [Float]
    private var ringPos = 0
    private var window: [Float]
    private let fft: vDSP.FFT<DSPSplitComplex>?
    private var smoothed = [Float](repeating: 0, count: AudioLevelMeter.bands)
    private var peak: Float = 0.02
    private var lastPost: CFAbsoluteTime = 0
    private var sampleRate: Float = 48000

    private(set) var isRunning = false

    private init() {
        ring = [Float](repeating: 0, count: n)
        window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: n, isHalfWindow: false)
        fft = vDSP.FFT(log2n: vDSP_Length(log2(Double(n))), radix: .radix2, ofType: DSPSplitComplex.self)
    }

    /// Démarre / arrête selon le besoin (appelé sur le fil principal).
    func setActive(_ active: Bool) {
        if active == isRunning { return }
        if active {
            guard SoftwareVolume.permissionStatus == 0 else {
                if SoftwareVolume.permissionStatus != 1 {
                    SoftwareVolume.requestPermission { granted in if granted { self.setActive(true) } }
                }
                return
            }
            isRunning = start()
            if !isRunning { stop() }
        } else {
            stop()
            NotificationCenter.default.post(name: .audioLevels, object: nil)
        }
    }

    private func start() -> Bool {
        guard #available(macOS 14.2, *), let outputUID = SystemVolume.defaultOutputUID else { return false }
        var excluded: [AudioObjectID] = []
        if let me = SoftwareVolume.processObject(pid: ProcessInfo.processInfo.processIdentifier) { excluded.append(me) }
        let desc = CATapDescription(stereoGlobalTapButExcludeProcesses: excluded)
        desc.name = "Dynamic Island – égaliseur"
        desc.isPrivate = true
        desc.muteBehavior = .unmuted
        var tap = AudioObjectID(kAudioObjectUnknown)
        guard AudioHardwareCreateProcessTap(desc, &tap) == noErr else { return false }
        tapID = tap

        let aggDesc: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Dynamic Island Levels",
            kAudioAggregateDeviceUIDKey: "DynamicIsland-Levels-\(UUID().uuidString)",
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapDriftCompensationKey: true, kAudioSubTapUIDKey: desc.uuid.uuidString]],
        ]
        var agg = AudioObjectID(kAudioObjectUnknown)
        guard AudioHardwareCreateAggregateDevice(aggDesc as CFDictionary, &agg) == noErr else { return false }
        aggregateID = agg

        var rate = Float64(48000)
        var size = UInt32(MemoryLayout<Float64>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyNominalSampleRate,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        if AudioObjectGetPropertyData(agg, &addr, 0, nil, &size, &rate) == noErr { sampleRate = Float(rate) }

        var procID: AudioDeviceIOProcID?
        guard AudioDeviceCreateIOProcIDWithBlock(&procID, agg, ioQueue, { [unowned self] _, inInput, _, outOutput, _ in
            self.process(inInput)
            // Rien n'est renvoyé vers la sortie (silence).
            let outList = UnsafeMutableAudioBufferListPointer(outOutput)
            for b in outList { if let d = b.mData { memset(d, 0, Int(b.mDataByteSize)) } }
        }) == noErr, let procID else { return false }
        ioProcID = procID
        return AudioDeviceStart(agg, procID) == noErr
    }

    private func stop() {
        if let ioProcID {
            AudioDeviceStop(aggregateID, ioProcID)
            AudioDeviceDestroyIOProcID(aggregateID, ioProcID)
        }
        ioProcID = nil
        if aggregateID != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(aggregateID) }
        aggregateID = AudioObjectID(kAudioObjectUnknown)
        if tapID != kAudioObjectUnknown, #available(macOS 14.2, *) { AudioHardwareDestroyProcessTap(tapID) }
        tapID = AudioObjectID(kAudioObjectUnknown)
        isRunning = false
    }

    // MARK: - Fil audio

    private func process(_ input: UnsafePointer<AudioBufferList>) {
        let list = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        guard let buf = list.first, let data = buf.mData else { return }
        let channels = max(1, Int(buf.mNumberChannels))
        let count = Int(buf.mDataByteSize) / MemoryLayout<Float>.size / channels
        let src = data.bindMemory(to: Float.self, capacity: count * channels)
        for f in 0..<count {
            var v: Float = 0
            for c in 0..<channels { v += src[f * channels + c] }
            ring[ringPos] = v / Float(channels)
            ringPos += 1
            if ringPos == n { ringPos = 0; analyze() }
        }
    }

    private func analyze() {
        let now = CFAbsoluteTimeGetCurrent()
        guard now - lastPost > 0.05, let fft else { return }
        lastPost = now
        let samples = vDSP.multiply(ring, window)
        var real = [Float](repeating: 0, count: n / 2), imag = [Float](repeating: 0, count: n / 2)
        var mags = [Float](repeating: 0, count: n / 2)
        real.withUnsafeMutableBufferPointer { rp in
            imag.withUnsafeMutableBufferPointer { ip in
                var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                samples.withUnsafeBufferPointer { sp in
                    sp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: n / 2) {
                        vDSP_ctoz($0, 2, &split, 1, vDSP_Length(n / 2))
                    }
                }
                fft.forward(input: split, output: &split)
                vDSP.absolute(split, result: &mags)
            }
        }
        // Bandes logarithmiques de ~60 Hz à ~14 kHz.
        let edges: [Float] = [60, 160, 400, 1000, 2500, 6000, 14000]
        let binHz = sampleRate / Float(n)
        var levels = [Float](repeating: 0, count: Self.bands)
        for b in 0..<Self.bands {
            let lo = max(1, Int(edges[b] / binHz)), hi = max(lo + 1, min(n / 2, Int(edges[b + 1] / binHz)))
            var sum: Float = 0
            for k in lo..<hi { sum += mags[k] }
            // Compensation des aigus, moins énergétiques.
            levels[b] = sum / Float(hi - lo) * (1 + Float(b) * 0.55)
        }
        // Gain automatique : suit le maximum récent, redescend lentement.
        let maxNow = levels.max() ?? 0
        peak = max(maxNow, peak * 0.995, 0.02)
        for b in 0..<Self.bands {
            let v = min(1, sqrt(levels[b] / peak))
            smoothed[b] = v > smoothed[b] ? v : smoothed[b] * 0.72 + v * 0.28
        }
        let out = smoothed
        DispatchQueue.main.async { NotificationCenter.default.post(name: .audioLevels, object: out) }
    }
}
