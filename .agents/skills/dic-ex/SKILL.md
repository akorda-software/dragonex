---
name: dic-ex
description: >
  Use this skill when the user wants to use the `dic_ex` Hex package — the
  interactive 3D and 2D tabletop dice roller for Phoenix LiveView — in an Elixir/Phoenix app.
  Triggers: rolling dice, D&D notation (NdS, advantage kh1, drop dl1, explode !,
  reroll r1), integrating DicEx / DicExWeb.DiceRoller, seeding or testable
  rolls, DicEx.Result, or wiring the Three.js dice component into a LiveView.
  Also use when the user mentions dicEx, dic_ex, dice roller, tirada de dados,
  or rolling d20/d6 with modifiers.
---

# dic_ex — D&D Dice Roller for Phoenix LiveView

`dic_ex` computes D&D-style dice rolls in pure Elixir and ships an optional
LiveView component. Elixir decides the result by default. Version 0.5.1
supports a manual cup in both engines and physical results in 3D.

## Setup

```elixir
# mix.exs
{:dic_ex, "~> 0.5.1"}
```

Pure rolling needs **no web deps**. The LiveView component additionally needs
`phoenix_live_view` + `jason` (both optional in dic_ex).

## Rolling (core API)

```elixir
DicEx.roll("2d20kh1 + 5")                        # %DicEx.Result{total: 23, ...} — raises on bad input
DicEx.roll_e(prompt_from_llm)                    # {:ok, result} | {:error, reason} — for untrusted input
DicEx.roll_dice(1, 20, mod: 5, advantage: true)  # programmatic (count, sides, opts)
DicEx.format(result)                             # "2d20kh1 + 5 = 23"
```

### Options

| opt | value | effect |
| --- | --- | --- |
| `:seed` | integer | reproducible sequence (private state; caller's `:rand` untouched) |
| `:rng` | module \| `{module, state}` | `DicEx.RNG.Default` (default), `DicEx.RNG.Entropy` (crypto), or `{DicEx.RNG.Deterministic, [outcomes]}` (tests) |

| `:max_dice` / `:max_sides` / `:max_length` | pos integer | parse limits (defaults 100 / 1000 / 256) |

`roll_dice/3` also takes `:mod`, `:advantage`, `:disadvantage`.

### Notation

| token | meaning |
| --- | --- |
| `NdS` | N dice of S sides (`d20` == `1d20`; `d%` == `d100`) |
| `kh[n]` / `kl[n]` | keep highest / lowest n (advantage / disadvantage) |
| `dh[n]` / `dl[n]` | drop highest / lowest n |
| `!` / `!p` | explode / explode & penetrate |
| `r<op>n` | reroll (`< <= = >= >`); `ro` = once; bare `r1` ⇒ `<=` |
| `+` / `-` | add / subtract pools or modifiers |

Only `+`/`-` compose — **no** `*`, `/`, or parentheses; a sign only before the
first term (`-1d4+5`). One reroll per pool. Examples: `8d6!dl1`, `1d20r1`,
`1d8+2d6+2`, `4d6kh2`. Rejected as never-ending: `1d6r<=6`, `1d1!`.

### Result

```elixir
%DicEx.Result{expression: "2d20kh1+5", total: 23, groups: [
  %{kind: :dice, sides: 20, subtotal: 18, modifiers: [{:keep_high, 1}],
    rolls: [%{value: 18, kept: true, exploded: false},
            %{value: 7,  kept: false, exploded: false}]},
  %{kind: :modifier, sides: nil, subtotal: 5, modifiers: [], rolls: []}
]}
```

- `DicEx.Result.to_map(result)` — JSON-ready map for LLM / client.
- `DicEx.Result.to_roll_event(result)` — exact payload the JS hook consumes.
- `DicEx.Result.kept_values(result)` — flat list of kept die values.

## LiveView component

Install assets into the host app (Phoenix 1.8 serves only bundled assets):

```bash
mix dic_ex.install   # -> assets/vendor/dic_ex.min.js, assets/css/dic_ex.css
```

Wire `assets/js/app.js` and `assets/css/app.css`:

```js
import "../vendor/dic_ex.min.js"        // sets window.DicExHooks = {DiceRoller, DiceRoller2D}
const hooks = { ...(window.DicExHooks || {}) }
```

```css
@import "./dic_ex.css";
```

Drop in and receive rolls:

```heex
<.live_component module={DicExWeb.DiceRoller} id="roller" on_roll={self()} />
```

```elixir
def handle_info({:dic_ex_rolled, %{result: result, component: id}}, socket) do
  # result is a %DicEx.Result{} — feed DicEx.Result.to_map(result) to an LLM, etc.
  {:noreply, socket}
end
```

### Component options

| opt | default | |
| --- | --- | --- |
| `:default` | `"1d20"` | initial expression |
| `:theme` | `"obsidian"` | `"obsidian"` / `"arcane"` / `"dnd"`, or a palette map (atom or string keys) |
| `:engine` | `"3d"` | `"3d"` (Three.js + Rapier) or `"2d"` (canvas) |
| `:roll_mode` | `"auto"` | `"manual"` loads the exact hand into an interactive cup in either engine |
| `:manual_timeout_ms` | `30_000` | Release after this many ms. `0` or `nil` waits for player input |
| `:physics` | `false` | `true` ⇒ 3D landed faces become the result (client-decided, cheatable) |
| `:rng` | `nil` | RNG module or `{module, state}`; `nil` ⇒ `DicEx.RNG.Default` |
| `:limits` | `[]` | `max_dice` / `max_sides` / `max_length` |
| `:labels` | English | `%{add:, clear:, roll:, rolling:, placeholder:, input:, cup_hint:, release_label:}` |
| `:reveal_timeout` | `6000` | Safety deadline in ms, plus a positive manual wait |
| `:on_roll` | `nil` | pid / name / `{name, node}` / `{:global, _}` / `{:via, _, _}` |

### Manual throws and direct hooks

```heex
<.live_component module={DicExWeb.DiceRoller} id="fireball" default="8d6"
  engine="3d" physics={true} roll_mode="manual" on_roll={self()}
  labels={%{cup_hint: "Agita y baja para lanzar", release_label: "Lanzar dados"}} />
```

Read a d4 along the three edges touching the table. The other shapes read on
top. Shake in either direction and let go or drag to the bottom edge to tip.
Tapping the stage or pressing Enter or Space on the release button gives a
full throw. With `manual_timeout_ms={nil}` or `0`, only an explicitly configured
`reveal_timeout` can force an early server reveal.

- Use `DicEx.renderer_capabilities/0` to detect `authoritative_3d`,
  `manual_3d`, `manual_2d` and `d4_bottom_read` across versions.
- Mount `DiceRoller` or `DiceRoller2D` on the roller root. Give the
  `data-dicex-stage` child a unique id and `phx-update="ignore"`.
  Leave it accessible so the release button is reachable.
- Push `dic_ex:roll:<id>` with `Result.to_roll_event/1` plus a fresh `nonce`,
  explicit `authoritative`, `roll_mode` and optional `manual_timeout_ms`,
  `cup_hint` and `release_label`. The latter two override `data-cup-hint`
  and `data-release-label`. Keep valid fallback values even in physical mode.
- Expect one `dic_ex:landed:<id>` with `%{"nonce" => token, "values" => values}`
  in 3D or `dic_ex:settled:<id>` with `%{"nonce" => token}` in 2D, including
  fallback. Expire stale nonces and allow enough time for the cup and tumble.
- Automatic server-authoritative 3D throws orient the markings before the
  first frame. Send one d100 value in 1..100. The hook renders tens and
  units together and reports a single value at the original index. Manual
  and physics-decided d100 hands continue to use 2D.
- With `authoritative: false`, validate physical values against the hand in
  group/roll order, including dropped dice. Commit kept flags or a server
  fallback using `dic_ex:result:<id>` with the same nonce and result payload.

## Gotchas

- **Server-authoritative by default.** Only `physics={true}` lets the 3D landed
  faces become the result, and only for d4–d20 pools without explode/reroll;
  the client then decides the outcome, so never use it where cheating matters.
- **Re-run `mix dic_ex.install` after upgrading** so the vendored JS matches the
  component (nonce/authoritative contract). For 2D-only apps import
  `dic_ex_2d.min.js` (about 23 KiB) for a canvas-only build.
- **`roll_dice/3` advantage/disadvantage only applies when `count == 1`**; with
  a larger pool it is silently ignored (no error).
- **`Deterministic` RNG must be threaded as a tuple** —
  `{DicEx.RNG.Deterministic, [outcomes]}`; calling `.roll/1` directly raises.
  When the outcome list runs out, further rolls return `1`.
- **`mix dic_ex.install` copies to `assets/vendor` + `assets/css`**, NOT
  `priv/static`.
- **Component needs Jason.** If the host has `phoenix_live_view` but no
  `jason`, `DicExWeb.DiceRoller` is not defined — add `:jason` to the host deps.
- **Per-group `notation` is always `nil`**; only the top-level
  `result.expression` is populated.

## Rebuilding assets (package repo only)

```bash
mix dic_ex.build    # bundles assets/src -> priv/static/dic_ex.min.js
mix dic_ex.test_assets  # Node and Playwright with Chromium installed
```

Consumers of the published package do not have `assets/`; run this only inside
the dic_ex repo after editing the JS source.
