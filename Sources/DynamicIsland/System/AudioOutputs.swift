import CoreAudio
import Foundation

/// Liste et sélection des sorties audio (TV, haut-parleurs du Mac, AirPods…).
struct AudioOutputDevice: Identifiable, Equatable {
    let id: AudioDeviceID
    let name: String
    let uid: String
    let transport: UInt32

    var symbol: String {
        let n = name.lowercased()
        if n.contains("airpods max") { return "airpodsmax" }
        if n.contains("airpods pro") { return "airpodspro" }
        if n.contains("airpods") { return "airpods" }
        switch transport {
        case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort: return "tv"
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: return "headphones"
        case kAudioDeviceTransportTypeAirPlay: return "airplayaudio"
        case kAudioDeviceTransportTypeBuiltIn: return "laptopcomputer"
        case kAudioDeviceTransportTypeUSB: return "cable.connector"
        default: return "speaker.wave.2"
        }
    }
}

enum AudioOutputs {
    private static func global(_ sel: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: sel, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }

    static func string(_ id: AudioObjectID, _ sel: AudioObjectPropertySelector) -> String? {
        var addr = global(sel)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &value) == noErr, let v = value else { return nil }
        return v.takeRetainedValue() as String
    }

    private static func hasOutput(_ id: AudioDeviceID) -> Bool {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreamConfiguration,
                                              mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(0)
        guard AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) == noErr, size > 0 else { return false }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 16)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, raw) == noErr else { return false }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) } > 0
    }

    /// Tous les appareils audio (entrée et sortie).
    static func allDeviceIDs() -> [AudioDeviceID] {
        var addr = global(kAudioHardwarePropertyDevices)
        var size = UInt32(0)
        AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size)
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids)
        return ids
    }

    static func list() -> [AudioOutputDevice] {
        var addr = global(kAudioHardwarePropertyDevices)
        var size = UInt32(0)
        AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size)
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids)
        return ids.compactMap { id in
            guard hasOutput(id), let name = string(id, kAudioObjectPropertyName),
                  let uid = string(id, kAudioDevicePropertyDeviceUID) else { return nil }
            // On masque les appareils agrégés privés (dont le nôtre).
            if uid.hasPrefix("DynamicIsland-") || name.hasPrefix("CADefaultDeviceAggregate") { return nil }
            var t = UInt32(0)
            var tSize = UInt32(4)
            var tAddr = global(kAudioDevicePropertyTransportType)
            AudioObjectGetPropertyData(id, &tAddr, 0, nil, &tSize, &t)
            if t == kAudioDeviceTransportTypeAggregate || t == kAudioDeviceTransportTypeVirtual && name.contains("Dynamic") { return nil }
            return AudioOutputDevice(id: id, name: name, uid: uid, transport: t)
        }
    }

    static var defaultOutputID: AudioDeviceID? {
        var addr = global(kAudioHardwarePropertyDefaultOutputDevice)
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id) == noErr, id != 0 else { return nil }
        return id
    }

    @discardableResult
    static func setDefault(_ id: AudioDeviceID) -> Bool {
        var dev = id
        let size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var a1 = global(kAudioHardwarePropertyDefaultOutputDevice)
        var a2 = global(kAudioHardwarePropertyDefaultSystemOutputDevice)
        let ok = AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a1, 0, nil, size, &dev) == noErr
        AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a2, 0, nil, size, &dev)
        return ok
    }
}

extension SystemVolume {
    static var defaultOutputUID: String? {
        AudioOutputs.defaultOutputID.flatMap { AudioOutputs.string($0, kAudioDevicePropertyDeviceUID) }
    }
}

/// Latence de la sortie audio (ce que macOS sait : appareil + flux + tampon + marge de sécurité).
/// Les TV ajoutent leur propre traitement d'image/son, non signalé : le décalage manuel le complète.
enum AudioLatency {
    static func currentOutputLatency() -> Double {
        guard let dev = AudioOutputs.defaultOutputID else { return 0 }
        func u32(_ sel: AudioObjectPropertySelector, _ obj: AudioObjectID = 0, scope: AudioObjectPropertyScope = kAudioDevicePropertyScopeOutput) -> UInt32 {
            var addr = AudioObjectPropertyAddress(mSelector: sel, mScope: scope, mElement: kAudioObjectPropertyElementMain)
            var v = UInt32(0)
            var size = UInt32(4)
            let target = obj == 0 ? dev : obj
            return AudioObjectGetPropertyData(target, &addr, 0, nil, &size, &v) == noErr ? v : 0
        }
        var rateAddr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyNominalSampleRate,
                                                  mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var rate = Float64(0)
        var rSize = UInt32(8)
        AudioObjectGetPropertyData(dev, &rateAddr, 0, nil, &rSize, &rate)
        guard rate > 0 else { return 0 }
        var frames = u32(kAudioDevicePropertyLatency) + u32(kAudioDevicePropertySafetyOffset) + u32(kAudioDevicePropertyBufferFrameSize)
        // Latence du premier flux de sortie.
        var sAddr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: kAudioDevicePropertyScopeOutput,
                                               mElement: kAudioObjectPropertyElementMain)
        var sSize = UInt32(0)
        if AudioObjectGetPropertyDataSize(dev, &sAddr, 0, nil, &sSize) == noErr, sSize >= 4 {
            var streams = [AudioStreamID](repeating: 0, count: Int(sSize) / 4)
            AudioObjectGetPropertyData(dev, &sAddr, 0, nil, &sSize, &streams)
            if let first = streams.first { frames += u32(kAudioStreamPropertyLatency, first, scope: kAudioObjectPropertyScopeGlobal) }
        }
        var seconds = Double(frames) / rate
        // Le volume logiciel (HDMI) ajoute un tampon de plus.
        if SoftwareVolume.shared.isActive { seconds += Double(u32(kAudioDevicePropertyBufferFrameSize)) / rate }
        return min(seconds, 1.0)
    }
}
