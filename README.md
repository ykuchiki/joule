# joule

**How many joules did that answer cost?**

`joule` measures the energy your Mac's chip spends on each answer of a local model: in the terminal, in a live dashboard, and for every turn of Claude Code. No sudo.

![The joule dashboard: live watts on the left, one card per answer with its joules on the right](demo/demo.gif)

The recording is sped up 7×. It shows one question asked from the dashboard, then one Claude Code turn. Both run on `qwen3:8b` through Ollama, on a MacBook Pro (M4, 16 GB). The full-quality video is [demo/demo.mp4](demo/demo.mp4).

In the terminal it looks like this:

```
$ joule ask -m qwen3:8b "Say hi in five words."
qwen3:8b · idle 1.3 W
Hello, how are you today?
⚡ 446 J · 342 tokens · 1.30 J/token · 22.3 W avg · 20.0 s
   CPU 60 J · GPU 240 J · ANE 0.4 J · DRAM 62 J · other 83 J
   419 J above idle (1.3 W) · 124 mWh · a 10 W LED bulb for 44.6 s
```

(MacBook Pro, M4, 16 GB, macOS 27.2.1. The 342 tokens include the model's thinking.)

## Install

You need an Apple Silicon Mac, the Xcode command line tools, and [Ollama](https://ollama.com) with at least one model pulled.

```sh
git clone https://github.com/ykuchiki/joule
cd joule
./build.sh
```

## Use

| Command | What it does |
| --- | --- |
| `joule chat [-m MODEL]` | Chat with a model. Joules after every answer, and a session total at the end |
| `joule ask [-m MODEL] "prompt"` | One question |
| `joule run -- COMMAND ARGS...` | Measure any command, for example `joule run -- mlx_lm.generate ...` |
| `joule watch` | Live watts, once a second |
| `joule serve [-p PORT]` | The dashboard, at `http://127.0.0.1:7777` |
| `joule hooks [-p PORT]` | Prints the Claude Code hooks that report each turn to the dashboard |

Without `-m`, joule uses the smallest model Ollama has installed. Set `JOULE_MODEL` to change the default, and `OLLAMA_HOST` if Ollama is not on `127.0.0.1:11434`.

## Dashboard

```sh
./joule serve
```

Open `http://127.0.0.1:7777`. The left side is the chip's power right now, split into GPU, CPU, memory, Neural Engine and the rest. The right side gets one card per answer. While the model is answering, the card's joule count climbs. Ask from the box at the bottom, or let Claude Code fill the feed.

The server listens on `127.0.0.1` only, and refuses requests that come from other web pages.

## Claude Code

joule measures a Claude Code turn from the moment you send a prompt to the moment Claude stops, tool calls included.

1. Start the dashboard: `./joule serve`
2. Add the hooks to `.claude/settings.json` in your project (or to `~/.claude/settings.json`):

   ```sh
   ./joule hooks
   ```

   It prints three hooks (`UserPromptSubmit`, `PreToolUse`, `Stop`). Each one posts the event to the dashboard with `curl`.

**What the number covers depends on where the model runs.**

- **A local model.** Ollama speaks the Anthropic API, so Claude Code can run on a model on your Mac. Then the whole answer is computed on your chip, and the joules are the real cost of the turn:

  ```sh
  ANTHROPIC_BASE_URL=http://127.0.0.1:11434 ANTHROPIC_AUTH_TOKEN=ollama ANTHROPIC_API_KEY= \
    claude --model qwen3:8b-24k
  ```

  Claude Code sends a long system prompt. Ollama's default context of 4,096 tokens cuts it off, so give the model more: [demo/Modelfile](demo/Modelfile) makes `qwen3:8b-24k` with 24,576 tokens (`ollama create qwen3:8b-24k -f demo/Modelfile`).

- **Claude in the cloud.** The model's energy is spent in a data center, and joule cannot see it. The card then shows only what your Mac spent during the turn: the tests, builds and scripts Claude ran. The dashboard says so on the card.

## What the numbers mean

- **The first line** is the energy the whole chip (CPU, GPU, Neural Engine, memory) used between sending the prompt and receiving the last token.
- **J/token** divides that energy by the tokens the model generated, thinking included.
- **Above idle** subtracts what the Mac would have used anyway. joule measures idle power for one second before it starts.
- **mWh** is the same energy in the unit on your electricity bill: 1 Wh = 3,600 J.

## Limits

- The counters cover the whole chip, not one process. Anything else running on the Mac during the answer is counted too. Close heavy apps for a clean number.
- The display, SSD, fans and the charger's losses are not in the chip's counters. Power at the wall is higher.
- The first answer after a model is loaded includes loading it into memory. joule says so when that happens.
- The idle baseline is short (one second in the terminal, the median of the last 30 quiet seconds in the dashboard), so it moves if the Mac was busy just before.
- In the demo, the headless Chrome that recorded the screen was running too, and its CPU use is in the numbers.

## How it reads energy

Apple Silicon keeps cumulative energy counters, and macOS exposes them through the private IOReport library.

- **Before macOS 27**, joule reads the named channels of the `Energy Model` group (`CPU Energy`, `GPU Energy`, `ANE`, `DRAM`). This path is written but not tested: I only have macOS 27.
- **On macOS 27**, those channels are still listed but no longer update for ordinary programs. joule reads the same totals from the AppleCLPC driver's reports. The report IDs differ per chip. The table comes from [macmon](https://github.com/vladkens/macmon) (MIT), which extracts the IDs from Apple's firmware. A chip that is not in the table falls back to the named channels, which will show 0.

To record the demo again: `node demo/record.mjs /path/to/node_modules/playwright`, with `joule serve` running.

Tested on one machine: MacBook Pro (M4), macOS 27.2.1. I have not compared the numbers against an external power meter.

## License

MIT. The CLPC report IDs are from macmon, Copyright (c) 2024 vladkens, MIT.
