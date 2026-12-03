import SwiftUI

struct ChatFreeModeBadge: View {
    var body: some View {
        Text(Grant.Preset.free.title)
            .font(.system(size: Ink.Size.micro, weight: .semibold))
            .foregroundStyle(Ink.warn)
            .padding(.horizontal, Ink.Space.xs)
            .padding(.vertical, Ink.Space.xs)
            .background(Ink.warn.opacity(0.14), in: .capsule)
            .fixedSize()
    }
}
