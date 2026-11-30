import Accelerate
import AppKit
import CoreAudio

/// Volume logiciel pour les sorties dont macOS ne règle pas le volume (TV / écran en HDMI).
///
/// Principe (macOS 14.2+, sans pilote) : un « process tap » capte tout le son du système en le coupant
/// à la source, puis un appareil agrégé privé le renvoie vers la sortie HDMI en appliquant un gain.
/// À 100 %, tout est démonté : le son repasse directement, sans aucune latence ajoutée.
final class SoftwareVolume: @unchecked Sendable {
    static let shared = SoftwareVolume()

    /// Niveau 0…1 choisi par l'utilisateur (persistant).
    private(set) var level: Float {
        didSet { UserDefaults.standard.set(level, forKey: "softwareVolumeLevel") }
    }
    /// Gain appliqué dans le fil audio (courbe perceptive).
    private var gain: Float = 1
    /// Atténuation temporaire des autres apps (voix des notifications) : 1 = aucune.
    private var duck: Float = 1
    /// Gain réellement appliqué au dernier tampon (rampe sans clic vers gain × duck).
    private var appliedGain: Float = 1
    private(set) var ducking = false
    private var duckReleaseWork: DispatchWorkItem?

    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?
    private var activeDeviceUID: String?
    private let ioQueue = DispatchQueue(label: "dynamicisland.softvolume.io", qos: .userInteractive)
    private var listening = false

    var isActive: Bool { ioProcID != nil }
    var lastError: String?

    private init() {
        let stored = UserDefaults.standard.object(forKey: "softwareVolumeLevel") as? Float
        level = stored ?? 1
        gain = Self.curve(level)
    }

    private static func curve(_ v: Float) -> Float { v * v }

    // MARK: - Autorisation « Enregistrement audio du système » (SPI TCC, comme l'exemple AudioCap d'Apple-dev)

    private typealias PreflightFn = @convention(c) (CFString, CFDictionary?) -> Int
    private typealias RequestFn = @convention(c) (CFString, CFDictionary?, @escaping @convention(block) (Bool) -> Void) -> Void
    private static let tcc = dlopen("/System/Library/PrivateFrameworks/TCC.framework/Versions/A/TCC", RTLD_NOW)
    private static let preflight: PreflightFn? = {
        guard let tcc, let p = dlsym(tcc, "TCCAccessPreflight") else { return nil }
        return unsafeBitCast(p, to: PreflightFn.self)
    }()
    private static let request: RequestFn? = {
        guard let tcc, let p = dlsym(tcc, "TCCAccessRequest") else { return nil }
        return unsafeBitCast(p, to: RequestFn.self)
    }()

    /// 0 = autorisé, 1 = refusé, autre = pas encore demandé.
    static var permissionStatus: Int { preflight?("kTCCServiceAudioCapture" as CFString, nil) ?? 2 }

    static func requestPermission(_ completion: @escaping (Bool) -> Void) {
        guard let request else { completion(false); return }
        request("kTCCServiceAudioCapture" as CFString, nil) { granted in
            DispatchQueue.main.async { completion(granted) }
        }
    }

    // MARK: - API

    /// Applique un niveau ; monte ou démonte le tap si nécessaire. `completion(ok)` sur le fil principal.
    func setLevel(_ value: Float, completion: @escaping (Bool) -> Void) {
        level = max(0, min(1, value))
        gain = Self.curve(level)
        apply(completion: completion)
    }

    /// À appeler au lancement et quand la sortie audio change.
    func refresh() {
        installDefaultDeviceListener()
        apply { _ in }
    }

    private func apply(completion: @escaping (Bool) -> Void) {
        let needed = ducking
            || (level < 0.999 && MainActor.assumeIsolated { AppSettings.shared.softwareVolumeForHDMI } && !SystemVolume.canSetVolume)
        guard needed else {
            stop()
            completion(true)
            return
        }
        let uid = SystemVolume.defaultOutputUID
        if isActive && uid == activeDeviceUID { completion(true); return }

        let go = { [weak self] in
            guard let self else { return }
            self.stop()
            let ok = self.startTap()
            completion(ok)
        }
        switch Self.permissionStatus {
        case 0: go()
        case 1:
            lastError = L("Accès « Enregistrement audio » refusé.")
            completion(false)
        default:
            Self.requestPermission { granted in
                if granted { go() } else {
                    self.lastError = L("Accès « Enregistrement audio » refusé.")
                    completion(false)
                }
            }
        }
    }

    /// Baisse (ou rétablit) le son de toutes les autres apps ; le son de Dynamic Island (voix) n'est pas touché.
    func setDucking(_ on: Bool, level duckLevel: Float = 0.25) {
        duckReleaseWork?.cancel()
        if on {
            duck = max(0.02, min(1, duckLevel))
            guard !ducking else { return }
            ducking = true
            if !isActive { appliedGain = gain }
            apply { _ in }
        } else {
            guard ducking else { return }
            duck = 1
            // On laisse la rampe remonter le son avant de démonter le tap.
            let w = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.ducking = false
                self.apply { _ in }
            }
            duckReleaseWork = w
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: w)
        }
    }

    func stop() {
        if let ioProcID {
            AudioDeviceStop(aggregateID, ioProcID)
            AudioDeviceDestroyIOProcID(aggregateID, ioProcID)
        }
        ioProcID = nil
        if aggregateID != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(aggregateID) }
        aggregateID = AudioObjectID(kAudioObjectUnknown)
        if tapID != kAudioObjectUnknown, #available(macOS 14.2, *) { AudioHardwareDestroyProcessTap(tapID) }
        tapID = AudioObjectID(kAudioObjectUnknown)
        activeDeviceUID = nil
    }

    // MARK: - Mise en place du tap

    private func startTap() -> Bool {
        guard #available(macOS 14.2, *) else { lastError = L("macOS 14.2 requis."); return false }
        guard let outputUID = SystemVolume.defaultOutputUID else { lastError = L("Sortie audio introuvable."); return false }

        // On exclut notre propre processus (sinon on capterait notre propre sortie).
        var excluded: [AudioObjectID] = []
        if let me = Self.processObject(pid: ProcessInfo.processInfo.processIdentifier) { excluded.append(me) }

        let desc = CATapDescription(stereoGlobalTapButExcludeProcesses: excluded)
        desc.name = "Dynamic Island – volume logiciel"
        desc.isPrivate = true
        desc.muteBehavior = .mutedWhenTapped
        var tap = AudioObjectID(kAudioObjectUnknown)
        var err = AudioHardwareCreateProcessTap(desc, &tap)
        guard err == noErr else { lastError = L("Création du tap impossible ({0}).", err); return false }
        tapID = tap

        let aggDesc: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Dynamic Island Volume",
            kAudioAggregateDeviceUIDKey: "DynamicIsland-SoftVolume-\(UUID().uuidString)",
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapDriftCompensationKey: true,
                kAudioSubTapUIDKey: desc.uuid.uuidString,
            ]],
        ]
        var agg = AudioObjectID(kAudioObjectUnknown)
        err = AudioHardwareCreateAggregateDevice(aggDesc as CFDictionary, &agg)
        guard err == noErr else { lastError = L("Appareil agrégé impossible ({0}).", err); stop(); return false }
        aggregateID = agg

        var procID: AudioDeviceIOProcID?
        err = AudioDeviceCreateIOProcIDWithBlock(&procID, agg, ioQueue) { [unowned self] _, inInput, _, outOutput, _ in
            self.render(input: inInput, output: outOutput)
        }
        guard err == noErr, let procID else { lastError = L("IOProc impossible ({0}).", err); stop(); return false }
        ioProcID = procID
        err = AudioDeviceStart(agg, procID)
        guard err == noErr else { lastError = L("Démarrage audio impossible ({0}).", err); stop(); return false }
        activeDeviceUID = outputUID
        lastError = nil
        return true
    }

    /// Fil audio temps réel : copie le son capté vers la sortie en appliquant le gain.
    private func render(input: UnsafePointer<AudioBufferList>, output: UnsafeMutablePointer<AudioBufferList>) {
        let inList = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        let outList = UnsafeMutableAudioBufferListPointer(output)
        // Rampe douce vers le gain cible (pas de clic quand la voix commence / finit).
        let target = gain * duck
        let start = appliedGain
        let maxStep: Float = 0.12
        let end = abs(target - start) <= maxStep ? target : start + (target > start ? maxStep : -maxStep)
        appliedGain = end
        for i in 0..<outList.count {
            let outBuf = outList[i]
            guard let outData = outBuf.mData else { continue }
            let outSamples = Int(outBuf.mDataByteSize) / MemoryLayout<Float>.size
            let out = outData.bindMemory(to: Float.self, capacity: outSamples)
            guard inList.count > 0 else { memset(outData, 0, Int(outBuf.mDataByteSize)); continue }
            let inBuf = inList[min(i, inList.count - 1)]
            guard let inData = inBuf.mData else { memset(outData, 0, Int(outBuf.mDataByteSize)); continue }
            let inSamples = Int(inBuf.mDataByteSize) / MemoryLayout<Float>.size
            let src = inData.bindMemory(to: Float.self, capacity: inSamples)
            let cin = max(1, Int(inBuf.mNumberChannels)), cout = max(1, Int(outBuf.mNumberChannels))
            if cin == cout {
                let n = min(inSamples, outSamples)
                var g0 = start
                var step = n > 0 ? (end - start) / Float(n) : 0
                vDSP_vrampmul(src, 1, &g0, &step, out, 1, vDSP_Length(n))
                if n < outSamples { memset(out + n, 0, (outSamples - n) * MemoryLayout<Float>.size) }
            } else {
                // Nombre de canaux différent (ex. stéréo → HDMI 8 canaux) : on répartit trame par trame.
                let frames = min(inSamples / cin, outSamples / cout)
                memset(outData, 0, Int(outBuf.mDataByteSize))
                for f in 0..<frames {
                    let g = start + (end - start) * Float(f) / Float(max(1, frames))
                    for c in 0..<min(cin, cout) { out[f * cout + c] = src[f * cin + c] * g }
                }
            }
        }
    }

    // MARK: - Utilitaires

    static func processObject(pid: pid_t) -> AudioObjectID? {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        var pidVar = pid
        var obj = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let st = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr,
                                            UInt32(MemoryLayout<pid_t>.size), &pidVar, &size, &obj)
        return st == noErr && obj != kAudioObjectUnknown ? obj : nil
    }

    private func installDefaultDeviceListener() {
        guard !listening else { return }
        listening = true
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, DispatchQueue.main) { [weak self] _, _ in
            // Nouvelle sortie : on démonte et on remonte si besoin (ex. retour sur la TV).
            self?.stop()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self?.apply { _ in } }
        }
    }
}
