import SwiftUI

// The tokens page's money line (config `tokens.prices`, Sources/deskdash/TokenCost.swift): what the day's and the
// month's tokens would cost at the prices the owner set. Only with prices; an estimate, and says so.

struct CostLine: View {
    let tokens: WidgetFeed.Tokens
    let cost: WidgetFeed.Tokens.Cost
    var size: CGFloat = 13
    /// The small size: the amounts alone, "≈$4.20 · $96 mo".
    var compact = false

    /// Agents that used tokens today but have no price: the estimate leaves them out, so name the ones it covers.
    private var partial: Bool {
        tokens.byAgent.contains { $0.value > 0 && !cost.agents.contains($0.key) }
    }

    private static func usd(_ x: Double) -> String { Meter.amount(x, unit: "USD") }

    var body: some View {
        // The widest that fits: the caption (naming the agents priced, when some are not), the words, the amounts.
        Group {
            if compact {
                line(caption: false, words: false)
            } else {
                ViewThatFits(in: .horizontal) {
                    line(caption: true, words: true)
                    line(caption: false, words: true)
                    line(caption: false, words: false)
                }
            }
        }
        .monospacedDigit()
        .lineLimit(1)
    }

    private func line(caption: Bool, words: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            if caption {
                let covered = cost.agents.map { $0 == "codex" ? "CHATGPT" : $0.uppercased() }.joined(separator: "+")
                Caption(Words.t("EST. COST", "估計花費") + (partial ? " · " + covered : ""), size: size * 0.65)
            }
            Text("≈" + Self.usd(cost.today)).font(.dash(size)).foregroundStyle(Palette.text)
            Text(words ? Words.t("today · \(Self.usd(cost.month)) this month", "今天・本月 \(Self.usd(cost.month))")
                 : Words.t("· \(Self.usd(cost.month)) mo", "・本月 \(Self.usd(cost.month))"))
                .font(.dash(size * 0.85, .semibold)).foregroundStyle(Palette.secondary)
        }
        .fixedSize()
    }
}

/// Today's tokens by agent in a line: as many agents as fit the width, three at most (three did not fit beside the
/// summaries in the medium and large sizes, and pushed the page past its edges).
struct AgentTokens: View {
    let tokens: WidgetFeed.Tokens

    var body: some View {
        // Claude and ChatGPT (Codex) always, so a day without one shows it at 0 rather than not at all.
        let agents = (["claude", "codex"] + tokens.byAgent.keys.sorted().filter { $0 != "claude" && $0 != "codex" })
            .map { ($0, tokens.byAgent[$0] ?? 0) }
        ViewThatFits(in: .horizontal) {
            row(agents.prefix(3))
            row(agents.prefix(2))
            row(agents.prefix(1))
        }
    }

    private func row(_ agents: ArraySlice<(String, Int)>) -> some View {
        HStack(spacing: 10) {
            ForEach(Array(agents), id: \.0) { agent, n in
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Caption(agent == "codex" ? "CHATGPT" : agent.uppercased(), size: 9)
                    Text(Words.tokens(n)).font(.dash(13)).foregroundStyle(Palette.text)
                }
                .fixedSize()
            }
        }
    }
}
