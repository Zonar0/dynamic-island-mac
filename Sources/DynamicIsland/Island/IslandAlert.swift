import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Bouton d'une alerte interactive.
struct AlertAction: Identifiable, Equatable {
    enum Role { case normal, primary, accept, decline }
    let id: String
    let title: String
    var symbol: String?
    var role: Role = .normal
    /// Garde l'alerte ouverte après l'appui (ex. « Répondre » qui affiche le champ de saisie).
    var keepsOpen = false
    let perform: @MainActor () -> Void

    static func == (a: AlertAction, b: AlertAction) -> Bool { a.id == b.id && a.title == b.title }
}

/// Alerte interactive affichée dans l'île : notification d'app, appel, capture d'écran, AirDrop…
struct IslandAlert: Equatable {
    let id: String
    var title: String
    var subtitle: String
    var symbol: String = "bell.badge.fill"
    var color: Color = .yellow
    /// Icône de l'app (identifiant ou nom) à la place du symbole.
    var appBundleID: String?
    var appName: String?
    /// Vignette (capture d'écran) qu'on peut glisser vers une app.
    var fileURL: URL?
    var actions: [AlertAction] = []
    /// Clic sur l'alerte (ouvrir l'app…).
    var onTap: (@MainActor () -> Void)?
    /// Réponse rapide (Messages) : envoie le texte saisi.
    var onReply: (@MainActor (String) -> Void)?

    static func == (a: IslandAlert, b: IslandAlert) -> Bool {
        a.id == b.id && a.title == b.title && a.subtitle == b.subtitle && a.actions == b.actions && a.fileURL == b.fileURL
    }

    var isRich: Bool { !actions.isEmpty || fileURL != nil || onReply != nil }
}

/// Icône d'une app retrouvée par identifiant ou par nom.
enum AppIcon {
    @MainActor static func image(bundleID: String?, name: String?) -> NSImage? {
        if let bundleID, !bundleID.isEmpty { return SourceBadge.icon(for: bundleID) }
        guard let url = appURL(named: name) else { return nil }
        return NSWorkspace.shared.icon(forFile: url.path)
    }

    static func appURL(named name: String?) -> URL? {
        guard let name, !name.isEmpty else { return nil }
        if let running = NSWorkspace.shared.runningApplications.first(where: { $0.localizedName == name }), let url = running.bundleURL {
            return url
        }
        for dir in ["/Applications", "/System/Applications", "/System/Applications/Utilities", "\(NSHomeDirectory())/Applications"] {
            let url = URL(fileURLWithPath: dir).appendingPathComponent("\(name).app")
            if FileManager.default.fileExists(atPath: url.path) { return url }
        }
        return nil
    }

    /// Ouvre (ou ramène au premier plan) l'app qui a envoyé la notification.
    static func open(named name: String?) {
        if let name, let running = NSWorkspace.shared.runningApplications.first(where: { $0.localizedName == name }) {
            running.activate()
            if let url = running.bundleURL { NSWorkspace.shared.openApplication(at: url, configuration: .init()) }
        } else if let url = appURL(named: name) {
            NSWorkspace.shared.openApplication(at: url, configuration: .init())
        }
    }
}

/// Vue d'une alerte interactive.
struct AlertHUDView: View {
    @ObservedObject var vm: IslandViewModel
    let alert: IslandAlert
    @StateObject private var replying = UIBox(false)
    @StateObject private var text = UIBox("")

    var body: some View {
        VStack(alignment: .leading, spacing: S(7)) {
            HStack(spacing: S(10)) {
                leading
                VStack(alignment: .leading, spacing: S(1)) {
                    Text(alert.title).font(.system(size: S(13), weight: .bold)).lineLimit(1)
                    Text(alert.subtitle).font(.system(size: S(11))).foregroundStyle(.white.opacity(0.65)).lineLimit(2)
                }
                Spacer(minLength: S(0))
            }
            .contentShape(Rectangle())
            .onTapGesture {
                guard let tap = alert.onTap else { return }
                tap()
                vm.dismissHUD()
            }
            if replying.value {
                HStack(spacing: S(6)) {
                    TextField("", text: $text.value, prompt: Text("Réponse…").foregroundStyle(.white.opacity(0.35)))
                        .textFieldStyle(.plain)
                        .font(.system(size: S(12), weight: .medium))
                        .foregroundStyle(.white)
                        .onSubmit(send)
                        .padding(.horizontal, S(8)).padding(.vertical, S(5))
                        .background(RoundedRectangle(cornerRadius: S(8)).fill(Color.white.opacity(0.1)))
                    Button(action: send) {
                        Image(systemName: "arrow.up.circle.fill").font(.system(size: S(20)))
                            .foregroundStyle(text.value.isEmpty ? Color.white.opacity(0.3) : Color.blue)
                    }
                    .buttonStyle(PressableStyle())
                    .disabled(text.value.isEmpty)
                }
            } else if !alert.actions.isEmpty || alert.onReply != nil {
                HStack(spacing: S(6)) {
                    if alert.onReply != nil {
                        button(AlertAction(id: "reply", title: L("Répondre"), symbol: "arrowshape.turn.up.left.fill", role: .primary, keepsOpen: true) {
                            replying.value = true
                            vm.holdHUD = true
                        })
                    }
                    ForEach(alert.actions) { button($0) }
                    Spacer(minLength: S(0))
                }
            }
        }
        .padding(.top, vm.isNotch ? vm.compactHeight * 0.35 : 0)
    }

    @ViewBuilder private var leading: some View {
        if let url = alert.fileURL {
            ScreenshotThumb(url: url)
        } else if let icon = AppIcon.image(bundleID: alert.appBundleID, name: alert.appName) {
            Image(nsImage: icon).resizable().frame(width: S(28), height: S(28))
        } else {
            Image(systemName: alert.symbol)
                .font(.system(size: S(18), weight: .semibold))
                .foregroundStyle(alert.color)
                .frame(width: S(28))
        }
    }

    private func send() {
        let t = text.value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        alert.onReply?(t)
        text.value = ""
        replying.value = false
        vm.holdHUD = false
        vm.endEditing()
        vm.dismissHUD()
    }

    private func button(_ a: AlertAction) -> some View {
        let (bg, fg): (Color, Color) = {
            switch a.role {
            case .accept: return (.green, .white)
            case .decline: return (.red, .white)
            case .primary: return (.white, .black)
            case .normal: return (Color.white.opacity(0.14), .white)
            }
        }()
        return Button {
            a.perform()
            if !a.keepsOpen { vm.dismissHUD() }
        } label: {
            HStack(spacing: S(4)) {
                if let s = a.symbol { Image(systemName: s).font(.system(size: S(10), weight: .bold)) }
                Text(a.title).font(.system(size: S(11), weight: .semibold))
            }
            .foregroundStyle(fg)
            .padding(.horizontal, S(10)).padding(.vertical, S(5))
            .background(Capsule().fill(bg))
        }
        .buttonStyle(PressableStyle())
    }
}

/// Vignette d'une capture d'écran, à glisser directement dans une app.
struct ScreenshotThumb: View {
    let url: URL
    var body: some View {
        Group {
            if let img = NSImage(contentsOf: url) {
                Image(nsImage: img).resizable().aspectRatio(contentMode: .fill)
            } else {
                Color.white.opacity(0.1)
            }
        }
        .frame(width: S(54), height: S(36))
        .clipShape(RoundedRectangle(cornerRadius: S(5), style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: S(5)).stroke(.white.opacity(0.25), lineWidth: 1))
        .onDrag { NSItemProvider(contentsOf: url) ?? NSItemProvider() }
        .help("Glissez la capture vers une app")
    }
}
