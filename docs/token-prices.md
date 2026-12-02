# Money beside tokens

The tokens widget counts tokens. With prices set, it also shows what those tokens would cost: an estimate for today
and for this calendar month, under the counts ("≈$38.62 today · $413 this month").

It is off by default, and deskdash ships no prices:

- A subscription (Claude Pro or Max, ChatGPT Plus or Pro) does not bill by token. For those plans the figure is what
  the same tokens would cost on the API, which can be interesting, but it is not your bill.
- Prices change, differ by model, and differ for batch, long-context and priority use. A table shipped in code goes
  stale without anyone noticing, and a wrong price is worse than none.

## Setting prices

In `~/.config/deskdash/config.json` (the widgets' settings on a Mac without the dock screen), US dollars per million
tokens, per agent:

```json
{
  "tokens": {
    "prices": {
      "claude": { "input": 3, "cached": 0.3, "output": 15 },
      "codex": { "input": 1.25, "cached": 0.125, "output": 10 }
    }
  }
}
```

These numbers are only an example of the shape: look up your own.

- The agents are the ones the tokens page counts: `claude` (Claude Code), `codex`, `gemini` (Gemini CLI), `muse`.
  An agent without prices is left out of the estimate, and the widget then names the agents it covers
  ("EST. COST · CLAUDE").
- `input`: new input. For Claude Code this includes what was written to the prompt cache, which the API bills above
  the input price (about 1.25 times for a 5-minute cache), so the estimate runs a little low where much is cached anew.
- `cached`: input read back from the prompt cache.
- `output`: what the model wrote, reasoning included.
- A price left out counts as 0.
- deskdash keeps each day's counts per agent, not per model, so one price applies to an agent's every model. Use the
  price of the model you use most.

The feeder (`deskdash widgets`) reads the config again within seconds of a change, and the widget shows the cost with
its next redraw.

## Where to find current prices

On each provider's own pricing page, for the model you use: Anthropic (anthropic.com/pricing, or the pricing page
of the API docs), OpenAI (openai.com/api/pricing), Google (ai.google.dev/pricing for the Gemini API). Look for the
three figures per million tokens: input, cached input (Anthropic calls it "cache hits" or "cache reads"), and output.

## For contributors

`TokenPrice` and `TokenCost` in `Sources/deskdash/TokenCost.swift`; the feed's `tokens.cost`
(`WidgetFeed.Tokens.Cost`: today, this month, the agents priced), written by `WidgetExporter`; drawn by `CostLine` in
`Widget/Extension/CostLine.swift`. `swift test` runs the arithmetic's table in
`Tests/deskdashTests/TokenCostTests.swift`. `Widget/snapshot.swift --cost` draws the tokens page with a made-up cost.
