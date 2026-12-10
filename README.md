# joule

**How many joules did that answer cost?**

`joule` chats with a local model on your Mac and, after every answer, prints the energy the chip used to produce it. No sudo.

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

Without `-m`, joule uses the smallest model Ollama has installed. Set `JOULE_MODEL` to change the default, and `OLLAMA_HOST` if Ollama is not on `127.0.0.1:11434`.

## What the numbers mean

- **The first line** is the energy the whole chip (CPU, GPU, Neural Engine, memory) used between sending the prompt and receiving the last token.
- **J/token** divides that energy by the tokens the model generated, thinking included.
- **Above idle** subtracts what the Mac would have used anyway. joule measures idle power for one second before it starts.
- **mWh** is the same energy in the unit on your electricity bill: 1 Wh = 3,600 J.

## Limits

- The counters cover the whole chip, not one process. Anything else running on the Mac during the answer is counted too. Close heavy apps for a clean number.
- The display, SSD, fans and the charger's losses are not in the chip's counters. Power at the wall is higher.
- The first answer after a model is loaded includes loading it into memory. joule says so when that happens.
- The idle baseline is one second long, so it moves if the Mac was busy just before.

## How it reads energy

Apple Silicon keeps cumulative energy counters, and macOS exposes them through the private IOReport library.

- **Before macOS 27**, joule reads the named channels of the `Energy Model` group (`CPU Energy`, `GPU Energy`, `ANE`, `DRAM`). This path is written but not tested: I only have macOS 27.
- **On macOS 27**, those channels are still listed but no longer update for ordinary programs. joule reads the same totals from the AppleCLPC driver's reports. The report IDs differ per chip. The table comes from [macmon](https://github.com/vladkens/macmon) (MIT), which extracts the IDs from Apple's firmware. A chip that is not in the table falls back to the named channels, which will show 0.

Tested on one machine: MacBook Pro (M4), macOS 27.2.1. I have not compared the numbers against an external power meter.

## License

MIT. The CLPC report IDs are from macmon, Copyright (c) 2024 vladkens, MIT.
