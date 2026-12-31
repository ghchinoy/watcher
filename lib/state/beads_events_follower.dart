import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../models/issue.dart';
import '../services/beads_service.dart';
import '../utils/app_logger.dart';

typedef EventsProcessStart =
    Future<Process> Function(
      String executable,
      List<String> arguments, {
      String? workingDirectory,
      Map<String, String>? environment,
      bool includeParentEnvironment,
      bool runInShell,
      ProcessStartMode mode,
    });

/// A single newline-delimited JSON record emitted by `bd events tail --json`.
///
/// Wire contract (Beads 1.3.0+):
/// ```json
/// {"seq":3,"ts":"...","op":"close","issue_id":"demo-399","actor":"...",
///  "issue":{"id":"demo-399","status":"closed",...},"dep":{...},"comment":{...}}
/// ```
/// Note: `is_blocked` on `issue` is omitted when false, so [isBlocked] treats
/// missing/null as `false`.
class BeadsEventRecord {
  final int seq;
  final DateTime? ts;
  final String op;
  final String issueId;
  final String? actor;
  final Map<String, dynamic>? rawIssue;
  final Map<String, dynamic>? dep;
  final Map<String, dynamic>? comment;

  const BeadsEventRecord({
    required this.seq,
    this.ts,
    required this.op,
    required this.issueId,
    this.actor,
    this.rawIssue,
    this.dep,
    this.comment,
  });

  /// Beads 1.3.0+ omits `is_blocked` when false; treat absence as `false`.
  bool get isBlocked => rawIssue?['is_blocked'] == true;

  /// Parses a record from a decoded JSON object. Returns `null` if the object
  /// does not look like a journal record (e.g., it is an error payload).
  static BeadsEventRecord? tryFromJson(Map<String, dynamic> json) {
    final seqNum = json['seq'];
    final op = json['op'];
    final issueId = json['issue_id'];
    if (seqNum is! num || op is! String || issueId is! String) {
      return null;
    }

    DateTime? ts;
    final tsRaw = json['ts'];
    if (tsRaw is String && tsRaw.isNotEmpty) {
      ts = DateTime.tryParse(tsRaw);
    }

    return BeadsEventRecord(
      seq: seqNum.toInt(),
      ts: ts,
      op: op,
      issueId: issueId,
      actor: json['actor'] as String?,
      rawIssue: json['issue'] is Map<String, dynamic>
          ? Map<String, dynamic>.from(json['issue'] as Map<String, dynamic>)
          : null,
      dep: json['dep'] is Map<String, dynamic>
          ? Map<String, dynamic>.from(json['dep'] as Map<String, dynamic>)
          : null,
      comment: json['comment'] is Map<String, dynamic>
          ? Map<String, dynamic>.from(json['comment'] as Map<String, dynamic>)
          : null,
    );
  }

  /// Parses [rawIssue] into an [Issue], preserving [existing]'s `dependencies`
  /// and timestamp fallbacks if the event snapshot omits them.
  Issue? parseIssue({Issue? existing}) {
    final raw = rawIssue;
    if (raw == null) return null;

    try {
      final merged = Map<String, dynamic>.from(raw);
      if (merged['created_at'] == null && existing != null) {
        merged['created_at'] = existing.createdAt.toUtc().toIso8601String();
      }
      if (merged['updated_at'] == null) {
        merged['updated_at'] =
            (ts ?? existing?.updatedAt ?? DateTime.now().toUtc())
                .toUtc()
                .toIso8601String();
      }
      if (merged['issue_type'] == null && existing != null) {
        merged['issue_type'] = existing.issueType;
      }
      if (merged['priority'] == null && existing != null) {
        merged['priority'] = existing.priority;
      }

      final parsed = Issue.fromJson(merged);
      if (parsed.dependencies == null && existing?.dependencies != null) {
        return Issue(
          id: parsed.id,
          title: parsed.title,
          description: parsed.description,
          status: parsed.status,
          priority: parsed.priority,
          issueType: parsed.issueType,
          owner: parsed.owner,
          assignee: parsed.assignee,
          notes: parsed.notes,
          design: parsed.design,
          acceptanceCriteria: parsed.acceptanceCriteria,
          createdAt: parsed.createdAt,
          createdBy: parsed.createdBy,
          updatedAt: parsed.updatedAt,
          startedAt: parsed.startedAt,
          closedAt: parsed.closedAt,
          closeReason: parsed.closeReason,
          labels: parsed.labels,
          dependencyCount: parsed.dependencyCount ?? existing!.dependencyCount,
          dependentCount: parsed.dependentCount ?? existing!.dependentCount,
          commentCount: parsed.commentCount ?? existing!.commentCount,
          dependencies: existing!.dependencies,
        );
      }
      return parsed;
    } catch (_) {
      return null;
    }
  }
}

/// Structured truncation error emitted by `bd events tail --json` when
/// `--since` falls below the journal's retention floor.
class EventsJournalTruncated {
  final int since;
  final int floor;
  final int head;

  const EventsJournalTruncated({
    required this.since,
    required this.floor,
    required this.head,
  });

  static EventsJournalTruncated? tryFromJson(Map<String, dynamic> json) {
    if (json['code'] != 'events_journal_truncated') return null;
    return EventsJournalTruncated(
      since: (json['since'] as num?)?.toInt() ?? 0,
      floor: (json['floor'] as num?)?.toInt() ?? 0,
      head: (json['head'] as num?)?.toInt() ?? 0,
    );
  }
}

/// Follows a workspace's Beads 1.3.0+ durable events journal using
/// `bd events tail --since <seq> --follow --exit-on-stdin-eof --json`.
///
/// Key guarantees:
/// - **Zero overhead when disabled**: checks `BD_EVENTS_JOURNAL` and
///   `.beads/config.yaml` before spawning so workspaces with the default
///   disabled journal never launch an extra `bd` process or risk Dolt lock
///   contention.
/// - **Per-project checkpoints**: each clone has its own `seq` space. Call
///   [resetCheckpoint] after `bd dolt pull` / federation sync because synced
///   rows are not journaled.
/// - **Graceful fallback**: if the journal is disabled, `bd` is missing or
///   older than 1.3.0, or the process repeatedly fails, the follower stops
///   cleanly so `.beads/backup/` file watching + heartbeat continue seamlessly.
/// - **Retention truncation recovery**: on `events_journal_truncated`, invokes
///   [onRebaselineNeeded], updates the checkpoint to `head`, and restarts.
/// - **No orphaned child processes**: stops via stdin EOF (paired with
///   `--exit-on-stdin-eof`) with a timed `SIGTERM` fallback.
class BeadsEventsFollower {
  static final _log = AppLogger('BeadsEventsFollower');

  final void Function(List<BeadsEventRecord> records) onEventsBatch;
  final void Function() onRebaselineNeeded;
  final String Function() _bdExecutableResolver;
  final EventsProcessStart _processStart;
  final bool Function(String projectPath) _enabledChecker;
  final Duration _batchWindow;
  final Duration _gracefulStopTimeout;
  final Duration _initialRetryDelay;
  final int _maxConsecutiveFailures;

  /// Highest `seq` processed per workspace path (per-replica sequence space).
  final Map<String, int> _checkpoints = {};

  /// Whether the configured `bd` binary is known to lack `bd events tail`.
  bool _cliUnsupported = false;

  Process? _process;
  StreamSubscription<String>? _stdoutSub;
  StreamSubscription<String>? _stderrSub;
  Timer? _batchTimer;
  Timer? _retryTimer;
  final List<BeadsEventRecord> _pendingBatch = [];

  String? _activeProjectPath;
  int _generation = 0;
  int _consecutiveFailures = 0;
  bool _isActive = false;
  bool _disposed = false;

  BeadsEventsFollower({
    required this.onEventsBatch,
    required this.onRebaselineNeeded,
    String Function()? bdExecutableResolver,
    EventsProcessStart? processStart,
    bool Function(String projectPath)? enabledChecker,
    Duration batchWindow = const Duration(milliseconds: 50),
    Duration gracefulStopTimeout = const Duration(milliseconds: 500),
    Duration initialRetryDelay = const Duration(seconds: 1),
    int maxConsecutiveFailures = 5,
  }) : _bdExecutableResolver = bdExecutableResolver ?? (() => 'bd'),
       _processStart = processStart ?? Process.start,
       _enabledChecker = enabledChecker ?? isEventsJournalEnabled,
       _batchWindow = batchWindow,
       _gracefulStopTimeout = gracefulStopTimeout,
       _initialRetryDelay = initialRetryDelay,
       _maxConsecutiveFailures = maxConsecutiveFailures;

  /// True while a `bd events tail --follow` child process is running for the
  /// active workspace.
  bool get isActive => _isActive;

  /// Returns the last processed sequence number for [projectPath] (0 if none).
  int checkpointFor(String projectPath) => _checkpoints[projectPath] ?? 0;

  /// Checks whether the Beads events journal is enabled for [projectPath] via
  /// `BD_EVENTS_JOURNAL` env var or `.beads/config.yaml`.
  static bool isEventsJournalEnabled(
    String projectPath, {
    Map<String, String>? environment,
  }) {
    final env = environment ?? Platform.environment;
    final envVal = env['BD_EVENTS_JOURNAL']?.trim().toLowerCase();
    if (envVal == '1' ||
        envVal == 'true' ||
        envVal == 'yes' ||
        envVal == 'on') {
      return true;
    }

    final configFile = File('$projectPath/.beads/config.yaml');
    if (!configFile.existsSync()) return false;

    try {
      for (final rawLine in configFile.readAsLinesSync()) {
        final line = rawLine.trim();
        if (line.isEmpty || line.startsWith('#')) continue;

        final match = RegExp(r'^events-journal\s*:\s*([^#]+)').firstMatch(line);
        if (match == null) continue;

        final rawValue = match
            .group(1)!
            .trim()
            .replaceAll('"', '')
            .replaceAll("'", '')
            .toLowerCase();
        return rawValue == 'true' ||
            rawValue == '1' ||
            rawValue == 'yes' ||
            rawValue == 'on';
      }
    } catch (e) {
      _log.debug('Could not read $projectPath/.beads/config.yaml: $e');
    }

    return false;
  }

  /// Starts following events for [projectPath] if the workspace has
  /// `events-journal` enabled.
  void start(String projectPath, {int? sinceSeq}) {
    if (_disposed) return;

    // Switching projects or starting fresh invalidates any prior generation.
    _stopCurrentProcess();
    _activeProjectPath = projectPath;
    _consecutiveFailures = 0;

    if (sinceSeq != null) {
      _checkpoints[projectPath] = sinceSeq;
    }

    if (_cliUnsupported) {
      _log.debug('Skipping bd events tail: CLI does not support events tail');
      return;
    }

    if (!_enabledChecker(projectPath)) {
      _log.debug(
        'Events journal disabled for $projectPath; using file watcher + heartbeat',
      );
      return;
    }

    final gen = ++_generation;
    unawaited(_spawn(projectPath, gen));
  }

  /// Resets the stored sequence checkpoint for [projectPath] (e.g., after
  /// `bd dolt pull` / federation sync) and optionally restarts following if
  /// [projectPath] is currently active.
  void resetCheckpoint(String projectPath, {bool restart = true}) {
    _checkpoints.remove(projectPath);
    if (restart && _activeProjectPath == projectPath && !_disposed) {
      start(projectPath, sinceSeq: 0);
    }
  }

  /// Clears cached CLI-unsupported status (e.g. when the user changes
  /// `customBdPath` in Settings).
  void resetCliSupportCache() {
    _cliUnsupported = false;
  }

  /// Stops following the active project without disposing the follower.
  void stop() {
    _activeProjectPath = null;
    _stopCurrentProcess();
  }

  /// Permanently tears down the follower and kills any running `bd` process.
  void dispose() {
    _disposed = true;
    _activeProjectPath = null;
    _stopCurrentProcess();
  }

  Future<void> _spawn(String projectPath, int gen) async {
    if (_disposed || gen != _generation || _activeProjectPath != projectPath) {
      return;
    }

    final since = _checkpoints[projectPath] ?? 0;
    final executable = _bdExecutableResolver();
    final args = <String>[
      'events',
      'tail',
      '--since',
      '$since',
      '--follow',
      '--exit-on-stdin-eof',
      '--json',
    ];

    Process proc;
    try {
      proc = await _processStart(
        executable,
        args,
        workingDirectory: projectPath,
        environment: macosPathEnv,
      );
    } on ProcessException catch (e) {
      _log.info(
        'bd events tail unavailable ($executable); falling back to file watcher',
        error: e,
      );
      _cliUnsupported = true;
      return;
    } catch (e) {
      _log.warning('Failed to start bd events tail', error: e);
      _scheduleRetry(projectPath, gen);
      return;
    }

    if (_disposed || gen != _generation || _activeProjectPath != projectPath) {
      _terminateProcess(proc);
      return;
    }

    _process = proc;
    _isActive = true;
    proc.stdin.done.catchError((_) {});

    var sawDisabledNote = false;
    var sawUnsupportedCli = false;
    EventsJournalTruncated? truncation;

    void inspectStructuredLine(String line, {required bool fromStderr}) {
      final trimmed = line.trim();
      if (trimmed.isEmpty) return;

      if (fromStderr) {
        final lower = trimmed.toLowerCase();
        if (lower.contains('events journal is disabled')) {
          sawDisabledNote = true;
          _log.info('bd events journal is disabled for $projectPath');
          return;
        }
        if (lower.contains('unknown command "events"') ||
            lower.contains("unknown command 'events'") ||
            lower.contains('unknown flag: --exit-on-stdin-eof') ||
            lower.contains('unknown flag: --follow')) {
          sawUnsupportedCli = true;
          _log.info('Installed bd CLI does not support events tail --follow');
          return;
        }
      }

      if (!trimmed.startsWith('{')) {
        if (fromStderr) {
          _log.debug('bd events tail stderr: $trimmed');
        }
        return;
      }

      try {
        final decoded = jsonDecode(trimmed);
        if (decoded is! Map<String, dynamic>) return;

        final trunc = EventsJournalTruncated.tryFromJson(decoded);
        if (trunc != null) {
          truncation = trunc;
          return;
        }

        if (!fromStderr) {
          final record = BeadsEventRecord.tryFromJson(decoded);
          if (record != null) {
            _handleRecord(projectPath, gen, record);
          }
        }
      } catch (e) {
        _log.debug('Ignoring non-JSON line from bd events tail: $e');
      }
    }

    _stdoutSub = proc.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(
          (line) => inspectStructuredLine(line, fromStderr: false),
          onError: (Object e) => _log.debug('bd events stdout error: $e'),
        );

    _stderrSub = proc.stderr
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(
          (line) => inspectStructuredLine(line, fromStderr: true),
          onError: (Object e) => _log.debug('bd events stderr error: $e'),
        );

    final exitCode = await proc.exitCode;
    // Allow buffered stdout/stderr microtasks to drain before deciding how to
    // handle exit.
    await Future<void>.delayed(Duration.zero);

    if (_disposed || gen != _generation || _activeProjectPath != projectPath) {
      return;
    }

    _isActive = false;
    _process = null;
    _flushBatch();

    if (sawUnsupportedCli) {
      _cliUnsupported = true;
      return;
    }

    if (sawDisabledNote) {
      // Journal turned off — yield cleanly to file watcher + heartbeat.
      return;
    }

    if (truncation != null) {
      final t = truncation!;
      _log.warning(
        'Events journal truncated for $projectPath '
        '(since=${t.since}, floor=${t.floor}, head=${t.head}); re-baselining.',
      );
      // Resume from head after re-baselining via full daemon reload so we do
      // not immediately re-hit truncation.
      _checkpoints[projectPath] = t.head > 0 ? t.head : 0;
      _consecutiveFailures = 0;
      onRebaselineNeeded();
      _scheduleRetry(projectPath, gen, delayOverride: _initialRetryDelay);
      return;
    }

    if (exitCode == 0) {
      // Clean EOF (unlikely while --follow is active unless stopped externally).
      _log.debug('bd events tail exited cleanly (code 0) for $projectPath');
      return;
    }

    _log.warning(
      'bd events tail exited with code $exitCode for $projectPath; '
      'scheduling retry with backoff',
    );
    _scheduleRetry(projectPath, gen);
  }

  void _handleRecord(String projectPath, int gen, BeadsEventRecord record) {
    if (_disposed || gen != _generation || _activeProjectPath != projectPath) {
      return;
    }

    _consecutiveFailures = 0;
    final currentSeq = _checkpoints[projectPath] ?? 0;
    if (record.seq <= currentSeq) {
      // Deduplicate any replayed record at or below our checkpoint.
      return;
    }
    _checkpoints[projectPath] = record.seq;

    _pendingBatch.add(record);
    _batchTimer?.cancel();
    _batchTimer = Timer(_batchWindow, _flushBatch);
  }

  void _flushBatch() {
    _batchTimer?.cancel();
    _batchTimer = null;
    if (_pendingBatch.isEmpty || _disposed) return;

    final batch = List<BeadsEventRecord>.unmodifiable(_pendingBatch);
    _pendingBatch.clear();
    onEventsBatch(batch);
  }

  void _scheduleRetry(String projectPath, int gen, {Duration? delayOverride}) {
    if (_disposed || gen != _generation || _activeProjectPath != projectPath) {
      return;
    }

    _consecutiveFailures++;
    if (_consecutiveFailures > _maxConsecutiveFailures) {
      _log.warning(
        'bd events tail failed $_maxConsecutiveFailures times for $projectPath; '
        'falling back to file watcher + heartbeat',
      );
      return;
    }

    final multiplier = 1 << (_consecutiveFailures - 1);
    final rawDelay = delayOverride ?? (_initialRetryDelay * multiplier);
    final cappedDelay = rawDelay > const Duration(seconds: 30)
        ? const Duration(seconds: 30)
        : rawDelay;

    _retryTimer?.cancel();
    _retryTimer = Timer(cappedDelay, () {
      if (_disposed ||
          gen != _generation ||
          _activeProjectPath != projectPath) {
        return;
      }
      unawaited(_spawn(projectPath, gen));
    });
  }

  void _stopCurrentProcess() {
    _generation++;
    _isActive = false;
    _retryTimer?.cancel();
    _retryTimer = null;
    _batchTimer?.cancel();
    _batchTimer = null;
    _pendingBatch.clear();

    _stdoutSub?.cancel();
    _stdoutSub = null;
    _stderrSub?.cancel();
    _stderrSub = null;

    final proc = _process;
    _process = null;
    if (proc != null) {
      _terminateProcess(proc);
    }
  }

  void _terminateProcess(Process proc) {
    // Closing stdin lets `bd events tail --follow --exit-on-stdin-eof` shut
    // down gracefully on its own. Fall back to SIGTERM if it doesn't exit
    // promptly so we never leak orphan child processes.
    var exited = false;
    proc.exitCode.then((_) {
      exited = true;
    });

    try {
      proc.stdin.close().catchError((_) {});
    } catch (_) {}

    Timer(_gracefulStopTimeout, () {
      if (!exited) {
        try {
          proc.kill();
        } catch (_) {}
      }
    });
  }
}
