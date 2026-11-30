import AVFoundation

/// Lecture des notifications à voix haute.
///
/// La voix est synthétisée en mémoire puis jouée par Dynamic Island elle-même (AVAudioEngine) : elle n'est
/// donc jamais atténuée quand la musique est baissée (l'atténuation touche toutes les autres apps), et on sait
/// exactement quand elle se termine pour rétablir le son.
@MainActor
final class Speaker {
    static let shared = Speaker()

    /// Apps de messagerie (option « messages uniquement »), reconnues par leur nom affiché.
    static let messagingApps = ["messages", "whatsapp", "telegram", "signal", "discord", "messenger", "slack",
                                "teams", "microsoft teams", "instagram", "snapchat", "mail", "outlook", "skype", "wechat", "line", "viber"]

    private let synth = AVSpeechSynthesizer()
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private var connectedFormat: AVAudioFormat?
    private var queue: [String] = []
    private(set) var isSpeaking = false
    private var pendingBuffers = 0
    private var writingDone = false
    private var safetyWork: DispatchWorkItem?

    private init() {
        engine.attach(player)
        // Diagnostic local : « com.dynamicisland.debug.speak » fait parler l'île et journalise l'atténuation.
        DistributedNotificationCenter.default().addObserver(forName: Notification.Name("com.dynamicisland.debug.speak"), object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                Speaker.shared.speak(app: L("Messages"), title: L("Test"), body: L("Ceci est un test de la lecture à voix haute avec la musique baissée."), force: true)
                for t in [0.8, 7.0, 9.0] {
                    DispatchQueue.main.asyncAfter(deadline: .now() + t) {
                        let v = SoftwareVolume.shared
                        Self.log("t=\(t) speaking=\(Speaker.shared.isSpeaking) ducking=\(v.ducking) tap=\(v.isActive) err=\(v.lastError ?? "-")")
                    }
                }
            }
        }
    }

    private static func log(_ s: String) {
        let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/DynamicIsland/speech.log")
        let line = "\(Date()) \(s)\n"
        if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close() }
        else { try? line.write(to: url, atomically: true, encoding: .utf8) }
    }

    func speak(app: String, title: String, body: String, force: Bool = false) {
        let s = AppSettings.shared
        guard s.readNotificationsAloud || force else { return }
        if !force && s.readAloudMessagesOnly && !Self.messagingApps.contains(app.lowercased()) { return }
        var parts: [String] = []
        if !app.isEmpty && app != title { parts.append(app) }
        if !title.isEmpty { parts.append(title) }
        if !body.isEmpty { parts.append(body) }
        guard !parts.isEmpty else { return }
        queue.append(parts.joined(separator: ". "))
        if !isSpeaking { next() }
    }

    func stop() {
        queue.removeAll()
        synth.stopSpeaking(at: .immediate)
        player.stop()
        finish()
    }

    // MARK: - Lecture

    private func next() {
        guard !queue.isEmpty else { finish(); return }
        let text = queue.removeFirst()
        let s = AppSettings.shared
        isSpeaking = true
        pendingBuffers = 0
        writingDone = false
        // Musique / vidéo baissées pendant la voix.
        if s.duckDuringSpeech { SoftwareVolume.shared.setDucking(true, level: Float(s.duckLevel)) }

        let u = AVSpeechUtterance(string: text)
        let lang = AVSpeechSynthesisVoice.currentLanguageCode()
        u.voice = AVSpeechSynthesisVoice(language: AVSpeechSynthesisVoice.currentLanguageCode())
        u.rate = Float(s.readAloudRate)
        u.volume = 1

        // Filet de sécurité : jamais plus de 30 s de son baissé.
        safetyWork?.cancel()
        let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.stop() } }
        safetyWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 30, execute: w)

        synth.write(u) { [weak self] buffer in
            guard let pcm = buffer as? AVAudioPCMBuffer else { return }
            let copy = pcm.frameLength > 0 ? Self.toFloat(pcm) : nil
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if let copy { self.play(copy) } else { self.writingDone = true; self.checkDone() }
                }
            }
        }
    }

    private func play(_ buffer: AVAudioPCMBuffer) {
        if connectedFormat != buffer.format {
            engine.stop()
            engine.disconnectNodeOutput(player)
            engine.connect(player, to: engine.mainMixerNode, format: buffer.format)
            connectedFormat = buffer.format
        }
        if !engine.isRunning {
            do { try engine.start() } catch { Self.log("engine: \(error)"); stop(); return }
        }
        pendingBuffers += 1
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.pendingBuffers -= 1
                    self.checkDone()
                }
            }
        }
        if !player.isPlaying { player.play() }
    }

    private func checkDone() {
        guard writingDone, pendingBuffers <= 0, isSpeaking else { return }
        if queue.isEmpty { finish() } else { next() }
    }

    private func finish() {
        safetyWork?.cancel()
        guard isSpeaking || SoftwareVolume.shared.ducking else { return }
        isSpeaking = false
        pendingBuffers = 0
        SoftwareVolume.shared.setDucking(false)
        // Libère la sortie audio quand la voix est terminée.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.isSpeaking else { return }
                self.player.stop()
                self.engine.stop()
            }
        }
    }

    /// Convertit les tampons de la synthèse (souvent entiers 16 bits) au format flottant attendu par le lecteur.
    private nonisolated static func toFloat(_ pcm: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        if pcm.format.commonFormat == .pcmFormatFloat32 && !pcm.format.isInterleaved { return pcm }
        guard let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: pcm.format.sampleRate,
                                      channels: pcm.format.channelCount, interleaved: false),
              let conv = AVAudioConverter(from: pcm.format, to: fmt),
              let out = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: pcm.frameLength) else { return nil }
        var fed = false
        var err: NSError?
        conv.convert(to: out, error: &err) { _, status in
            if fed { status.pointee = .noDataNow; return nil }
            fed = true
            status.pointee = .haveData
            return pcm
        }
        return err == nil && out.frameLength > 0 ? out : nil
    }
}
