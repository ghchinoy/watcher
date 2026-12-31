import 'dart:async';
import 'dart:io';
import 'beads_events_follower.dart';
import 'project_repository.dart';

/// Owns all timer, events-journal, and file-watcher concerns that detect when
/// the in-memory issue data needs refreshing. Calls [onRefreshNeeded] or
/// [onEventsBatch] whenever a trigger fires, keeping the coordinator decoupled
/// from AppState internals.
///
/// Four distinct triggers:
///   1. **Beads 1.3.0+ events journal (`bd events tail --follow`)** — ordered,
///      incremental change stream when `events-journal` is enabled for the
///      workspace. Falls back silently to (2) and (3) when disabled or on older
///      `bd` binaries.
///   2. **Per-project file watcher** — `.beads/backup/` fsevents on the
///      selected project, debounced to 100 ms. Remains active even when (1) is
///      running because Watcher's own Go-library writes are not journaled.
///   3. **Safety heartbeat** — periodic fallback so no event is ever missed.
///   4. **Federation sync timer** — periodic `syncPeer()` for federated repos.
///
/// [onEventsBatch] is called for (1) when supplied; otherwise (1) falls back to
/// [onRefreshNeeded].
/// [onRefreshNeeded] is called for (2), (3), and journal re-baselines.
/// [onSyncNeeded] is called for (4).
/// [onNonSelectedProjectChanged] is called when a background project's backup
/// directory changes — triggers a sidebar re-render but not a full data reload.
class WatcherCoordinator {
  final void Function() onRefreshNeeded;
  final void Function() onSyncNeeded;
  final void Function(String projectPath) onNonSelectedProjectChanged;
  final void Function(List<BeadsEventRecord> records)? onEventsBatch;
  late final BeadsEventsFollower _eventsFollower;

  WatcherCoordinator({
    required this.onRefreshNeeded,
    required this.onSyncNeeded,
    required this.onNonSelectedProjectChanged,
    this.onEventsBatch,
    String Function()? bdExecutableResolver,
    BeadsEventsFollower? eventsFollower,
  }) {
    _eventsFollower =
        eventsFollower ??
        BeadsEventsFollower(
          onEventsBatch: (records) {
            if (onEventsBatch != null) {
              onEventsBatch!(records);
            } else {
              onRefreshNeeded();
            }
          },
          onRebaselineNeeded: onRefreshNeeded,
          bdExecutableResolver: bdExecutableResolver,
        );
  }

  /// True while the live `bd events tail --follow` stream is active for the
  /// selected workspace.
  bool get isEventsFeedActive => _eventsFollower.isActive;

  StreamSubscription<FileSystemEvent>? _watchSubscription;
  final Map<String, StreamSubscription<FileSystemEvent>> _globalWatchers = {};
  Timer? _debounceTimer;
  Timer? _heartbeatTimer;
  Timer? _syncTimer;

  /// The path of the currently selected project — used to gate
  /// [onNonSelectedProjectChanged] vs [onRefreshNeeded] in global watchers.
  String? _selectedProjectPath;

  // ── Per-project watcher ───────────────────────────────────────────────────

  /// Start watching [projectPath] via `bd events tail --follow` (when enabled)
  /// and `.beads/backup/` file events. Each file event resets a 100 ms debounce
  /// before calling [onRefreshNeeded].
  void watchProject(String projectPath) {
    _watchSubscription?.cancel();
    _debounceTimer?.cancel();
    _selectedProjectPath = projectPath;

    _eventsFollower.start(projectPath);

    final backupDir = Directory('$projectPath/.beads/backup');
    if (!backupDir.existsSync()) return;

    _watchSubscription = backupDir.watch(recursive: true).listen((_) {
      if (_debounceTimer?.isActive ?? false) _debounceTimer!.cancel();
      _debounceTimer = Timer(
        const Duration(milliseconds: 100),
        onRefreshNeeded,
      );
    });
  }

  /// Resets the events-journal sequence checkpoint for [projectPath] (e.g.,
  /// after `bd dolt pull` / federation sync) and restarts following if active.
  void resetEventsCheckpoint(String projectPath, {bool restart = true}) {
    _eventsFollower.resetCheckpoint(projectPath, restart: restart);
  }

  /// Clears cached CLI capability checks (e.g., when custom `bd` path changes).
  void resetEventsCliSupportCache() {
    _eventsFollower.resetCliSupportCache();
  }

  void stopProjectWatcher() {
    _eventsFollower.stop();
    _watchSubscription?.cancel();
    _watchSubscription = null;
    _debounceTimer?.cancel();
    _debounceTimer = null;
    _selectedProjectPath = null;
  }

  // ── Cross-project (sidebar activity) watchers ─────────────────────────────

  /// Set up background watchers for every project in [projects].
  /// Calls [onNonSelectedProjectChanged] when an unselected project changes,
  /// which lets the sidebar re-render its activity dot without a full refresh.
  void setupGlobalWatchers(List<Project> projects) {
    for (final sub in _globalWatchers.values) {
      sub.cancel();
    }
    _globalWatchers.clear();

    for (final project in projects) {
      final backupDir = Directory('${project.path}/.beads/backup');
      if (!backupDir.existsSync()) continue;

      _globalWatchers[project.path] = backupDir.watch(recursive: true).listen((
        _,
      ) {
        if (project.path != _selectedProjectPath) {
          onNonSelectedProjectChanged(project.path);
        }
      });
    }
  }

  void cancelGlobalWatcher(String projectPath) {
    _globalWatchers[projectPath]?.cancel();
    _globalWatchers.remove(projectPath);
  }

  // ── Safety heartbeat ──────────────────────────────────────────────────────

  /// Start (or restart) the safety heartbeat at [intervalSeconds].
  /// Pass 0 or negative to disable.
  void startHeartbeat(int intervalSeconds) {
    _heartbeatTimer?.cancel();
    if (intervalSeconds <= 0) return;

    _heartbeatTimer = Timer.periodic(
      Duration(seconds: intervalSeconds),
      (_) => onRefreshNeeded(),
    );
  }

  void stopHeartbeat() {
    _heartbeatTimer?.cancel();
    _heartbeatTimer = null;
  }

  // ── Federation sync timer ─────────────────────────────────────────────────

  /// Start (or restart) the federation sync timer at [intervalMinutes].
  /// Pass 0 or negative to disable.
  void startSyncTimer(int intervalMinutes) {
    _syncTimer?.cancel();
    if (intervalMinutes <= 0) return;

    _syncTimer = Timer.periodic(
      Duration(minutes: intervalMinutes),
      (_) => onSyncNeeded(),
    );
  }

  void stopSyncTimer() {
    _syncTimer?.cancel();
    _syncTimer = null;
  }

  // ── Lifecycle ─────────────────────────────────────────────────────────────

  void dispose() {
    _eventsFollower.dispose();
    _watchSubscription?.cancel();
    for (final sub in _globalWatchers.values) {
      sub.cancel();
    }
    _globalWatchers.clear();
    _debounceTimer?.cancel();
    _heartbeatTimer?.cancel();
    _syncTimer?.cancel();
  }
}
