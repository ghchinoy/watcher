# Watcher Architecture

This document outlines the core architectural decisions and trade-offs for the Watcher application.

## Auto-Reloading Data: Events Journal (`bd events`), File Watching, and Heartbeat

**Decision:** Consume the Beads 1.3.0+ durable change feed (`bd events tail --since <seq> --follow --exit-on-stdin-eof --json`) whenever `events-journal` is enabled for a workspace, while keeping OS-level `.beads/backup/` file watching and the configurable safety heartbeat active as universal fallbacks.

**Context:**
The Watcher application needs to reflect changes to `beads` issues in near real-time when data is updated by the `bd` CLI, AI agents, or Watcher's own embedded `watcher-daemon`.

**Options Considered:**

1. **Beads Events Journal (`bd events tail --follow`) + File-Watcher Fallback (Selected):**
   * *Pros:* Delivers ordered, gapless JSON Lines records (`create`, `update`, `close`, `delete`, `dep_add`, `dep_remove`, `comment`) with full post-mutation issue state directly from `bd` in the committing transaction. Works in both embedded and server workspaces, supports incremental `--since <seq>` checkpoints, and exits cleanly on parent shutdown via `--exit-on-stdin-eof`.
   * *Caveats & Mitigations:*
     - `events-journal` is opt-in (`bd config set events-journal true` or `BD_EVENTS_JOURNAL=1`), and writes made directly through the Beads Go library (such as `watcher-daemon` mutations) are not journaled. `BeadsEventsFollower` therefore checks `.beads/config.yaml` and `BD_EVENTS_JOURNAL` before spawning (zero overhead or lock contention when disabled) and always keeps the `.beads/backup/` watcher and safety heartbeat active.
     - Sequence numbers are per-replica and `bd dolt pull` / federation sync is not journaled. `WatcherCoordinator` tracks checkpoints per project path and resets + re-baselines on `syncPeer()`.
     - When `--since` falls below retention (`events_journal_truncated`), `BeadsEventsFollower` triggers a full daemon re-baseline refresh, advances the checkpoint to `head`, and resumes tailing.
     - `is_blocked` is omitted when false and treated as `false`.

2. **File Watching Only (Fallback / Legacy):** Listen to changes in the project's `.beads/backup/` directory.
   * *Pros:* Extremely fast, uses OS-native event triggers (`fsevents` on macOS), requires zero idle CPU overhead, and catches `watcher-daemon`'s debounced `bd export` writes.
   * *Cons:* OS file events can be noisy and lack context about *what* changed.
   * *Mitigation:* 100 ms debounce coalesced through `AppState`'s trailing-edge refresh guard (`RACE-02`), followed by `BeadsService.getIssues()` over the hot `watcher-daemon` IPC pipe.

3. **`bd serve` HTTP / SSE API (Evaluated, Deferred):**
   * Beads 1.3.0 introduced `bd serve` in preview. It currently refuses embedded Dolt workspaces (requiring server or proxied-server mode) and requires managing a loopback TCP port. Because Watcher already bundles `watcher-daemon` over anonymous stdin/stdout JSON-RPC (no port conflicts, works in both embedded and server modes) and now consumes `bd events tail --follow` for ordered change streaming, adopting `bd serve` is deferred until it exits preview and supports embedded workspaces.

**Implementation Strategy:**
`WatcherCoordinator` composes `BeadsEventsFollower` alongside the per-project `.beads/backup/` file watcher, cross-project sidebar watchers, safety heartbeat (default 30s), and federation sync timer. Incoming event batches are micro-batched (50 ms) and applied incrementally in `AppState.applyEventRecords()` (preserving existing dependency arrays when omitted from event payloads) with coalesced daemon refreshes for dependency, comment, and health-diagnostic consistency. All full reads still go through the hot `watcher-daemon` JSON-RPC connection.

## macOS Native UI Paradigms

**Decision:** Strictly adhere to Apple Human Interface Guidelines (HIG) by using the `macos_ui` package for navigation and data display, specifically separating "Context" from "View".

**Context:**
Early iterations placed Dashboard, Tree, and Kanban view switches in the left-hand Sidebar alongside the list of Projects. This created a confusing navigation model.

**Implementation Strategy:**
1. **Context via Sidebar:** The left `Sidebar` is exclusively dedicated to selecting the "Context" (which `bd` project is active). 
2. **View Mode via ToolBar:** Changing *how* you view that context is handled by a custom `ViewModeSegmentedControl` embedded in the `actions` array of the `ToolBar`. This aligns with Finder and Xcode. The control uses native icons, sizing (22px height), and subtle glassmorphic drop shadows to match the OS perfectly.
3. **Inspector Panel:** Issue details are displayed using the `endSidebar` property. Because `macos_ui` has complex internal constraints around animating sidebars, we manage its visibility programmatically using a custom `_InspectorController` wrapper that calls `MacosWindowScope.of(context).toggleEndSidebar()`, ensuring smooth, crash-free slide animations.
4. **App Settings Persistence:** User preferences (like the list of loaded projects) are saved via `shared_preferences`. On macOS, this writes to `NSUserDefaults` keyed to the application's `PRODUCT_BUNDLE_IDENTIFIER` (`wtf.ghc.watcher`).

## Agent Interaction & UI Feedback Loops

**Decision:** Treat Watcher as an active "Controller" that mutates state exclusively through the `watcher-daemon` JSON-RPC bridge (backed by the `beads` Go storage library), relying on daemon refreshes and the `bd events tail` / `.beads/backup/` change feeds to hydrate the UI.

**Context:**
Watcher needs to allow users to update task statuses and priorities, as well as move tasks across the Kanban board, without getting out of sync with AI agents operating in the same repository.

**Implementation Strategy:**
1. **Interactive Controls:** `IssueInspector` uses `MacosPopupButton`s and the `KanbanScreen` implements `Draggable`/`DragTarget` logic to initiate state changes. 
2. **Safe Mutation:** These controls call `appState.updateIssue()`, which sends an `update_issue` JSON-RPC mutation to `watcher-daemon` (with `expected_updated_at` for optimistic concurrency) and refreshes from the authoritative database state rather than synthesizing optimistic local `Issue` models. This guarantees the UI never drifts from the actual Dolt database state.
3. **Agent Locks:** To prevent a user from accidentally dragging a task away from an active agent, `KanbanCard`s conditionally disable their `Draggable` wrapper and display a Lock icon if `status == 'in_progress'` or if the `owner` field is populated.
4. **Activity Monitoring:** `BeadsService` parses the `.beads/interactions.jsonl` log file to construct a live `ActivityTicker` on the Dashboard, giving users a real-time, scrolling heartbeat of exactly what agents (or other developers) are doing in the repository.
5. **Optimistic Concurrency Control (compare-and-swap):** To prevent silent clobbering when developers and AI agents are editing the same issue simultaneously, Watcher implements a compare-and-swap update pattern. Write mutations pass the current `updated_at` timestamp (as read by the client) as `expected_updated_at` to the daemon RPC. The Go daemon checks this against the Dolt database before executing the update; if they mismatch (indicating the issue was changed elsewhere), it returns a custom RPC error (`-32001`) which maps to a `ConflictException` in Dart. AppState catches this, triggers an automatic background data refresh, and alerts the user to review the updated state.
6. **Graceful Daemon Crash Recovery:** Transient background process crashes (e.g. SIGKILL/exit code -9 caused by OS memory constraints or system sleep cycles) are handled gracefully rather than surfacing raw stack traces. The `BeadsService` captures non-zero or negative exit codes on the running daemon process, flags in-flight requests with a custom `DaemonCrashException`, and calls an `onCrash` callback. `AppState` uses this to enter a transient `daemonReconnecting` state (which displays a "Reconnecting..." status) and performs up to 3 automated connection and refresh retries with backoff, ensuring the app self-heals transparently.

## AI Integration (Hybrid Strategy)

**Decision:** Employ a hybrid AI strategy: leverage `tmux` and native terminal emulators for interactive agent workloads, while using the direct **Firebase AI Logic** SDK (Vertex AI backend) for automated background tasks and real-time voice mode.

**Context:**
Watcher aims to be an "AI-Augmented Controller." It needs to balance transparency (seeing the agent think) with efficiency (silent background summarization).

**Implementation Strategy:**

### 1. Interactive Agents (Terminal Orchestration)
For complex planning or health assessments where user interaction/approval is required, Watcher orchestrates `tmux` sessions.
1. **The tmux Anchor:** When an AI action is triggered, Watcher's `TmuxService` checks if a specific `tmux` session exists for the current project. If not, it spawns one in detached mode. This session acts as the persistent context anchor for `geminicli`.
2. **Asynchronous Handoff:** Watcher writes the complex LLM prompt to a temporary file (`.beads/ai_prompt.txt`) to bypass shell-escaping nightmares. It then sends a command pipeline to the tmux pane: `gemini -p "$(cat .beads/ai_prompt.txt)" | tee .beads/ai_out.md; touch .beads/ai_done`.
3. **Foreground Visibility:** Watcher immediately shells out to macOS (`open -a`) to bring the user's preferred native terminal (e.g., Ghostty, iTerm2, or Terminal.app) to the foreground, automatically attaching it to the running tmux session. The user can watch the AI stream text, approve tool executions natively, and intervene if necessary.
4. **File Polling & Resolution:** Meanwhile, Watcher UI enters a non-blocking "Check your terminal" loading state. It spins up an async loop polling for the existence of the `.beads/ai_done` lockfile. Once the lockfile is created by the terminal process, Watcher cleans up the temporary files, parses `.beads/ai_out.md`, and renders the generated action plan in a native `MacosSheet` for final user execution.

### 2. Background Agents (Direct API)
For automated, non-interactive tasks, Watcher calls the Gemini API directly via the `firebase_ai` package.
1. **The Summarization Pipeline:** When a task is closed, `AppState` triggers an asynchronous call to `GenerativeAiService`. It defaults to `gemini-helium` (Gemini Helium, global region) via Direct Gemini API or Vertex AI (`firebase_ai`) to summarize the resolution based on comment history and description context.
2. **System Comments:** The resulting summary is posted back to the issue as a system comment (e.g., `🤖 Resolution Summary: ...`), ensuring the resolution intent is captured in the `interactions.jsonl` audit trail and dashboard ticker.

### 3. Copilot Health, Diagnostics & AI Assistant Suite (Unified Analysis)
Watcher unifies static database-level validation (relational compiler errors) and qualitative AI semantic evaluation into a single Dashboard-integrated copilot panel.
1. **Factual Grounding (Feed-Forward Loop):** Instead of isolated analysis, Watcher runs database diagnostics (`checkHealth()`) instantly on project load. These diagnostics (cycles, unassigned parents, etc.) are fed directly into the Gemini prompt as factual constraints alongside the issue graph (`CopilotContext`). This completely eliminates LLM hallucination, grounding Gemini's Scrum Master critique in 100% database fact.
2. **Click-to-Execute Recommendations:** Gemini's recommendations are structured as JSON action payloads. Instead of copy-pasting markdown scripts, recommendations render on the Dashboard as native buttons that auto-execute mutations (e.g., `updateIssue`, `addDependency`, `removeDependency`, `createIssue`) with a single click, showing instant overlay toast confirmations.
3. **No Terminal Disruptions:** The entire copilot execution is silent and runs in the background using Vertex AI/Gemini API calls, removing the need to spawn `tmux` or terminal windows for analytical checks.

### 4. Dependency Visualization and Authoring
Watcher now renders the full two-layer `bd` graph model:
- **Parent-child tree** (Tree View): the hierarchical organization of epics → tasks → subtasks.
- **Blocks DAG** (Kanban badges, Tree pips, Ready Queue, Blocked view, Dependency Graph): the execution-ordering graph. The `IssueDependencies` model extension computes `blockers()`, `blocking()`, and `isBlocked()` from the in-memory issue list using the canonical bd direction — a dependency `{depends_on_id: Y, type: 'blocks'}` on issue X means X is blocked by Y.
- **Dependency authoring**: the `add_dependency` and `remove_dependency` RPC methods on the `watcher-daemon` (backed by `beads.Storage.AddDependency` / `RemoveDependency`) allow the UI to create and remove `blocks`, `related`, and `discovered-from` edges from the Inspector panel.

### 5. Future: Watcher Live (Voice Mode)
We plan to implement a real-time, multimodal "Live" mode using `liveGenerativeModel`. This will allow bidirectional audio streaming to query the status of all local projects simultaneously using natural language (e.g., *"Which of my projects has the most P0 tasks?"*).

## macOS HIG Compliance: Outline Views

**Decision:** The hierarchical "Tree View" must strictly map to Apple's Human Interface Guidelines (HIG) for Outline Views.

**Context:**
Originally, Watcher's tree view attempted to mimic the command-line styling of `bd list --tree` by rendering continuous graphical lines (`├──`) and non-standard text prefixes (`↳`) for child nodes.

**Implementation Strategy:**
1. **Hierarchy via Indentation:** Do not draw branch lines or text prefixes to connect children to parents. Hierarchy is communicated entirely through negative space (indentation) and the presence of a disclosure triangle (chevron) on parent nodes.
2. **Consistent Leading Icons:** Outline views expect visual context for each item. We render the `issue.issueType` icon (e.g., epic, bug, feature) as the leading element immediately following the disclosure triangle for *all* nodes, regardless of their depth in the tree.
3. **Trailing Badges for Status and Readiness:** The right side of the Outline View is reserved for secondary metadata. We render: a **computed-readiness pip** (red exclamation icon) when an issue's `blocks` dependencies include at least one open issue; an **orange hub chip** (`↑N`) when an issue is blocking N others; a **priority badge** (P0–P4 colour-coded); and a **status icon** mapping semantic statuses like `blocked` (Red/Minus) and `deferred` (Grey/Snow). The readiness pip is *distinct* from the status badge — it reflects computed dependency state, not the literal `status` field.

## Standalone Architecture: The Go RPC Daemon

**Decision:** Embed a Go daemon (`watcher-daemon`) within the macOS application bundle to interact with the Dolt database via the `steveyegge/beads` library, rather than compiling via CGO/FFI or using local TCP network sockets (like gRPC).

**Context:**
Originally, Watcher shelled out to the `bd` CLI for every query and mutation. This introduced roughly ~100ms of latency per action (spawning the process, loading config, connecting to MySQL/Dolt) which made drag-and-drop operations on the Kanban board feel slightly sluggish. To achieve true standalone performance, we needed to hold the database connection open in memory.

**Implementation Strategy:**
1. **The Sidecar Pattern:** We compile a small Go binary that imports the `beads` core library. When Watcher launches, it starts this daemon as a child process.
2. **JSON-RPC over Stdin/Stdout:** Watcher and the daemon communicate by piping JSON-RPC 2.0 messages over standard input and output streams. 
3. **Why not gRPC?** While Dolt uses gRPC internally for syncing (`remotesapi`), running a local gRPC server for the UI-to-daemon bridge would require binding to a local TCP port (e.g., `localhost:9090`). Local ports are prone to conflicts, aggressive firewalls, and orphaned zombie processes if the UI crashes. Stdin/stdout anonymous pipes are inherently tied to the parent UI process's lifecycle—if Watcher dies, the pipe breaks, and the Go daemon gracefully self-terminates immediately.
4. **Why not CGO / Dart FFI?** Building C-bindings to pass complex nested structs (like a graph of issues and dependencies) across the memory boundary between Go and Dart is notoriously brittle and requires manual memory management. Using standard JSON over IPC provides a clean, type-safe contract that Dart's `json_serializable` handles perfectly with zero CGO boilerplate.

## Database Connections: Server Mode vs. Embedded Mode

**Decision:** The `watcher-daemon` strongly recommends and defaults to **Dolt Server Mode**. It proactively cleans up stale database server connections before initialization to prevent cross-process lock contention and circuit-breaker timeouts.

**Context:**
Dolt operates in two modes: 
1. **Server Mode (Recommended):** A background TCP daemon (`dolt sql-server`) manages the database. This allows multiple concurrent readers and writers (e.g., the Watcher UI, multiple AI agents, and a developer in the terminal) to operate on the same repository without hitting 'database is locked' errors.
2. **Embedded Mode:** Direct file I/O with a single writer lock. While simpler for single-user CLI tools, it is **not recommended** for use with Watcher because the UI and background agents will frequently collide, leading to `noms LOCK` errors and application crashes.

**Implementation Strategy:**
1. **Enforced Server Mode:** The `beads` library is configured to prefer Server mode. If a server is not already running, `beads` will attempt to start one automatically.
2. **Pre-boot Cleanup:** Before the Go daemon attempts to connect to the Dolt database, it shells out to `bd dolt killall`. This mimics the behavior of `bd doctor`, proactively scanning the OS process tree and SIGKILLing any orphaned Dolt SQL servers that might be holding a dead lock on the `.beads/dolt/` directory.
3. **Graceful IPC Errors:** If a database is fundamentally corrupted (e.g. `noms LOCK` from an embedded crash), the daemon catches the initialization error and prints a serialized JSON-RPC error payload to `stdout` before exiting. This ensures the Dart UI can gracefully render the error state on the dashboard instead of succumbing to an unhandled asynchronous `SocketException`.
4. **Stream Framing:** The daemon emits one JSON object per line; `BeadsService` frames the stdout stream using `LineSplitter` so each line is parsed independently. Server-initiated notifications (e.g. `boot_status` during Dolt startup) are handled inline before request responses and do not consume a pending request ID.

## State Layer Architecture

**Decision:** Split `AppState` from a 900-line god-object into focused, independently-testable layers.

**Context:**
The original `AppState` owned settings persistence, project CRUD, file watchers, three timers, daemon orchestration, and AI calls — making services impossible to test and every `SharedPreferences` call impossible to mock without a full Flutter environment.

**Implementation Strategy:**
The state layer now lives in `lib/state/` as four focused components:
- `SettingsRepository` — all `SharedPreferences` reads/writes, AI model seed + migration.
- `ProjectRepository` — project list persistence (JSON format, legacy fallback, `Project` model).
- `WatcherCoordinator` — all timers and file watchers behind a clean `onRefreshNeeded`/`onSyncNeeded`/`onNonSelectedProjectChanged` callback interface.
- `AppState` — reactive view-model composing the three repositories and `BeadsService`; exposes user-action methods (`selectProject`, `createIssue`, `addDependency`, `applyEventRecords`, etc.).

Services (`BeadsService`, `TmuxService`, `PlannerService`, `GenerativeAiService`) no longer import `main.dart`. They receive dependencies (bd path resolver, GCP config, etc.) via constructor parameters or named arguments, making them independently unit-testable.

## Structured Logging

**Decision:** Use `dart:developer` `log()` as the logging substrate, wrapped in a thin `AppLogger` facade (`lib/utils/app_logger.dart`).

**Context:**
All error handling previously used bare `debugPrint` calls or silent `catch (_) {}` blocks, making it impossible to filter by severity or component and causing `ProcessException` context (executable, arguments, error code) to be lost.

**Implementation Strategy:**
- `AppLogger(name)` — one `const` instance per component (`static final _log = AppLogger('BeadsService')`).
- Four log levels: `debug` / `info` / `warning` / `error`. A `processException(context, e)` helper captures `ProcessException` fields as a structured map.
- In **debug builds**: all levels print to the console with emoji prefixes; visible in Flutter DevTools under the named-logger filter.
- In **release builds**: only `WARNING` and above reach the platform console; `DEBUG`/`INFO` go to DevTools only.
- Zero new pub dependencies — `dart:developer` is part of the Dart SDK.

## Visual Architecture Diagrams

For detailed visual maps of Watcher's component layout and daemon communications, refer to the following lossless `.webp` diagrams (compiled from Graphviz sources):

1. **[Widget Tree Diagram](widget_tree.webp)**: Outlines the full Flutter component layout, including our ShellRoute, resizable end sidebar/inspector, view-mode segmented control, and the new Copilot/Labels sections.
2. **[Daemon IPC Architecture Diagram](ipc_architecture.webp)**: Shows the JSON-RPC stdin/stdout sidecar pattern, database file-watcher mechanics, and concurrency safety layers.


