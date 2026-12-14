import AppKit
import SwiftUI
import WidgetKit

// The settings pages S3 gathered (docs/settings-redesign.md): the rotating widgets' pages as pictures, with the market
// symbols beside them; the plan limits read and the meters shown, in one place; the tokens counted, with the prices
// that turn them into money (config `tokens.prices`, which had no place in the app before).

// MARK: Widgets › Pages

/// What the rotating widgets show: each page as its small widget draws it, ticked or not, in order; whether they turn
/// by themselves; the market symbols for the markets pages.
struct PagesTab: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        Form {
            Section {
                Toggle(isOn: Binding(get: { model.pages.paused != true },
                                     set: { model.pages.paused = $0 ? nil : true; model.savePages() })) {
                    Text(t("Turn pages by themselves"))
                    Text(t("Off, every rotating widget holds the page it shows; a click still turns it."))
                }
                .toggleStyle(.switch)
            }
            Section {
                PageGrid(model: model)
                HStack {
                    Button(t("Select All")) { model.all(true) }
                    Button(t("Select None")) { model.all(false) }
                    Spacer()
                    Button(t("Default Order")) { model.resetOrder() }
                }
            } header: {
                Text(t("Pages"))
            } footer: {
                Note(model.pages.shown.isEmpty ? t("With none ticked, the widgets show the clock.")
                     : t("Click a page to tick it; drag it, or use the arrows, to move it. Changes apply at once."))
            }
            Section {
                TextField(t("Symbols"), text: Binding(get: { model.pages.symbols ?? "" },
                                                      set: { model.pages.symbols = $0; model.savePages() }),
                          prompt: Text(t("e.g. 2039.HK, AAPL, 0050.TW, BTC-USD")))
                TextField(t("When empty, deskdash's own"), text: model.listBinding("markets", "symbols"),
                          prompt: Text("BTC, ETH, SOL"))
            } header: {
                Text(t("[settings] Market symbols"))
            } footer: {
                Note(t("Separated by commas: Hong Kong 2039.HK, Taiwan 2330.TW, US AAPL, crypto BTC-USD. For "
                       + "the Markets widgets and markets pages whose own Edit leaves the symbols empty. "
                       + "Left empty here too, they show deskdash's Hyperliquid crypto prices: the second line, by their "
                       + "Hyperliquid names."))
            }
            PriceSources(model: model)
            Section {
                Note(t("Whether a widget turns by itself, how long each page stays, and its own market symbols: right-click the widget → Edit."))
            }
        }
        .formStyle(.grouped)
    }
}

/// Where the symbols' prices come from (QuoteSources): crypto pairs from Hyperliquid, US stocks from Finnhub with the
/// person's own free key, and the rest from Yahoo Finance only if they turn it on, marked experimental. Each symbol
/// typed above is listed with the source it gets, or what it still needs.
struct PriceSources: View {
    @ObservedObject var model: SettingsModel

    private var symbols: [String] {
        var out: [String] = []
        for s in (model.pages.symbols ?? "").split(whereSeparator: { ",;，；、 \n".contains($0) }) {
            let symbol = s.trimmingCharacters(in: .whitespaces).uppercased()
            if !symbol.isEmpty, !out.contains(symbol) { out.append(symbol) }
        }
        return out
    }

    var body: some View {
        Section {
            SecureField(t("Finnhub key"), text: Binding(get: { model.quotes.finnhubKey ?? "" },
                                                        set: { model.quotes.finnhubKey = $0.isEmpty ? nil : $0; model.saveQuotes() }),
                        prompt: Text(t("For US stocks")))
            Toggle(isOn: Binding(get: { model.quotes.yahooOn },
                                 set: { model.quotes.yahoo = $0 ? true : nil; model.saveQuotes() })) {
                Text(t("Yahoo Finance (experimental)"))
                Text(t("For Hong Kong, Taiwan and other symbols the sources above do not cover. Unofficial: Yahoo's terms do not allow this use, and it may stop working at any time."))
            }
            .toggleStyle(.switch)
            ForEach(symbols, id: \.self) { symbol in
                HStack {
                    Text(symbol).monospaced()
                    Spacer()
                    source(symbol)
                }
            }
        } header: {
            Text(t("Price sources"))
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Note(t("Crypto pairs such as BTC-USD come from Hyperliquid, with no key. US stocks come from Finnhub with your own free key, for your own use, as its terms allow."))
                Link(t("Get a free Finnhub key"), destination: URL(string: "https://finnhub.io/register")!).font(.footnote)
            }
        }
    }

    @ViewBuilder private func source(_ symbol: String) -> some View {
        switch model.quotes.sources(symbol).first {
        case .hyperliquid: Text("Hyperliquid").foregroundStyle(.secondary)
        case .finnhub: Text("Finnhub").foregroundStyle(.secondary)
        case .yahoo: Text(t("Yahoo Finance (experimental)")).foregroundStyle(.orange)
        case nil:
            Text(model.quotes.missing(symbol) == .finnhubKey ? t("Needs a Finnhub key") : t("Needs Yahoo Finance turned on"))
                .foregroundStyle(.red)
        }
    }
}

/// The pages as pictures: ticked ones bright and numbered in their order, the others dimmed.
struct PageGrid: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 12)], alignment: .leading, spacing: 12) {
            ForEach(Array(model.pages.order.enumerated()), id: \.element) { i, page in
                tile(page, at: i)
            }
        }
        .padding(.vertical, 6)
    }

    private func tile(_ page: String, at i: Int) -> some View {
        let on = model.isOn(page)
        let place = model.pages.shown.firstIndex(of: page).map { $0 + 1 }
        return VStack(spacing: 4) {
            Button { model.set(page, on: !on) } label: {
                WidgetPicture(page: page, family: .systemSmall, scale: 0.6)
                    .opacity(on ? 1 : 0.35)
                    .overlay(alignment: .topTrailing) {
                        Image(systemName: on ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(on ? Studio.accent : Color.white.opacity(0.8), on ? Color.white : Color.clear)
                            .background(Circle().fill(on ? Color.white : Color.black.opacity(0.4)).padding(2))
                            .offset(x: 6, y: -6)  // on the corner, off the page's own figures
                    }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(WidgetPages.name(page))
            .accessibilityValue(on ? t("On") : t("Off"))
            .draggable(page)
            .dropDestination(for: String.self) { items, _ in
                guard let moved = items.first, let from = model.pages.order.firstIndex(of: moved), from != i else { return false }
                model.move(from: IndexSet(integer: from), to: from < i ? i + 1 : i)
                return true
            }
            HStack(spacing: 2) {
                Button { model.step(page, -1) } label: { Image(systemName: "chevron.left") }
                    .disabled(i == 0)
                    .help(t("Move up"))
                    .accessibilityLabel(t("Move %@ up", WidgetPages.name(page)))
                Text((place.map { "\($0). " } ?? "") + WidgetPages.name(page)).monospacedDigit()
                Button { model.step(page, 1) } label: { Image(systemName: "chevron.right") }
                    .disabled(i == model.pages.order.count - 1)
                    .help(t("Move down"))
                    .accessibilityLabel(t("Move %@ down", WidgetPages.name(page)))
            }
            .buttonStyle(.borderless)
            .font(.caption)
            .lineLimit(1)
            .foregroundStyle(on ? Color.primary : Color.secondary)
        }
    }
}

// MARK: Sources › Limits

/// Which plans' limits are read, and every meter the limits widgets show (MetersTab), in one place.
struct LimitsTab: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 18) {
                Text(t("Read the plan limits of")).foregroundStyle(.secondary)
                Toggle("Claude", isOn: model.pathBinding("limits", "claude"))
                Toggle("ChatGPT（Codex）", isOn: model.pathBinding("limits", "codex"))
                Spacer()
            }
            .toggleStyle(.checkbox)
            .padding(.horizontal, 8)
            HStack(spacing: 16) {
                ForEach(["claude", "codex"], id: \.self) { tool in
                    let slot = model.binding("limits", tool + "Account", 1)
                    Stepper(Words.t("%@ account %d", tool == "claude" ? "Claude" : "Codex", slot.wrappedValue),
                            value: slot, in: 1...99)
                }
            }
            .padding(.horizontal, 8)
            Text(Words.t("Use the same number on Macs that share a plan. Choose a different number for a separate account."))
                .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 8)
            Picker(Words.t("Alert when remaining plan usage falls below"), selection: model.binding("limits", "alertBelow", 20.0)) {
                Text(Words.t("Off")).tag(0.0)
                ForEach([5, 10, 15, 20, 25, 30, 40, 50], id: \.self) { amount in
                    Text("\(amount)%").tag(Double(amount))
                }
            }
            .fixedSize().padding(.horizontal, 8)
            MetersTab()
        }
    }
}

// MARK: Sources › Tokens

/// The tokens counted, by agent, and the prices that show them as money (docs/token-prices.md).
struct TokensTab: View {
    @ObservedObject var model: SettingsModel

    static let agents: [(key: String, name: String)] = [
        ("claude", "Claude Code"), ("codex", "Codex"), ("gemini", "Gemini CLI"), ("muse", "Muse Code"),
    ]
    static var parts: [(key: String, title: String)] { [("input", t("Input")), ("cached", t("Cached input")), ("output", t("Output"))] }

    var body: some View {
        Form {
            Section(t("Tokens counted")) {
                ForEach(Self.agents, id: \.key) { agent in
                    Toggle(agent.name, isOn: model.pathBinding("tokens", agent.key))
                }
            }
            Section {
                Grid(alignment: .trailing, horizontalSpacing: 12, verticalSpacing: 8) {
                    GridRow {
                        Text("")
                        ForEach(Self.parts, id: \.key) { Text($0.title).font(.caption).foregroundStyle(.secondary) }
                    }
                    ForEach(Self.agents, id: \.key) { agent in
                        GridRow {
                            Text(agent.name).gridColumnAlignment(.leading)
                            ForEach(Self.parts, id: \.key) { part in
                                TextField(part.title, value: model.priceBinding(agent.key, part.key), format: .number,
                                          prompt: Text("—"))
                                    .labelsHidden()
                                    .multilineTextAlignment(.trailing)
                                    .frame(width: 90)
                            }
                        }
                    }
                }
                .padding(.vertical, 4)
            } header: {
                Text(t("Money beside tokens"))
            } footer: {
                Note(t("US dollars per million tokens, by agent: the tokens widget then shows what they would cost, today "
                       + "and this month. An agent left empty is left out. A Claude or ChatGPT subscription does not bill "
                       + "by token: the figure is what the API would charge, not your bill. deskdash ships no prices; look "
                       + "up current ones (docs/token-prices.md in the repository says where)."))
            }
        }
        .formStyle(.grouped)
    }
}

extension SettingsModel {
    /// A list setting (`markets.symbols`) as text, comma-separated; empty, the default.
    func listBinding(_ section: String, _ key: String) -> Binding<String> {
        Binding(get: { (self.config.value(section, key) as? [String] ?? []).joined(separator: ", ") },
                set: { text in
                    let items = text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                    self.config.set(section, key, items.isEmpty ? nil : items)
                    self.config.save()
                    self.objectWillChange.send()
                })
    }

    /// One agent's price for one kind of token (`tokens.prices.<agent>.<part>`); nil, none. An agent with no price
    /// left is taken out, and `prices` with it when none is left.
    func priceBinding(_ agent: String, _ part: String) -> Binding<Double?> {
        Binding(get: {
                    let prices = self.config.value("tokens", "prices") as? [String: Any]
                    return ((prices?[agent] as? [String: Any])?[part] as? NSNumber)?.doubleValue
                },
                set: { value in
                    var prices = self.config.value("tokens", "prices") as? [String: Any] ?? [:]
                    var price = prices[agent] as? [String: Any] ?? [:]
                    price[part] = value.map { max(0, $0) }
                    prices[agent] = price.isEmpty ? nil : price
                    self.config.set("tokens", "prices", prices.isEmpty ? nil : prices)
                    self.config.save()
                    self.objectWillChange.send()
                })
    }
}
