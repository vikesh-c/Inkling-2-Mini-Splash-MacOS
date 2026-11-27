# Inkling 2 Mini · Apple Silicon · Splash

[Inkling 2 Mini](https://huggingface.co/thinkingmachines/Inkling-2-Mini) on a 48 GB Mac, served by [Splash](https://github.com/incoai/splash) with the [DFlash 2](https://huggingface.co/incoai/Inkling-2-Mini-DFlash2) draft: four concurrent requests, a 256K context cap each, no admin step, and no benchmark code.

| Measured on an M5 Pro with 48 GB | |
|---|---|
| Decode, one stream | 82.2 tok/s on prose, 109.7 tok/s on code |
| Decode, four streams | 181.8 tok/s on prose, 211.6 tok/s on code, all streams together |
| Prefill | about 1,850 tok/s up to 8K tokens, 697 tok/s at 260K |
| Memory | a 36 GiB budget: 19.79 GiB fixed, 16.08 GiB of KV for 1,000,480 tokens |

Everything here was measured on exactly one machine, a MacBook Pro with an M5 Pro (20-core GPU) and 48 GB of unified memory. [Performance](#performance) and [Benchmark](#benchmark) say how; [Limits](#limits) says what is not proven.

## Quick start

```bash
./scripts/bootstrap.sh
```

One command takes a stock Mac from zero to a serving model. It checks the machine, installs Splash through Homebrew when needed, downloads the pinned weights (about 20.5 GB the first time), checks every file against its sha256 and starts the server. It is safe to re-run.

The server then answers on `http://127.0.0.1:8000`:

- **Endpoint:** `http://127.0.0.1:8000/v1` for OpenAI clients (Chat Completions, Responses and Completions). Anthropic Messages works too.
- **Model name:** `inkling-2-mini`.
- **Key:** created on first start in `~/.config/inkling-2-mini-splash/splash.key` and never printed.
- **Commands:** `./scripts/status.sh` shows the memory plan, `./scripts/probe.sh` runs three API checks (reasoning, reasoning effort none, and a tool call), and `./scripts/stop.sh` stops the server.
- **Settings:** copy `config/profile.example.json` to `config/profile.json` to change any of them. That copy is never committed.

## Requirements

- macOS 26.4 or later on an Apple M3 or newer, which is what Splash asks for.
- 48 GB of unified memory. It is the only measured tier: `bootstrap` and `start` refuse less and print a note on more.
- `python3`, which the Xcode Command Line Tools provide, and [Homebrew](https://brew.sh).
- Splash 1.7.3, which `bootstrap` installs. Every number here was measured on it, so `bootstrap` and `start` refuse another version unless `SPLASH_ALLOW_UNTESTED=1` is set.

## Configuration

| Setting | Value |
|---|---|
| Model | `thinkingmachines/Inkling-2-Mini`, the official NVFP4/MXFP8 checkpoint at a pinned revision |
| Draft | `incoai/Inkling-2-Mini-DFlash2` at a pinned revision, for speculative decoding |
| Context | 262,144 tokens (256K) per request; the model's native window is 1,048,576 |
| Concurrency | 4 requests at once; further requests wait in the queue |
| Memory | `--max-memory 36G`, with INT8 KV and bf16 activations |
| Cache | the prefix cache persists across restarts (up to 32 GiB on SSD); weights stay loaded between requests |
| Sampling | temperature 1.0 over every token, with no top-p, top-k, min-p or penalty, unless a request sets its own. These are Splash's defaults for this family and match what Thinking Machines publishes |
| Binding | `127.0.0.1:8000` only, with an API key |

Splash leaves the experts as published (NVFP4 in layers 0–19, MXFP8 in 20–23) and loads the BF16 attention projections and output head as 8-bit. Inco measures that at a mean KL of 0.0024 nats from BF16 and the same top token at 98.7% of positions. The vision tower is kept, and the model's own MTP head is not loaded: the DFlash 2 draft drafts instead.

## Memory and context

After 19.79 GiB of fixed runtime, one shared pool of 16.08 GiB serves every request and the prefix cache together: 1,000,480 tokens at 16.5 KiB each.

| Load | KV needed | Fits? |
|---|---:|---|
| 1 request × 256K | 4.42 GiB | yes |
| 4 requests × 128K | 9.4 GiB | yes, with room for the prefix cache |
| 3 requests × 256K | 13.3 GiB | yes |
| 4 requests × about 237,000 tokens | 16.0 GiB | only once cached prefixes have been evicted |
| 4 requests × 256K | 17.7 GiB | no, about 10% over |

Each request also holds 97 untrimmed pages (0.29 GiB) as its resume window. When the pool fills, Splash evicts cached prefixes first and then makes requests wait; it does not crash.

**No admin step.** Nothing here changes a system setting. A stock 48 GB Mac on macOS 26.4 reports a recommended GPU working set of 37.44 GiB (78% of RAM), so Splash's automatic budget would be 36.44 GiB and the explicit `36G` governs. The plan read under the default limit is recorded in [`results/status-default-wired-limit.json`](results/status-default-wired-limit.json), and the benchmark ran under it. A larger `--max-memory` is capped at the automatic budget unless the kernel's wired-memory ceiling is raised too, which this recipe does not need. If macOS refuses memory before Splash's own budget acts ([incoai/splash#856](https://github.com/incoai/splash/issues/856)), keep `--max-memory` below that ceiling.

## Performance

Measured with sparkDash on 2026-11-26 against the configuration above. Every figure, with the per-run values behind it, is in [`results/sparkdash-2026-11-26.json`](results/sparkdash-2026-11-26.json).

**Decode**, tok/s, mean of 3 jobs. Every stream generates exactly 400 tokens, reasoning included:

| Parallel requests | Prose per stream | Prose total | Code per stream | Code total |
|---:|---:|---:|---:|---:|
| 1 | 82.2 | 82.2 | 109.7 | 109.7 |
| 2 | 62.0 | 110.8 | 79.1 | 150.3 |
| 3 | 55.3 | 155.0 | 71.1 | 178.1 |
| 4 | 48.7 | 181.8 | 60.9 | 211.6 |

**Prefill**, single stream, cold prompts:

| Prompt tokens | Prefill | Time to first token |
|---:|---:|---:|
| 1,060 | 1,855.6 | 0.68 s |
| 2,082 | 1,833.7 | 1.23 s |
| 4,130 | 1,880.2 | 2.31 s |
| 8,224 | 1,837.2 | 4.60 s |
| 16,417 | 1,735.3 | 9.63 s |
| 32,800 | 1,620.5 | 20.48 s |
| 65,570 | 1,374.9 | 48.00 s |
| 131,106 | 1,040.0 | 126.46 s |
| 260,033 | 696.9 | 373.81 s |

- Four streams decode at 2.2 times one stream on prose and 1.9 times on code; each stream then runs at 56 to 59% of its single-stream speed.
- Code decodes faster than prose, most likely because the draft's proposals are accepted more often on code reasoning. Acceptance was not measured.
- On the decode jobs the time to the first token averaged 151 to 179 ms with one stream and about 280 ms with four. A new 260,033-token prompt waits about six minutes.
- A follow-up turn on a cached conversation is cheap: in a separate multi-turn check, the first token came after 0.1 to 0.4 s at 27K to 245K of context.

## Benchmark

The benchmark is [sparkDash](https://github.com/MiaAI-Lab/sparkDash) by Mia's AI Lab, run unmodified from a second machine over a private network. This repo contains no benchmark code; the settings are listed here so that the run can be repeated.

- **Decode:** three jobs per prompt type, prose and code, each started with `concurrencies [1, 2, 3, 4]` and `maxTokens 400`. A job sends one warm-up request, then ten streams in waves of 1, 2, 3 and 4 that start together. Requests carried `temperature 0`, `top_p 1`, `min_tokens 400` and `ignore_eos true`.
- **Prefill:** one job with `contextSizes [1024, 2048, 4096, 8192, 16384, 32768, 65536, 131072, 260000]`: a single stream, 8 output tokens, sparkDash's own filler-text prompts, and three samples per size up to 32K, two at 64K and 128K, one at 260K.
- **Reasoning effort:** `minimal`, set by a small relay on every chat request because Splash has no true thinking-off and sparkDash drops fields it does not know. Reasoning is low, not zero: prose streams produced 46 to 362 reasoning chunks, and code streams mostly reasoned up to the 400-token cap.
- **Definitions**, sparkDash's own: a stream's rate is its tokens divided by the time from its first to its last token, timed on the client; the total is all tokens of a wave divided by the window from the earliest first token to the latest last token; prefill is prompt tokens divided by the server's own prompt time.
- **Isolation:** jobs ran one after another with 20-second gaps. The 94 requests all completed; nothing was spilled to SSD and no allocation was refused.

## Limits

- The figures are transcribed from the benchmark operator's run report. The raw job files are not in this repo, and the sparkDash version was not recorded. sparkDash's defaults for temperature and thinking changed in releases 2.70 and 2.90, so compare only with runs at the settings above.
- The figures were taken through the relay, not on the machine itself, and the fixed prompts let the prefix cache serve later waves partly from cache.
- One machine and one Splash version have been tested.

## Install notes

- **The first run downloads about 20.5 GB** anonymously from huggingface.co, unless `HF_TOKEN` is set. Splash has no install command, so `bootstrap` lets one online start install the selection, stops it, checks what Splash recorded and every file's sha256, and only then starts the server offline.
- **Every later start is offline.** An online start resolves the draft to its repository's current head even with a pinned revision ([incoai/splash#868](https://github.com/incoai/splash/issues/868)), so `start.sh` refuses to serve any revision other than the pinned ones.

### Troubleshooting

- **`401 … Repository Not Found` during the install.** Splash sends whatever `hf auth login` token is saved on the Mac, and an expired one turns a public fetch into a 401. Unless `HF_TOKEN` is set, the scripts make the download anonymous and leave the saved login alone; `hf auth login` renews it.
- **`bootstrap` or `start` refuses your Splash version or your Mac.** Re-run with `SPLASH_ALLOW_UNTESTED=1`. The numbers in this README do not then apply.
- **Greedy or seeded answers differ from run to run.** That is `--verify-rows auto`. Set `"verifyRows": "all"` in `config/profile.json` to make them repeat.
- **The model reasons even at `reasoning_effort: "none"`** ([incoai/splash#854](https://github.com/incoai/splash/issues/854)), so leave room for reasoning in the output limit. `max_tokens` defaults to 16 when omitted.
- **A quoted `<|end_message|>` in an answer** makes Splash's chat parser treat it as a message boundary, so reasoning spills into `content` and the answer is cut short ([incoai/splash#867](https://github.com/incoai/splash/issues/867)).

## Repository layout

```
scripts/   bootstrap, start, stop, status, probe, validate, common
config/    profile.example.json: pins, sizes, sha256 values and launch flags
results/   sparkdash-2026-11-26.json (the benchmark) and status-default-wired-limit.json (the memory plan)
```

`./scripts/validate.sh` is what CI runs: script syntax, JSON validity, the profile's invariants, the README's tables against the results file, and forbidden content.

## Credits

- **Inkling 2 Mini** is by [Thinking Machines Lab, Inc.](https://thinkingmachines.ai/model-card/inkling-2-mini/), Apache-2.0, with its [Model Acceptable Use Policy](https://thinkingmachines.ai/model-acceptable-use-policy/). This repo serves the official checkpoint and redistributes no weights.
- **Splash** and the **DFlash 2** draft are by [Inco AI](https://inco.ai), Apache-2.0. Running Inkling 2 Mini on Splash with the draft is their recipe; this repo adds the 48 GB configuration, the measurements and the scripts. As the draft's card asks, cite [DFlash 2: Keep Drafting Parallel](https://inco.ai/blog/dflash2/) and *DFlash: Block Diffusion for Flash Speculative Decoding* by Jian Chen, Yesheng Liang and Zhijian Liu ([arXiv 2602.06036](https://arxiv.org/abs/2602.06036)).
- The benchmark was measured with [sparkDash](https://github.com/MiaAI-Lab/sparkDash) by Mia's AI Lab, Apache-2.0.

This project is not affiliated with or endorsed by Thinking Machines Lab, Inco AI or Mia's AI Lab.

## License

[MIT](LICENSE) for repository material. Model weights, draft weights and Splash keep their upstream terms; this repo redistributes none of them.
