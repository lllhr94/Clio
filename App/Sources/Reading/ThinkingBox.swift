import SwiftUI

/// What the model thought before it answered.
/// While it thinks: a small window with the last three lines rolling by, so the person sees it is working
/// and on what. Afterwards: one quiet line "想了 N 字", opened with a tap.
struct ThinkingBox: View {
    let text: String
    var live = false
    var owner: String? = nil
    var reduced = false
    var showsOrb = true
    @State private var open = false
    @State private var scrollVisible = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var count: Int { text.count }

    var body: some View {
        let tier = RuntimeBudgetGovernor.shared.snapshot.tier
        let staticOrb = reduced || Ink.Motion.prefersReduced(reduceMotion) || tier == .critical
        let fps = staticOrb ? 0 : (tier == .conserve ? 18 : 30)
        let orbSize = ChatCellMetrics.disclosureHeaderHeight
        VStack(alignment: .leading, spacing: Ink.Space.s) {
            Button {
                guard !live else { return }
                withAnimation(Ink.Motion.settle) { open.toggle() }
                Haptics.tick(0.4)
            } label: {
                HStack(spacing: Ink.Space.s) {
                    if live {
                        if showsOrb {
                            ChatWorkOrbView(
                                mode: .thinking,
                                tint: ChatWorkOrbMotion.Mode.thinking.pigment,
                                visible: scrollVisible,
                                framesPerSecond: fps
                            )
                            .frame(width: orbSize, height: orbSize)
                            .accessibilityHidden(true)
                        } else {
                            Image(systemName: "brain")
                                .font(.system(size: Ink.Size.small, weight: .medium))
                        }
                        Text(ChatWorkFeedback.thinkingHeader(characterCount: count, owner: owner))
                            .font(Ink.footnote)
                            .foregroundStyle(Ink.inkSoft)
                    } else {
                        Image(systemName: "brain")
                            .font(.system(size: Ink.Size.small, weight: .medium))
                        Text(Words.t("沉吟") + "了 \(count) 字")
                            .font(Ink.footnote)
                        Image(systemName: "chevron.right")
                            .font(.system(size: Ink.Size.micro, weight: .semibold))
                            .rotationEffect(.degrees(open ? 90 : 0))
                    }
                    Spacer(minLength: 0)
                }
                .foregroundStyle(Ink.inkFaint)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(live ? "正在思考" : "思考了 \(count) 字，点开看")
            .onScrollVisibilityChange(threshold: 0.01) { visible in
                scrollVisible = visible
            }

            if live {
                Text(tail)
                    .font(.system(size: Ink.Size.small))
                    .foregroundStyle(Ink.inkSoft)
                    // Always three lines tall while it streams: a window that grew and shrank by a line with each
                    // token moved everything above it, since the chat keeps its bottom still.
                    .lineLimit(3, reservesSpace: true)
                    .frame(maxWidth: .infinity, alignment: .bottomLeading)
                    .padding(.horizontal, Ink.Space.m)
                    .padding(.vertical, Ink.Space.s)
                    .background(Ink.paperRaised, in: .rect(cornerRadius: Ink.Radius.small, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: Ink.Radius.small, style: .continuous).strokeBorder(Ink.rule.opacity(0.65), lineWidth: 0.5))
                    .mask(Ink.easedFadeGradient(color: .black, from: 0.35, to: 1, startPoint: .top, endPoint: .center))
                    // No animation on the text: thinking streams many times a second, and each fade stacked
                    // on the last left three blurred copies sliding about, and the chat stuttered under it.
                    .transaction { $0.animation = nil }
            } else if open {
                Text(text)
                    .font(.system(size: Ink.Size.small))
                    .foregroundStyle(Ink.inkSoft)
                    .textSelection(.enabled)
                    .padding(.leading, Ink.Space.m)
                    .overlay(alignment: .leading) {
                        Capsule().fill(Ink.rule).frame(width: 2)
                    }
                    .transition(.opacity)
            }
        }
    }

    /// The last few hundred characters, so the window shows the newest lines.
    private var tail: String {
        let cut = text.suffix(220)
        return cut.split(separator: "\n", omittingEmptySubsequences: true).suffix(3).joined(separator: "\n")
    }
}

/// The companion's 心绪 before it spoke (see `Pulse`): folded to one line with how it feels,
/// opened to the four pools. While it is being written, the newest lines show.
struct PulseBox: View {
    let text: String
    var live = false
    /// Whose: its 性格 names the block (心绪 / 沉思 / 念头) and gives the mark.
    var temper: Temper = .warm

    private var name: String { temper.blockName ?? "心绪" }
    @State private var open = false

    var body: some View {
        VStack(alignment: .leading, spacing: Ink.Space.s) {
            Button {
                guard !live else { return }
                withAnimation(Ink.Motion.settle) { open.toggle() }
                Haptics.tick(0.4)
            } label: {
                HStack(spacing: Ink.Space.s) {
                    Text(temper.symbol).font(.system(size: Ink.Size.small))
                    Text(live ? name : (Pulse.vibe(text).map { "\(name) · \($0)" } ?? name))
                        .font(Ink.footnote)
                        .lineLimit(1)
                    if !live {
                        Image(systemName: "chevron.right")
                            .font(.system(size: Ink.Size.micro, weight: .semibold))
                            .rotationEffect(.degrees(open ? 90 : 0))
                    }
                    Spacer(minLength: 0)
                }
                .foregroundStyle(Ink.accent.opacity(0.85))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(live ? "正在写\(name)" : "\(name)，点开看")

            if live || open {
                Text(live ? tail : text)
                    .font(.system(size: Ink.Size.small))
                    .foregroundStyle(Ink.inkSoft)
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, Ink.Space.m)
                    .padding(.vertical, Ink.Space.s)
                    .background(Ink.accentWash, in: .rect(cornerRadius: Ink.Radius.small, style: .continuous))
                    .transition(.opacity)
            }
        }
    }

    private var tail: String {
        text.split(separator: "\n", omittingEmptySubsequences: true).suffix(4).joined(separator: "\n")
    }
}
