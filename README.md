# jarvis-watt

**What does a local LLM cost your Mac in energy?** A small menu-bar app and command for Apple Silicon: watts of the whole Mac, tokens per second, and watt-hours per 1,000 tokens.

<p>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/panel-dark.png">
    <img src="docs/panel-light.png" width="300" alt="The panel, with example values: 79 W, 65 tokens/s, 0.34 Wh per 1,000 tokens">
  </picture>
</p>

<sub>Example values.</sub>

## Install

```bash
brew install mertegemencaliskan/jarvis/jarvis-watt
brew services start jarvis-watt
```

Homebrew builds it on your Mac (macOS 13+, Apple Silicon, Xcode Command Line Tools). The second line starts the menu-bar app now and at every login; the command works without it.

## Measure your own Mac

```bash
jarvis-watt bench
```

It sends fixed prompts to your local model server, with one request and then two at once, five runs of 60 seconds each, and reads the power sensors twice a second. At the end you get a markdown table with the median, minimum and maximum. Close other work first.

```bash
jarvis-watt bench --lanes 1,2,4 --runs 5 --seconds 60 --json my-mac.json
jarvis-watt bench --url http://127.0.0.1:1234/v1 --model my-model
```

- Speed is all output tokens divided by the whole time, so reading the prompt and waiting count too.
- A run does not count when the macOS power mode changes, or when something else uses the model. It is repeated up to two times.
- If the Mac was already busy before the test, the report says so in its first lines.
- Only the current power mode is measured. The tool never changes a setting and never needs `sudo`.
- The report holds the Mac model, power mode, server and model name. No user name, computer name or serial number.

## Results

Measurements pending. If you run it on your Mac, an issue with your table is very welcome.

## What works with which server

| Server | Live speed in the menu bar | `bench` | Notices other requests |
| --- | --- | --- | --- |
| Splash | yes | yes | yes |
| Ollama, LM Studio | no, watts only | yes | no |
| Other OpenAI-compatible (llama.cpp, vLLM, MLX) | no, watts only | yes | no |

Tested on one Mac (M5 Pro): live numbers with Splash, `bench` with a small PyTorch model and a simulated server. A full `bench` with Splash is still to come. The other servers use the same standard API but are not tested yet. Ports 8000, 11434 and 1234 on this Mac are checked by itself; set `JARVIS_WATT_URL` for another address.

## Good to know

- Watts come from the sensors macOS itself uses (AppleSMC and IOReport). Apple does not document them. A sensor that is missing on your Mac shows "not available", never 0.
- Desktop Macs should work, but are not tested.
- Slowing a model down with pauses lowers the watts, but the Mac's idle power is then spread over fewer tokens. It gets cooler, not more efficient.
- Nothing leaves your Mac, except requests to a server address you set yourself.

## Commands

```bash
jarvis-watt status --json   # one reading
jarvis-watt doctor          # what works on this Mac
jarvis-watt bench --help
```

[Jarvis Switch](https://github.com/mertegemencaliskan/jarvis-switch) shows the same kind of power numbers for people who run an OpenClaw assistant. You do not need both.

AI coding agents wrote a large part of this code. `scripts/test.sh` runs all tests. MIT licence.
