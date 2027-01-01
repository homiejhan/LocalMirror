import SwiftUI

/// A symbol, a title and a line of explanation. Both apps show their connection state this way.
struct LinkMessageView: View {
    let symbol: String
    let tint: Color
    let title: String
    let detail: String

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 52))
                .foregroundStyle(tint)
                .accessibilityHidden(true)
            Text(title).font(.title2.bold())
            Text(detail).foregroundStyle(.secondary).monospacedDigit()
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
    }
}

extension LinkPeer {
    var summary: String {
        guard let latency else { return route.rawValue }
        return "\(route.rawValue), \(String(format: "%.0f", max(latency * 1000, 1))) ms"
    }
}
