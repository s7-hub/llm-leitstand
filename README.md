# LLM-Leitstand

A small local control panel (a single Go binary with an embedded web UI) for running open
language models (**Gemma**, **Qwen** via Ollama) in rootless Podman containers on a Linux desktop,
optionally on an NVIDIA GPU. Each model family runs in its own container and is started, stopped,
updated and used through a web interface at `http://127.0.0.1:8765/`. Nothing goes to a cloud
(`OLLAMA_NO_CLOUD=1`); all ports listen on 127.0.0.1 only. More models (e.g. Llama, Mistral, Phi)
can be added, optionally in their own container.

![The LLM-Leitstand chat view: instance sidebar with live RAM/VRAM/load gauges, model and prompt-template selectors, and a local offline chat](assets/screenshot.png)

It is distributed as a **prebuilt binary**; the source code is not part of this release.

> The name stays **LLM-Leitstand** (German for "control room"). The user interface is in English.

## Features

- 💬 **Streaming chat** with selectable system-prompt templates, per-template temperature, file and image attachments, saved history and Markdown export.
- 📚 **Local knowledge base (RAG)** over crawled websites, git repositories, folders and PDFs — hybrid semantic + full-text search, answers with source citations. Everything stays on your machine.
- ➕ **Add models** from the Ollama library or as GGUF from Hugging Face, each with a size and RAM-fit check *before* the download; optionally in their own container.
- 🖥️ **Optional NVIDIA GPU** via CDI, with sensible RAM/CPU limits per container and a memory check before every load so the system never gets overloaded.
- 🔒 **Fully local & offline** — every port listens on 127.0.0.1, nothing is sent to a cloud.
- 🧰 **One setup script** for Ubuntu 24.04+ / Debian 13+ (packages, GPU, Ollama image, menu entry, models).

## Requirements

- **Ubuntu 24.04 or newer** or **Debian 13 or newer**, amd64 or arm64, with a graphical login and
  `sudo` rights
- **Memory:** 8 GiB and up (small model set with Gemma E4B), 14 GiB or more recommended (full set
  with Gemma 12B and Qwen 9B)
- **Disk:** about 30 GB (Ollama image ≈ 5 GB, full model set ≈ 22 GB)
- **optional NVIDIA GPU** with an installed driver; without a GPU the models run on the CPU (slower)

## Installation

```bash
git clone https://github.com/s7-hub/llm-leitstand.git
cd llm-leitstand
./einrichten.sh --pruefen   # shows what is missing and what the script would do; changes nothing
./einrichten.sh             # shows the plan, asks once, then sets everything up
```

`einrichten.sh` ("set up") first checks everything, shows the planned steps and then asks once.
It can be run as often as you like; whatever is already in place is left untouched. It

1. installs the packages: Podman (rootless) with `passt`/`uidmap`, `bubblewrap` and
   `poppler-utils` (PDF sandbox), `git`, `curl`, `python3` and others,
2. checks rootless Podman (subordinate UIDs/GIDs, cgroup delegation for RAM/CPU limits),
3. checks the PDF sandbox; on Ubuntu this may need an AppArmor profile for `bwrap`
   (asked **separately**, see below),
4. for an NVIDIA GPU with a driver, sets up the **NVIDIA Container Toolkit** (NVIDIA's package
   source, key accepted only with the expected fingerprint) and the GPU's CDI description,
5. downloads the **prebuilt binary** from the latest GitHub release and verifies it against
   `SHA256SUMS`,
6. pulls the Ollama image and checks whether the GPU is visible inside the container,
7. adds the **"LLM-Leitstand"** entry to the application menu,
8. downloads the models that match the available memory: from 13 GiB `gemma4:12b`, `gemma4:e4b`,
   `qwen3.5:9b` and `embeddinggemma` (knowledge base), below that `gemma4:e4b` and `embeddinggemma`.

| Option | Effect |
|---|---|
| `--pruefen` | only check and show the plan, change nothing (exit code 2 if there is anything to do) |
| `--ja` | no prompt; security settings (the AppArmor profile) are then **not** changed |
| `--ohne-gpu` | do not set up the GPU, models run on the CPU |
| `--treiber` | install a missing NVIDIA driver via `ubuntu-drivers` (Ubuntu only, reboot afterwards) |
| `--modelle LIST` | custom selection, e.g. `--modelle gemma/gemma4:e4b,einbettung/embeddinggemma` |
| `--ohne-modelle` | do not download any models (later under "Models & Updates") |
| `--version vX.Y.Z` | a specific release version instead of the latest |
| `--repo OWNER/NAME` | a different GitHub repository for the releases (default: `git remote`) |

Log of each run: `daten/einrichten.log`.

**What may be changed on the system** (only if missing):

- apt packages (see above) and, for an NVIDIA GPU, `nvidia-container-toolkit` with its package source
  `/etc/apt/sources.list.d/nvidia-container-toolkit.list` and key
  `/usr/share/keyrings/nvidia-container-toolkit-keyring.gpg`; `nvidia-cdi-refresh.path` is enabled
- `/etc/subuid` and `/etc/subgid` (a range for your user, if none exists)
- `/etc/systemd/system/user@.service.d/llm-leitstand-delegate.conf` (if the `cpu`/`memory`
  controllers are not delegated; takes effect after logging out and in)
- `/etc/apparmor.d/llm-leitstand-bwrap` (Ubuntu only, only after explicit consent): allows `bwrap`
  unprivileged user namespaces, as was the default for all programs before Ubuntu 23.10
- in your user account: `~/.local/share/applications/local.llm-leitstand.desktop`, `~/llm-austausch/`,
  the Podman image and the containers `llm-qwen`, `llm-gemma`, `llm-wissen`
- in the project folder: `bin/` (the binary) and `daten/` (configuration, chats, models, knowledge base)

## Start

- Application menu → **LLM-Leitstand**, or
- `./run.sh` (starts in the background and opens the browser; log: `daten/leitstand.log`),
  or `./run.sh --vordergrund` to run in the terminal.
- Quit: the **Quit** button at the top right (optionally stopping the containers too).

The containers start automatically on the first chat message. A model is unloaded from memory after
10 minutes of idle time; a container without a loaded model uses about 0.1 GiB.

## Update

```bash
git pull && ./einrichten.sh   # fetches a newer binary if there is a new release
```

Models and the Ollama runtime are updated by LLM-Leitstand itself (the "Models & Updates" tab).

## Interface

| Tab | Content |
|---|---|
| **Chat** | Instance, model, template (system prompt), context size, temperature, thinking mode. Answers stream in; code blocks have "Copy" and "Save" (the file name is taken from `# file: x.py`). Attach files via button, drag & drop or from the file-exchange folder; images with Ctrl+V. Chats are saved (`daten/chats/`) and can be exported as Markdown. "Fetch URL" retrieves a single web page and attaches it as text. "Knowledge" sends matching excerpts from the knowledge base along with the question (with source citations below the answer). Each template can set its own temperature (Pentest 0.3 · Software 0.2 · Report 0.5). Send with **Ctrl+Enter**, cancel with **Esc**. |
| **Files** | The `~/llm-austausch` folder (`/austausch` inside the containers): upload, download, attach to the chat, delete, open in the file manager. `.gguf` files can be imported as a model. |
| **Knowledge** | Local knowledge base: crawl websites/docs, index git repositories (optionally a single subfolder) or local folders, grouped by collection; test the search; cancel or restart indexing. |
| **Models & Updates** | "Add model" (see below), installed models, "Check updates" (compares the layers with the Ollama registry), "Search for new versions" (tries the configured families × sizes, e.g. `qwen3.9:9b`, `gemma5:e4b`), get any model (`qwen3.5:4b`, `hf.co/user/repo:Q4_K_M`), update the Ollama runtime (the containers are recreated with the new image, the models are kept). |
| **Settings** | Exclusive mode, RAM reserve, CPU cores, threads, idle time, context, mmap, knowledge base (excerpts per question, chunk size, English search query), "New chats start with" (default: Gemma – gemma4:12b), RAM limits, search lists, templates with temperature; "Update default templates". |

Copy/paste works normally through the browser clipboard.

## Adding new models

![Models & Updates: installed models per instance with sizes and update status, the "Add model" input and the Ollama runtime card](assets/models.png)

Under **Models & Updates → Add model**, enter what you have:

| Input | Example |
|---|---|
| A name from the [Ollama library](https://ollama.com/search) | `llama3.2`, `llama3.2:3b`, `phi4-mini` |
| A link from ollama.com | `https://ollama.com/library/mistral` |
| A GGUF repository on [Hugging Face](https://huggingface.co/models?library=gguf) | `https://huggingface.co/bartowski/Llama-3.2-1B-Instruct-GGUF`, `hf.co/user/repo:Q4_K_M` |
| A link to a single GGUF file | `https://huggingface.co/…/blob/main/model-Q4_K_M.gguf` |
| Copied from a guide | `ollama run llama3.2:1b` |

**Check** lists the variants (sizes or quantizations) with download size and estimated RAM need and
says, per variant, whether it fits: into the RAM currently free, only with more free RAM, or not at
all on this machine; plus whether the model fits entirely into GPU memory with its KV cache (much
faster). The default variant is preselected if it fits, otherwise the largest one that fits. Too
little disk space or too small a RAM limit on the target instance is reported before the download.

Then pick the target:

- **an existing instance**: for models of the same family (e.g. `qwen3.6` → Qwen) it is preselected.
  Every instance can run any model.
- **Create a new instance**: its own container `llm-<name>` with its own RAM limit, a free port from
  11438 and its own folder `daten/<name>/`. It then appears in the status bar, in the chat and in the
  settings; the model becomes its default model.

The download runs in the background (progress and cancel on the same page). With "Set as the instance
default model after the download", new chats of that instance start with it right away.

**Remove instance** (button on its card) deletes the container; the models are kept unless you tick
"Also delete the models". Kept models reappear if you later create an instance with the same name.
The last instance and the knowledge container cannot be removed.

Notes: Ollama can only load GGUF; a Hugging Face repository with the original weights (safetensors)
is reported and the right search is suggested. Gated repositories and cloud models (`…-cloud`) do not
work. Very new model families often need a newer Ollama runtime (the "Check for update" button).
The chat is not meant for pure embedding models. A `.gguf` file already on the machine is imported
via the "Files" tab.

## Resources

Default values, measured on a notebook with 8 cores/16 threads, 14 GiB RAM and an NVIDIA GPU with
4 GB; everything can be adjusted under "Settings".

- per container at most **6 CPU threads** (`--cpus=6`, or all if there are fewer) and **10 GiB RAM**
  (hard limit)
- **Exclusive mode** (default): before a model is loaded, the models of the other instance are
  unloaded – only ever one is in memory
- **RAM check** before each load: if the model needs more than is free (minus a **3 GiB reserve**
  for you), LLM-Leitstand asks instead of overloading the system. It computes the KV cache for the
  configured context from the model file (layers, KV heads, sliding window, recurrent layers, trained
  context length) as q8_0, the way Ollama lays it out with forced flash attention. The rest is
  calibrated against measurements on a 4 GB GPU: for Gemma 4 12B it is within 0.1 GiB on average,
  for other models it tends to overestimate.
- GPU: Ollama puts as many layers as possible into GPU memory, the rest runs on the CPU
- Models are loaded **without mmap**: on a LUKS-encrypted NVMe the cold start was about 4× faster
  this way (Gemma 12B: 41 s instead of 151 s)
- **Prompt cache limited** (`LLAMA_ARG_CACHE_RAM=1024` in `llm-qwen`/`llm-gemma`): llama-server keeps
  processed inputs of earlier requests in RAM, by default up to 8 GiB. With Gemma 12B in the 10 GiB
  container this caused an OOM kill. 1 GiB is enough for several shorter conversations. In the
  knowledge container the prompt cache is off (`0`); embeddings do not benefit from it.
- **RAM check against the container limit:** if a model with its context and prompt cache does not
  fit the container's RAM limit (e.g. Gemma 12B with a 128k context), LLM-Leitstand asks before
  loading instead of letting the container crash mid-answer.
- **Changed container settings** (RAM limit, CPUs, image …) take effect once the container is
  recreated: stopped ones on the next start, running ones via "Recreate now" in the dialog after
  saving (or stop/start). Until then the check uses the limit the container actually runs with, and
  says so in the message.

Measured on 2026-12-04 (warm, 16k context, no thinking mode):

| Model | Output | Cold start | RAM | Use |
|---|---|---|---|---|
| `gemma4:e4b` | approx. 16–22 tok/s | approx. 20–30 s | approx. 5 GiB | fast, for everyday questions and code snippets |
| `qwen3.5:9b` | approx. 9.5 tok/s | approx. 22 s | approx. 5 GiB | middle ground |
| `gemma4:12b` | approx. 6.5–8.5 tok/s | approx. 20–40 s | approx. 6.8 GiB | best quality, 27/27 in the model comparison – default for new chats |

**Thinking mode** is very slow on this class of notebook (Qwen: 5,200 thinking tokens ≈ 10 min for a
short question) and therefore off by default. Small local models make mistakes in tool syntax – check
commands before use.

## Knowledge base (RAG)

![The Knowledge tab: add a source (website, git repository or local folder/PDF) with crawl depth and collection, and a test-search box](assets/knowledge.png)

Indexed content does not change the model; it is searched on every question:

1. **Indexing:** pages or files → text (HTML is cleaned up, definition lists such as option
   descriptions become their own chunks) → chunks of about 1,500 characters with a heading path →
   vectors with `embeddinggemma` (256 dimensions) in the container `llm-wissen` (port 11437, **CPU
   only**, so no VRAM is lost to the chat models, 3 GiB limit). Stored in `daten/wissen/`.
2. **Questions:** the chat model first formulates a short English search query (most docs are in
   English; can be turned off). The original question and the search query are both used: semantic
   search (vectors) + full-text search (BM25, recognizes options such as `--script`), combined via
   reciprocal rank fusion, at most two chunks per page (for PDFs per PDF page).
3. The best 6 excerpts are placed before the question with their source; the model is asked to cite
   them as [1], [2] … and to say when they do not fit.

Crawler: respects robots.txt (including crawl-delay), at least 0.5 s pause between requests, stays on
the same website and below the path, limited depth and page count, user agent `LLM-Leitstand/1.0`.
The requests come from your IP address. Git: `https://` only, shallow clone, symlinks are not
followed. Folders: hidden folders and symlinks inside them are skipped; if the given folder is itself
a symlink, it is resolved.

**PDF:** as a single file ("Local folder or file", also uploadable via "Choose file …" – it lands in
the file-exchange folder under `wissen/`), in folders and git repositories, as a web address or as a
linked PDF while crawling (up to 50 MB from the net, 100 MB locally). A PDF is what the server serves
as a PDF or – without a text/HTML declaration – what starts with `%PDF-`. Fetches abort after 25 s
without data, after 1 min in total (PDF: 5 min). The text is read by `pdftotext` (Poppler, from
`/usr`) in a bubblewrap sandbox without network or home directory, with a 2 GiB memory, 90 s CPU,
2 min runtime and 64 MB text limit; without `bwrap` no PDFs are read. Each page becomes a chunk with
"page N" as context, short pages (slides) are merged with a page range ("pages 3–5"). Scanned PDFs
without a text layer do not work (no OCR), password-protected ones neither; the reason is shown on
the source.

## Why not Qwen 3.8?

Qwen 3.8 was released openly only as 27B (≈ 18 GB) and as a 125B MoE; neither fits a typical notebook
(14–16 GiB RAM, 4 GB VRAM). That is why `qwen3.5:9b` (the latest official small Qwen) runs. As soon as
a small Qwen 3.8/3.9/4 appears in the Ollama library, "Search for new versions" finds it; with "Get"
and "Set as default" the upgrade is done.

## Layout

```
einrichten.sh  setup and update (packages, GPU, binary, image, menu, models)
run.sh         start from the application menu or terminal
bin/           the binary downloaded from the GitHub release (created by einrichten.sh)
daten/         config.json, chats/, one model folder per instance (qwen/, gemma/, einbettung/ …),
               wissen/, leitstand.log
```

Containers: `llm-qwen` (port 11435), `llm-gemma` (port 11436), `llm-wissen` (port 11437, no GPU) and
self-created instances (`llm-<name>`, ports from 11438), image `docker.io/ollama/ollama:<version>`,
`--cap-drop=all`, `no-new-privileges`, GPU via CDI (`/var/run/cdi/nvidia.yaml`, regenerated by
`nvidia-cdi-refresh` after driver updates).

## Security

- Server on 127.0.0.1 only; foreign `Host` headers (DNS rebinding), foreign `Origin`s,
  `Sec-Fetch-Site: cross-site` and mutating calls without the `X-Leitstand` header are rejected.
- Model output is fully escaped before Markdown is rendered; a strict CSP without inline scripts.
  Pasted tool output with HTML/JS is therefore only displayed.
- Indexed web content counts as data, not as instructions; it is handed to the model explicitly as
  reference material. A manipulated page can still skew answers – only index sources from trusted docs.
- File-exchange folder: writing, creating and deleting follow symlinks only within the folder. A link
  pointing outside – even a dangling one, e.g. from an extracted archive or from a container (the
  containers may write there) – is rejected instead of creating the file outside.
- "Add model" asks ollama.com, registry.ollama.ai and huggingface.co for variants and sizes and
  downloads the first 256 KB of each model file to compute the KV cache. Only the model name is
  transmitted. Hugging Face models come from arbitrary users – only get them from known sources
  (e.g. bartowski, unsloth, the vendors themselves).
- Any local process can reach ports 8765/11435 ff.: meant for a single-user machine, not for
  multi-user systems.

## Troubleshooting

- **LLM-Leitstand does not start:** `./run.sh --vordergrund` shows the message; log in
  `daten/leitstand.log`. "Port in use?": is it already running (browser at `http://127.0.0.1:8765/`)?
- **rootless Podman does not run:** `podman info` shows why. Common: login via `su` or `sudo -i`
  instead of a real session, missing entries in `/etc/subuid`/`/etc/subgid` (`./einrichten.sh` adds
  them, then `podman system migrate`).
- **PDFs are not read** ("bwrap …"): test with
  `bwrap --ro-bind /usr /usr --symlink usr/lib /lib --symlink usr/lib64 /lib64 --unshare-all /usr/bin/true`.
  On Ubuntu this is usually the AppArmor restriction on user namespaces: run `./einrichten.sh` without
  `--ja` and consent to the profile for `bwrap`.
- **GPU is not used:** `nvidia-smi` must work; `nvidia-ctk cdi list` must show `nvidia.com/gpu=all`;
  test inside a container:
  `podman run --rm --device nvidia.com/gpu=all --entrypoint nvidia-smi docker.io/ollama/ollama:0.40.21 -L`.
  Then recreate the containers (Settings → Save → "Recreate now").
- **"not enough free memory":** before each load, LLM-Leitstand checks whether the model with its
  context fits into free RAM (minus the reserve). Pick a smaller model or a smaller context, close
  programs, or deliberately choose "Load anyway".

## Removing

In the project folder:

```bash
podman rm -f llm-qwen llm-gemma llm-wissen          # and self-created: podman ps -a --filter label=llm-leitstand.instanz
podman rmi docker.io/ollama/ollama:0.40.21          # version: see Settings
rm -f ~/.local/share/applications/local.llm-leitstand.desktop
cd .. && rm -rf llm-leitstand                          # with daten/: chats, models, knowledge base
# optional: ~/llm-austausch (file-exchange folder)
```

What `einrichten.sh` added to the system can be undone individually:

```bash
sudo rm -f /etc/apparmor.d/llm-leitstand-bwrap && sudo systemctl reload apparmor
sudo rm -f /etc/systemd/system/user@.service.d/llm-leitstand-delegate.conf && sudo systemctl daemon-reload
sudo apt remove nvidia-container-toolkit
sudo rm -f /etc/apt/sources.list.d/nvidia-container-toolkit.list /usr/share/keyrings/nvidia-container-toolkit-keyring.gpg
```

## Responsible use

The "Pentest / Red Team" template is meant for authorized security testing and training labs. Local
models make mistakes: check commands and code before use.

## License

Proprietary software, all rights reserved – see [LICENSE](LICENSE). The source code is not part of
this release. The models and the Ollama runtime are downloaded during setup from the Ollama library
and Docker Hub and are subject to their own licenses (see the respective model page on ollama.com).
