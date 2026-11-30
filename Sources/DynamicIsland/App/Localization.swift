import Foundation

/// Traduction de l'interface dans la langue du Mac.
///
/// Les textes du code sont écrits en français et servent de clés. `L("Batterie à {0} %", niveau)` cherche la
/// traduction dans `<langue>.lproj/Localizable.strings` (anglais, espagnol, allemand, italien…) puis remplace
/// `{0}`, `{1}`… par les valeurs. Sans traduction (Mac en français), le texte français est utilisé tel quel.
func L(_ key: String, _ args: Any...) -> String {
    var s = Bundle.main.localizedString(forKey: key, value: key, table: nil)
    for (i, a) in args.enumerated() {
        s = s.replacingOccurrences(of: "{\(i)}", with: "\(a)")
    }
    return s
}

enum AppLanguage {
    /// Langue d'interface retenue par macOS pour l'app (« fr », « en », « es »…).
    static var code: String { Bundle.main.preferredLocalizations.first ?? "fr" }
    static var locale: Locale { Locale(identifier: code) }
}
