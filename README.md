<img width="256" height="256" alt="icon" src="https://github.com/user-attachments/assets/354eaccd-eb7e-482c-b020-6663df060826" />

I made this for rating game soundtracks with friends.

## tldr

- Roster, OSTs, ratings, and a notes scratchpad 
- Daily listening batches that the host can reorder and pin
- Shows rankings, score spread, rater stats, and slice eliminations
- Finds cover art, plays audio in the app, and remembers titles from past rounds so they aren't submitted twice
- Exports standings as CSV, Markdown, or HTML


<img width="901" height="687" alt="Screenshot 2026-10-17 at 9 38 58 PM" src="https://github.com/user-attachments/assets/5772b51e-1f86-4288-9dec-9268a40822a4" />

## Apps

- `OSTTracker/` is the SwiftUI app for iPhone and Mac.
- `clients/windows/` is the WinUI 3 client for Windows (x64 + arm64).
- `clients/linux/` is the GTK4 client for Linux (x86_64 + aarch64).

## Running it

Desktop builds, when available, are on GitHub Releases. To build the Mac app from source, run `./install.sh --launch`. For a development build, `./dev.sh` runs the app directly from the repo.

For iPhone, run `cd OSTTracker && xcodegen generate`, open `OSTTracker.xcodeproj`, and choose the `OSTTrackerIOS` scheme. It targets iOS 26 or later. You can install it from Xcode with a Personal Team; TestFlight needs an Apple Developer Program membership.

See [CONTRIBUTING.md][1] for the test and build commands.

[1]: CONTRIBUTING.md

## Local OST assistant

The macOS assistant defaults to **Qwen 3.5 9B with 4-bit MLX weights**, running
in a bundled native MLX Swift helper. Download the pinned checkpoint once:

```sh
python3 scripts/download-assistant-model.py
```

The resumable installer verifies weight SHA-256 hashes and writes a manifest to
`~/Library/Application Support/OSTTracker/Models/Qwen3.5-9B-4bit`. Weights are
about 6 GB on disk and are not committed or bundled into the application.
Settings → AI assistant lets you change the model folder, release idle model
memory, or select Apple Foundation Models or a configured Ollama server.
The helper isolates model memory failures from the main app. Native 9B inference is Mac-only; iPhone supports Apple or Ollama.

All providers share read-only tools for the full roster (including unrated
entries), every stored individual vote, batches and pins, notes, History,
retired-round rating archives, Stats, and elimination. Queries are paginated;
exact statistics reuse the Stats screen's calculations. Historical row IDs and
archived OST IDs are distinct. A History-only import cannot supply votes that
were never preserved; deleted historical names may also be unavailable.
Answers expose retrieved current OST and History records as clickable cards.
Chat remains in memory across tabs until New chat or application exit.
Disabling notes or history resets the conversation before another request.

The native backend uses upstream compiled Qwen decoding, text-only loading,
bounded prefill batches, quantized attention caches, warm prompt reuse, streamed
UI updates, and idle unloading. It reports throughput and memory after a reply.
An 8 GB Mac has limited headroom for this model; benchmark with the apps you
normally keep open. No system-wide memory settings are changed.

For a repeatable Release-mode benchmark with synthetic OST records and real
tool round-trips:

```sh
xcodegen generate --spec OSTTracker/project.yml
xcodebuild -project OSTTracker/OSTTracker.xcodeproj -scheme OSTAssistantBench \
  -configuration Release -derivedDataPath OSTTracker/build build
OSTTracker/build/Build/Products/Release/OSTAssistantBench
```

The benchmark compares cold/repeated baseline queries with cold/warm tuned
queries and emits JSON containing latency, throughput, memory, cache reuse,
tool-call counts, and the final evidence-based answers.

