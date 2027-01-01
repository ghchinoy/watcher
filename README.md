# 👁️ Watcher for Beads

<p align="center">
  <em>A beautiful, native macOS graphical interface for <a href="https://github.com/steveyegge/beads">Steve Yegge's beads (bd)</a> issue tracker.</em>
</p>

<img width="969" height="746" alt="Image" src="https://github.com/user-attachments/assets/dfa3196f-374b-458c-8b1f-74ec5a0df2a5" />

---

**Watcher** is a desktop application built specifically for macOS that brings your local `bd` repositories to life. It reads directly from your `.beads` databases and provides a rich, visual way to manage your tasks, bugs, and epics without leaving the comfort of a native UI.

## ✨ Features

- **🍎 Native macOS Design & Accessibility:** Built with `macos_ui`, Watcher feels right at home on your Mac — complete with glassmorphic sidebars, native macOS Menu Bar parity (`File`, `Edit`, `View`), keyboard shortcuts & Full Keyboard Access, VoiceOver semantics, WCAG AA light/dark contrast, and reduced-motion support.
- **⚡️ Live Reloading:** Watcher consumes the `bd events tail --follow` durable change feed (when `events-journal` is enabled) alongside `.beads/backup/` file watching and a configurable safety heartbeat, so CLI and AI agent mutations appear instantly.
- **🏷️ Labels & Filtering:** Display, add, remove, and filter issues by labels across views using the native label picker and filter chip bar.
- **🗂️ Multi-Project Management:** Add as many local repositories as you want to the sidebar. Seamlessly jump between contexts in milliseconds.
- **🌳 Hierarchical Tree View:** Visualize your Epics, Tasks, and Subtasks exactly how they relate to each other, complete with native disclosure triangles to expand or collapse complex trees. Blocked issues surface a red indicator; hub issues show how many others depend on them.
- **📋 Kanban Board:** See the flow of your work at a glance with automatically organized columns for Open, In Progress, and Closed issues. Blocked cards show a live "Blocked by N" badge.
- **✅ Ready Queue:** A flat, priority-sorted list of only the actionable issues right now — open, unblocked, nothing waiting on them. Mirrors `bd ready`.
- **🚫 Blocked View:** Every impediment in one place with its open blockers listed inline, so you can triage what to unblock first. Mirrors `bd blocked`.
- **🕸️ Dependency Graph:** Visualize the `blocks` DAG — which issues are in critical-path chains and which are indirect impediments — including edges that cross epic boundaries.
- **🔍 Issue Inspector:** Click any issue to slide out a detailed inspector panel. Shows Hierarchy (parent/children), Blocked By / Blocks, Related and Discovered-from links, and lets you add new dependency edges directly from the UI.
- **🤖 AI Terminal Orchestration:** Run AI Health Assessments and Planners transparently! Watcher seamlessly orchestrates `tmux` sessions in the background and can launch your preferred terminal emulator (Ghostty, iTerm2, or Terminal.app) so you can watch the AI agent work in real-time, approve commands, and retain context across sessions.
- **🤖 Native AI Integration:** Direct Gemini API or Vertex AI (`firebase_ai`) integration defaulting to **Gemini Helium (`gemini-helium`)** for grounded Dashboard health insights, one-click recommendations, and background task summarization.

## 🚀 Getting Started

### Prerequisites

1. Ensure you have the [beads (`bd`) CLI](https://github.com/steveyegge/beads) installed and initialized in at least one local repository.
2. Install the [Flutter SDK](https://docs.flutter.dev/get-started/install/macos).
3. Ensure you have `tmux` installed (`brew install tmux`) for AI Terminal Orchestration features.
4. Ensure you have `icu4c` installed (`brew install icu4c`) for compiling the Go daemon with the latest `beads` dependency. (The `Makefile` dynamically locates it using `brew --prefix icu4c` to support custom Homebrew installation paths).

### 🤖 AI Setup (Direct Gemini API or Vertex AI)

Watcher supports both the **Direct Gemini API** (using an API key in Settings) and **Firebase AI Logic** with the **Vertex AI** backend.

For **Direct Gemini API**:
1. Open Watcher Settings (`Cmd + ,`), select **Direct Gemini API**, and enter your Gemini API key.
2. Watcher defaults to **Gemini Helium (`gemini-helium`)** in the `global` region. You can add additional models or change the default from the Settings panel.

For **Firebase AI Logic (Vertex AI)**:
1.  **Install Firebase CLI:**
    ```bash
    npm install -g firebase-tools
    ```
2.  **Configure Firebase:**
    In the project root, run:
    ```bash
    flutterfire configure --project=YOUR_GCP_PROJECT_ID
    ```
    Select `macos` as the supported platform. This will generate `lib/firebase_options.dart`.
3.  **Enable APIs:**
    Ensure the **Vertex AI API** is enabled in your Google Cloud Console for the selected project.
4.  **Configure Watcher:**
    - Open Watcher Settings (`Cmd + ,`), select **GCP Vertex AI**, and enter your **GCP Project ID**.
    - Watcher defaults to **Gemini Helium (`gemini-helium`)** in the `global` region. You can add additional models or change the default from the Settings panel.

### Installation

Clone this repository and get the dependencies:

```bash
git clone https://github.com/ghchinoy/watcher.git
cd watcher
flutter pub get
```

**To install the app on your Mac:**

We strongly recommend using the included `Makefile` to install Watcher directly to your `/Applications` folder. Watcher builds with pure Swift Package Manager on macOS (no CocoaPods required), bundles `watcher-daemon` and portable `icu4c` dylibs inside the app, strips extended attributes, signs all components **inside-out** (without `--deep`), and installs a symlink to `/Applications/Watcher.app` so macOS Apple Mobile File Integrity (AMFI) allows local ad-hoc launches cleanly.

```bash
make install
```

**To run the app in development mode:**

```bash
flutter run -d macos
```

### Usage

1. Open Watcher.
2. Click **+ Add Project** in the bottom left of the sidebar.
3. Select a local directory that has been initialized with `bd` (i.e., it contains a `.beads` folder).
4. Watch your tasks populate instantly!

## 🧠 How it Works

Watcher relies on a unified hybrid architecture to manage issue data quickly and native macOS system integration robustly.

### The `watcher-daemon` RPC Server
Instead of direct, slow CLI shell-outs for data queries, Watcher packages and bundles a custom Go binary (`watcher-daemon`) inside `Watcher.app/Contents/Helpers` alongside its portable `icu4c` shared libraries in `Contents/Frameworks`.
* **JSON-RPC 2.0**: The Flutter frontend communicates with the daemon via standard I/O (`stdin`/`stdout`) streams using JSON-RPC 2.0.
* **macOS PATH Fallback Protection**: Because macOS GUI applications (launched via Finder or Spotlight) do not inherit the user's shell profile `$PATH`, the Go daemon explicitly appends a robust default developer environment (`/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin`) to the inherited `PATH` on all child processes so `bd`, `git`, and user-installed binaries remain resolvable.

### Real-time Synchronization
To keep the UI snappy and synchronized with CLI and agent changes, Watcher layers three reactive synchronization mechanisms:
1. **Beads Events Journal (`bd events tail --follow`)**: When `events-journal` is enabled in a workspace (Beads 1.3.0+), Watcher streams ordered JSON Lines records incrementally from a per-project sequence checkpoint and applies micro-batched updates directly to the UI.
2. **OS-Level File Watching**: An active file watcher monitors the project's `.beads/backup/` directory. Whenever changes occur, Watcher debounces for `100ms` and triggers a coalesced daemon refresh.
3. **Safety Heartbeat**: As a universal fallback, a configurable safety heartbeat periodically re-queries the daemon to ensure no events were dropped (`Every 10 seconds`, `Every 30 seconds`, `Every minute`, `Every 5 minutes`, or `Disabled`).

### AI Terminal Orchestration

Watcher leverages a unique "Asynchronous Handoff" architecture to provide AI assistance without hiding the agent's work. 
1. When you trigger an AI action, Watcher ensures a detached `tmux` session exists for the current project.
2. It constructs a shell command that runs `gemini`, uses `tee` to write the output to a `.beads/ai_out.md` file, and `touch`es a `.beads/ai_done` lockfile upon completion.
3. Watcher injects this command into the `tmux` session and tells macOS to launch your Preferred Terminal (configured in Global Settings).
4. You get to watch the AI work in a beautiful, native terminal. If the AI asks for permission to execute a shell command, you can interact with it directly!
5. Meanwhile, Watcher's UI polls for the `.beads/ai_done` file. Once the AI finishes, Watcher reads the generated plan back into the GUI for you to review and apply.

## 🔗 Sister Project

- **[beads-run](https://github.com/ghchinoy/beads-run)** — A stateless Cloud Run web viewer, REST API, and MCP server for GCS-federated and GitHub-hosted Beads projects. Use **Watcher** for rich, local-first macOS editing and AI terminal orchestration, and **beads-run** to share read-only interactive views, dependency graphs, and API/MCP access with your team or remote agents.

## 🛠️ Contributing

We welcome contributions! If you're an AI agent or a human developer looking to help out, please check out our `GEMINI.md` and `docs/ARCHITECTURE.md` files for core architectural decisions, styling guidelines, and UI quirks specific to this codebase.

Note: All issue tracking for Watcher is done internally using `bd`. Run `bd list` to see what needs doing!

---
*Built with Flutter, `macos_ui`, and love.*