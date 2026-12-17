import SoulseekCore
import SwiftUI

struct ConnectionStatusPill: View {
    let state: ConnectionState
    var onTap: (() -> Void)? = nil

    private var color: Color {
        switch state {
        case .connected: return .green
        case .connecting, .authenticating, .reconnecting: return .orange
        case .disconnected: return .secondary
        case .error: return .red
        }
    }

    var body: some View {
        Button {
            onTap?()
        } label: {
            HStack(spacing: 6) {
                Circle()
                    .fill(color)
                    .frame(width: 8, height: 8)
                Text(state.statusText)
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(color.opacity(0.14), in: Capsule())
            .foregroundStyle(color)
        }
        .buttonStyle(.plain)
    }
}

enum Formatters {
    static func byteCount(_ bytes: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(clamping: bytes), countStyle: .file)
    }

    static func speed(_ bytesPerSecond: Double) -> String {
        guard bytesPerSecond > 0 else { return "" }
        let formatted = ByteCountFormatter.string(fromByteCount: Int64(bytesPerSecond), countStyle: .file)
        return "\(formatted)/s"
    }

    static func duration(_ seconds: UInt32) -> String {
        let mins = seconds / 60
        let secs = seconds % 60
        return String(format: "%d:%02d", mins, secs)
    }

    static func timeInterval(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite && seconds >= 0 else { return "0:00" }
        let total = Int(seconds)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
