import SarrioKit
import SwiftUI
import UIKit

/// Colores de los repartos del diseñador (los mismos en el mapa y en las barras).
private func rgb(_ r: Double, _ g: Double, _ b: Double) -> UIColor { UIColor(red: r, green: g, blue: b, alpha: 1) }

extension WayKind {
    var uiColor: UIColor {
        switch self {
        case .path: rgb(0.33, 0.56, 0.36)
        case .track: rgb(0.66, 0.51, 0.31)
        case .lane: rgb(0.52, 0.56, 0.63)
        case .road: rgb(0.36, 0.37, 0.42)
        case .steps: rgb(0.55, 0.40, 0.66)
        case .viaFerrata: rgb(0.78, 0.22, 0.24)
        case .offTrail: rgb(0.88, 0.66, 0.18)
        }
    }

    var color: Color { Color(uiColor: uiColor) }
}

extension Surface {
    var uiColor: UIColor {
        switch self {
        case .paved: rgb(0.42, 0.45, 0.52)
        case .gravel: rgb(0.75, 0.64, 0.45)
        case .dirt: rgb(0.58, 0.40, 0.26)
        case .grass: rgb(0.40, 0.66, 0.34)
        case .rock: rgb(0.62, 0.60, 0.58)
        case .unknown: rgb(0.78, 0.78, 0.80)
        }
    }

    var color: Color { Color(uiColor: uiColor) }
}

extension Optional where Wrapped == TrailDifficulty {
    var uiColor: UIColor {
        switch self {
        case .none: rgb(0.78, 0.78, 0.80)
        case .t1?: rgb(0.40, 0.68, 0.38)
        case .t2?: rgb(0.78, 0.74, 0.28)
        case .t3?: rgb(0.94, 0.58, 0.20)
        case .t4?: rgb(0.88, 0.30, 0.18)
        case .t5?: rgb(0.66, 0.12, 0.16)
        case .t6?: rgb(0.25, 0.10, 0.12)
        }
    }

    var color: Color { Color(uiColor: uiColor) }

    var label: String { self?.code ?? "Sin dato" }
}

/// Rojo de los caminos privados (en el mapa y en los avisos).
enum DesignerPalette {
    static let restricted = UIColor(red: 0.89, green: 0.26, blue: 0.27, alpha: 1)
}
