import AppKit
import QuartzCore
import SwiftUI

// Pieces the lists under the track map share (the sector leaderboard, team radio)

/// A solid team badge of one width, so the names in a list line up (the extension's lists)
struct ListBadge: View {
    let tla: String
    let colorHex: String
    var width: CGFloat = 40
    var size: CGFloat = 11.5

    var body: some View {
        Text(tla)
            .font(.f1(size: size, weight: .bold))
            .tracking(0.3)
            .lineLimit(1)
            .foregroundStyle(Theme.isLight(colorHex) ? .black : .white)
            .frame(width: width, height: 19)
            .background(Color(hex: colorHex).gradient, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
    }
}
