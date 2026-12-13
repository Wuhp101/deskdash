import SwiftUI

extension ReportSignal {
    var tint: Color {
        switch self {
        case .unknown: .secondary
        case .normal: Color(red: 0.32, green: 0.89, blue: 0.75)
        case .elevated: Color(red: 1, green: 0.76, blue: 0.38)
        case .high: Color(red: 1, green: 0.36, blue: 0.32)
        }
    }
}
