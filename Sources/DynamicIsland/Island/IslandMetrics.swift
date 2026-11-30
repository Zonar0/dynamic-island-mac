import AppKit

/// Échelles de l'île : toutes les dimensions passent par `S(…)` (contenu et hauteur) ou `W(…)` (largeur).
/// En mode automatique, elles suivent la taille de l'écran ; sinon, les valeurs choisies dans les réglages.
enum IslandMetrics {
    /// Échelle du contenu et des hauteurs.
    nonisolated(unsafe) static var scale: CGFloat = 1
    /// Échelle des largeurs (indépendante en mode manuel).
    nonisolated(unsafe) static var widthScale: CGFloat = 1

    /// Référence : MacBook Air 13" (1470 × 956 pt).
    static let referenceWidth: CGFloat = 1470
    static let referenceHeight: CGFloat = 956

    /// Échelle automatique : d'après la largeur, sans dépasser ce que permet la hauteur (écrans 4:3, iPad…).
    static func autoScale(for screen: NSScreen) -> CGFloat {
        let w = screen.frame.width / referenceWidth
        let h = screen.frame.height / (referenceHeight * 0.85)
        return min(1.5, max(0.7, min(w, h)))
    }
}

/// Met une dimension (contenu, hauteur) de l'île à l'échelle.
@inline(__always) func S(_ v: CGFloat) -> CGFloat { v * IslandMetrics.scale }
/// Met une largeur de l'île à l'échelle.
@inline(__always) func W(_ v: CGFloat) -> CGFloat { v * IslandMetrics.widthScale }
/// Largeur de l'île ouverte : réglable, mais jamais trop étroite pour son contenu ni plus large que l'écran.
@inline(__always) func EW(_ v: CGFloat, screenWidth: CGFloat, factor: CGFloat = 1) -> CGFloat {
    min(max(W(v) * factor, S(v)), screenWidth - 16)
}
