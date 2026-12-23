# Logit — Omarchy plugin

Live visual **token-confidence & branching multiverse debugger** for local LLMs built natively inside `omarchy-shell`.

![Logit live Branch Graph showing multi-level token forks and silicon telemetry](preview.png)

Watch your local `llama-server`, `Ollama`, `LM Studio`, or `vLLM` model think in real time: every streamed token lights up by exact probability, uncertain tokens automatically sprout dashed runner-up ghost forks with curved probability ribbons, and clicking any ghost fork grows a live parallel branch right on the canvas—alongside real Linux GPU VRAM, KV-cache fill, `tok/s` sparkline, and power efficiency telemetry.

## Install

```bash
omarchy plugin add https://github.com/newtorob/omarchy-logit --enable
```

Verify locally after editing:

```bash
omarchy plugin validate ~/.config/omarchy/plugins/newtorob.logit
```

### Recommended Hyprland keybinding

Add to `~/.config/hypr/bindings.lua` (Omarchy 4 / Hyprland Lua):

```lua
o.bind("SUPER + SHIFT + L", "Open Logit local LLM branch debugger", hl.dsp.exec_cmd("omarchy-shell shell toggle newtorob.logit"))
```

## Three live views (`1`–`3`)

- **`1` Branch Graph (Hero view):** Tokens stream left-to-right as confidence-tinted nodes (`>=80%` emerald, `45–79%` amber, `<45%` rose). Uncertain tokens automatically sprout curved dashed ghost runner-up forks; click any ghost fork (or any row in the Top-5 inspector) to reuse the KV-cache prefix and stream a brand-new alternate branch live. Drag or scroll to pan multi-level trees.
- **`2` Stream X-Ray:** Dense readable token flow with hover-to-inspect Top-5 bar chart, **`⚡ Riskiest Token`** (`R`) jump button for spotting likely hallucinations, and a clickable Confidence & Entropy Waveform timeline.
- **`3` A vs B Diff:** Side-by-side live divergence race comparing two local models (or two temperatures on the same model), underlining every divergent token and reporting exact first-divergence index, Agreement %, Δ Entropy, and Perplexity.

![Logit Stream X-Ray view with confidence waveform and Top-5 runner-up distribution](docs/stream.png)

![Logit A vs B Diff showing token-level divergence and perplexity comparison](docs/diff.png)

## Supported local backends (loopback only)

Logit auto-detects running local servers on `127.0.0.1` in priority order (no config needed):

| Backend | Default Port | Logprobs & Telemetry |
|---|---|---|
| `llama-server` (`llama.cpp`) | `http://127.0.0.1:8080` | Full Top-5 `logprobs`, KV-cache prefix reuse on fork, live `/slots` KV fill % |
| `Ollama` (`>= 0.12.11`) | `http://127.0.0.1:11434` | Native `/api/chat` Top-5 `logprobs` + live `/api/ps` VRAM bytes |
| `LM Studio` | `http://127.0.0.1:1234` | OpenAI-compatible `/v1/chat/completions` `logprobs` |
| `vLLM` | `http://127.0.0.1:8000` | OpenAI-compatible `/v1/chat/completions` `logprobs` |

If no local server is running yet, Logit opens automatically in **Interactive Sandbox** mode so you can explore real softmax math, temperature shifts, multi-level branching, and A vs B divergence immediately, then click the header pill anytime to rescan `127.0.0.1`.

## Controls

| Key / Gesture | Action |
|---|---|
| `1` `2` `3` | Switch view (`Branch Graph`, `Stream X-Ray`, `A vs B Diff`) |
| Click dashed `+` node / Top-5 row / `F` | Fork live from that runner-up token |
| `Tab` / Left / Right | Step through tokens in the active branch |
| `R` | Jump straight to the lowest-confidence (highest hallucination risk) token |
| `G` / `Grab` | Grab highlighted Hyprland selection (or clipboard) into the prompt |
| `C` / `Copy` | Copy active branch text to clipboard via `wl-copy` stdin |
| `/` | Focus prompt input (`Enter` streams, `Esc` unfocuses) |
| Drag / Scroll on graph | Pan wide or deep branching trees |
| `Esc` / click outside | Close overlay (stops polling and streams immediately — 0% idle CPU) |

## Bar widget & summon IPC

| Click | Action |
|---|---|
| **Left-click** | Open or close the Branch Graph overlay |
| **Right-click** | Open directly to `Stream X-Ray` |
| **Middle-click** | Open directly to `A vs B Diff` |

```bash
omarchy-shell shell toggle newtorob.logit
omarchy-shell shell summon newtorob.logit '{"action":"open","view":"graph"}'
omarchy-shell shell summon newtorob.logit '{"action":"open","view":"stream"}'
omarchy-shell shell summon newtorob.logit '{"action":"open","view":"diff"}'
```

## Settings

Configured via `Super + Space → Setup → Plugins` or `~/.config/omarchy/shell.json`:

| Key | Default | Description |
|---|---|---|
| `showLabel` | `true` | Show live speed/branch label beside the 3-bar glyph |
| `defaultView` | `"graph"` | Opening view (`graph`, `stream`, `diff`) |
| `endpointUrl` | `""` | Optional custom loopback URL (strictly `http://127.0.0.1`, `http://localhost`, or `http://[::1]`) |
| `temperaturePct` | `70` | Default sampling temperature (`10`–`140`, divided by 100) |
| `maxTokens` | `96` | Max generated tokens per branch (`32`–`256`) |

## Safety, requirements & privacy

- **Requirements:** Omarchy 4 (`omarchy-shell` / Quickshell), Hyprland, Python 3 (stdlib only, zero third-party packages), and `wl-clipboard` (`wl-paste`/`wl-copy`, included in Omarchy).
- **Strict loopback-only networking & overall deadlines:** `logit_helper.py` validates every endpoint with `ipaddress.ip_address(...).is_loopback` (rejecting IPv4-mapped IPv6, credentials, queries, and non-`http` schemes) and connects directly via a deadline-enforcing `http.client.HTTPConnection` without following HTTP redirects. Every probe, header, body, and streaming generation request enforces an overall wall-clock deadline and byte cap, backed by UI watchdogs and clean queued restarts so an expired request can never block subsequent requests.
- **Zero prompt leaks in `argv`:** Prompts, forked prefixes, and copied branch text are passed strictly over `stdin` (never command-line arguments).
- **Read-only telemetry, zero daemon, zero temp files:** Reads `/proc/meminfo`, `/sys/class/drm`, `/proc/<pid>/fdinfo`, `/sys/class/hwmon`, `/sys/class/power_supply`, and optional read-only `nvidia-smi` only while the overlay is open. Only a compact bar summary is written atomically via Quickshell `FileView` to `~/.local/state/omarchy-logit/state.json` (`0700`).

## Uninstall

```bash
omarchy plugin remove newtorob.logit
```

## License

AGPL-3.0 — see [LICENSE](LICENSE).
