# The local host

What a machine needs to serve the local model to staffetta. Everything here was measured on a
consumer GPU with 16 GB of VRAM. The local side is optional: with `STAFFETTA_LOCAL` off, every task
goes to Claude. Before you set it up, read [results.md](results.md): the local model's advantage on
the reference plan could not be told apart from noise.

## Ollama

- **Version.** Tested with Ollama 0.40.16. Claude Code talks to Ollama through its Anthropic-compatible
  API, which Ollama has had since 0.14.0.
- **Context: `OLLAMA_CONTEXT_LENGTH=65536`.** `STAFFETTA_CONTEXT` must have the same value (65536 by
  default). Claude Code does not know the model's name, so it assumes a 1-million-token window and
  never compacts. Ollama then cuts the start of the conversation and the model forgets the task.
  `STAFFETTA_CONTEXT` declares the real window to Claude Code.
- **Output reserve: `STAFFETTA_OUTPUT` (4000).** Claude Code compacts at the window minus the reserved
  output minus about 13k. With 16000 reserved, compaction started at about 36.5k tokens. Each
  compaction on the host took about 2.5 to 5 minutes. With 4000 it moved to about 49k.
- **Context cache: `OLLAMA_KV_CACHE_TYPE=q8_0`.** With MTP and an f16 cache the model does not fit in
  16 GB at 64k: 58/66 layers on the GPU, and generation drops to about 20 tok/s. With q8_0 it fits:
  66/66 layers, a cache of 2176.00 MiB. Flash attention must be on: without it Ollama has no q8_0
  cache. On the test host it was active.
- **Keep-alive.** The test host used `OLLAMA_KEEP_ALIVE=5m`. Loading the model from disk took 29.0 s.

## The model

The model used is Qwen3.8-27B GSQ-RCO IQ3_S with MTP, as the Ollama tag
`qwen3.8-gsq:iq3s-mtp-coding`. It is not in the Ollama library: it is created on the host from the
GGUF file `Qwen3.8-27B-GSQ-RCO-IQ3_S-mtp.gguf` of the Hugging Face repo
`ISTA-DASLab/Qwen3.8-27B-GSQ-RCO-GGUF`. Hugging Face does not expose that file as a tag for
`/api/pull`, so download it as a file, then create the model with `/api/create`:

- **Renderer and parser `qwen3.5`** (`"renderer":"qwen3.5","parser":"qwen3.5"`), as the Ollama library's
  Qwen tags use. With the GGUF's own Jinja template every call fails with "System message must be at
  the beginning.".
- **No image projector.** With it the model does not fit in 16 GB.
- **MTP through `draft_num_predict`.** MTP (multi-token prediction) is a head inside the GGUF that
  proposes several tokens; the model checks them in one pass. The output stays the same, only
  generation gets faster. Ollama does not turn it on by itself for a Hugging Face GGUF. With the
  parameter `draft_num_predict 3` in the tag it runs `--spec-type draft-mtp --spec-draft-n-max 3` on
  the internal head. Because the parameter is in the tag, it also applies to Claude Code. Measured:
  61.3–62.0 tok/s against 32.3–32.5 without MTP.
- **Sampling:** temperature 0.6 and presence_penalty 0.

Set `STAFFETTA_MODEL` to the tag name you create.

## Reasoning off

Claude Code always asks for adaptive reasoning, with high effort. The model then reasons at every
step. Removing the field is not enough: Ollama makes the model reason anyway. Only an explicit
`thinking: {"type":"disabled"}` turns it off, and Claude Code never sends it.

`ollama-proxy.py` does that. `implement-local.sh` starts it on a free local port, on the machine that
runs staffetta, and points Claude Code at it. Nothing to install on the host. With reasoning on, a
task took about ten times longer.

## One task at a time

There is one GPU, so the local tasks run one after the other. The same goes for other uses of the
GPU: a game that takes part of the VRAM pushes the model partly onto the CPU, slow, and the game
stutters. `STAFFETTA_HOST_STATUS_CMD` (below) is there to say "busy" in that case.

## Network

Ollama has no authentication. Anyone who can reach the port can use the model. Expose it only on a
network you trust: limit the firewall rule to your LAN or VPN addresses, and do not forward the port
on the router.

## Configuration

In `~/.config/staffetta/config.env` (or the file in `$STAFFETTA_CONFIG`):

```
STAFFETTA_LOCAL=on
STAFFETTA_OLLAMA_URL=http://gpu-box.local:11434
STAFFETTA_MODEL=qwen3.8-gsq:iq3s-mtp-coding
```

### Is the host free?

Without `STAFFETTA_HOST_STATUS_CMD`, the host is free when Ollama answers and off when it does not.
To say "busy" too, give a command that prints `free`, `busy` or `off`. staffetta reads the first word
and treats anything else as `off`. A task with the host `busy` goes to Claude.

```
STAFFETTA_HOST_STATUS_CMD="$HOME/bin/gpu-box-status.sh"
```

An example for a Linux host: busy when someone is logged in at the machine or a game is running.

```bash
#!/usr/bin/env bash
# Prints free, busy or off for the local model's host.
host=gpu-box.local
curl -s -m 3 -o /dev/null "http://$host:11434/api/version" || { echo off; exit 0; }
state=$(ssh -o BatchMode=yes -o ConnectTimeout=5 "$host" '
  if who | grep -qE " (tty[0-9]+|:[0-9]+)"; then echo busy
  elif pgrep -x steam >/dev/null; then echo busy
  else echo free
  fi' 2>/dev/null)
echo "${state:-busy}"   # if ssh fails, be safe: let Claude do the task
```

On a Windows host the same idea works through ssh: an interactive user's `explorer.exe` process
means someone is at the machine.

`STAFFETTA_HOST_ALWAYS=1` treats `busy` as `free`.

### Waking the host

If the host is off, staffetta runs `STAFFETTA_HOST_WAKE_CMD` and waits for Ollama up to
`STAFFETTA_WAKE_SECONDS` (default 180). If Ollama does not answer in time, the task goes to Claude.
With Wake-on-LAN:

```
STAFFETTA_HOST_WAKE_CMD="wakeonlan -i 192.0.2.255 AA:BB:CC:DD:EE:FF"
STAFFETTA_WAKE_SECONDS=180
```

Notes:
- The magic packet does not cross a VPN. Send it from a machine on the host's LAN, for example with
  `ssh <always-on machine> wakeonlan ...` in the command.
- Waking from power-off may need a firmware setting (wake on PCI-E) and, on Windows, Fast Startup
  turned off.
- On the test host Ollama answered 40 s to 74 s after the packet.

### Switching off when idle (optional)

An idea that worked on the test host: a scheduled job on the host powers it off when no model has
been in memory for 15 minutes and no user session is open. Ollama unloads the model after its
keep-alive, so the host switches itself off some time after the last task, and the wake command
brings it back.
