import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:agent_watcher/models/issue.dart';
import 'package:agent_watcher/state/beads_events_follower.dart';

class _FakeSink implements IOSink {
  bool closed = false;
  final VoidCallback? onClose;

  _FakeSink({this.onClose});

  @override
  Encoding encoding = utf8;

  @override
  void add(List<int> data) {}

  @override
  void addError(Object error, [StackTrace? stackTrace]) {}

  @override
  Future<void> addStream(Stream<List<int>> stream) async {}

  @override
  Future<void> close() async {
    closed = true;
    onClose?.call();
  }

  @override
  Future<void> get done => Future.value();

  @override
  Future<void> flush() async {}

  @override
  void write(Object? obj) {}

  @override
  void writeAll(Iterable objects, [String separator = '']) {}

  @override
  void writeCharCode(int charCode) {}

  @override
  void writeln([Object? obj = '']) {}
}

class _FakeProcess implements Process {
  final StreamController<List<int>> stdoutController =
      StreamController<List<int>>();
  final StreamController<List<int>> stderrController =
      StreamController<List<int>>();
  final Completer<int> exitCodeCompleter = Completer<int>();
  late final _FakeSink fakeStdin;
  bool killed = false;

  _FakeProcess({bool exitOnStdinClose = true}) {
    fakeStdin = _FakeSink(
      onClose: () {
        if (exitOnStdinClose) {
          completeExit(0);
        }
      },
    );
  }

  void sendStdoutLine(String line) {
    if (!stdoutController.isClosed) {
      stdoutController.add(utf8.encode('$line\n'));
    }
  }

  void sendStderrLine(String line) {
    if (!stderrController.isClosed) {
      stderrController.add(utf8.encode('$line\n'));
    }
  }

  void completeExit(int code) {
    if (!stdoutController.isClosed) stdoutController.close();
    if (!stderrController.isClosed) stderrController.close();
    if (!exitCodeCompleter.isCompleted) {
      exitCodeCompleter.complete(code);
    }
  }

  @override
  Stream<List<int>> get stdout => stdoutController.stream;

  @override
  Stream<List<int>> get stderr => stderrController.stream;

  @override
  IOSink get stdin => fakeStdin;

  @override
  Future<int> get exitCode => exitCodeCompleter.future;

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    killed = true;
    completeExit(-15);
    return true;
  }

  @override
  int get pid => 4242;
}

typedef VoidCallback = void Function();

void main() {
  group('BeadsEventRecord', () {
    test('treats missing is_blocked as false and explicit true as true', () {
      final unblocked = BeadsEventRecord.tryFromJson({
        'seq': 1,
        'ts': '2026-04-01T10:00:00Z',
        'op': 'update',
        'issue_id': 'w-1',
        'issue': {
          'id': 'w-1',
          'title': 'Test',
          'status': 'open',
          'priority': 2,
          'issue_type': 'task',
          'created_at': '2026-04-01T09:00:00Z',
          'updated_at': '2026-04-01T10:00:00Z',
        },
      });
      expect(unblocked, isNotNull);
      expect(unblocked!.isBlocked, isFalse);

      final blocked = BeadsEventRecord.tryFromJson({
        'seq': 2,
        'op': 'update',
        'issue_id': 'w-1',
        'issue': {'id': 'w-1', 'is_blocked': true},
      });
      expect(blocked, isNotNull);
      expect(blocked!.isBlocked, isTrue);
    });

    test('parseIssue preserves existing dependencies when omitted', () {
      final existing = Issue(
        id: 'w-1',
        title: 'Old title',
        status: 'open',
        priority: 2,
        issueType: 'task',
        createdAt: DateTime.utc(2026, 4, 1, 9),
        updatedAt: DateTime.utc(2026, 4, 1, 9),
        dependencies: [
          Dependency(issueId: 'w-1', dependsOnId: 'w-0', type: 'blocks'),
        ],
      );

      final record = BeadsEventRecord.tryFromJson({
        'seq': 5,
        'ts': '2026-04-01T11:00:00Z',
        'op': 'close',
        'issue_id': 'w-1',
        'issue': {
          'id': 'w-1',
          'title': 'Closed title',
          'status': 'closed',
          'priority': 1,
          'issue_type': 'task',
          'created_at': '2026-04-01T09:00:00Z',
          'updated_at': '2026-04-01T11:00:00Z',
        },
      })!;

      final parsed = record.parseIssue(existing: existing);
      expect(parsed, isNotNull);
      expect(parsed!.status, 'closed');
      expect(parsed.title, 'Closed title');
      expect(parsed.dependencies, hasLength(1));
      expect(parsed.dependencies!.first.dependsOnId, 'w-0');
    });
  });

  group('BeadsEventsFollower.isEventsJournalEnabled', () {
    test('detects events-journal: true in .beads/config.yaml', () {
      final dir = Directory.systemTemp.createTempSync('watcher_ev_test_');
      addTearDown(() => dir.deleteSync(recursive: true));

      final beadsDir = Directory('${dir.path}/.beads')..createSync();
      final configFile = File('${beadsDir.path}/config.yaml');

      // Commented out -> disabled
      configFile.writeAsStringSync('# events-journal: true\nissue-prefix: w\n');
      expect(
        BeadsEventsFollower.isEventsJournalEnabled(dir.path, environment: {}),
        isFalse,
      );

      // Explicitly enabled with inline comment
      configFile.writeAsStringSync(
        'issue-prefix: w\nevents-journal: true # opt-in\n',
      );
      expect(
        BeadsEventsFollower.isEventsJournalEnabled(dir.path, environment: {}),
        isTrue,
      );

      // Explicitly false
      configFile.writeAsStringSync('events-journal: false\n');
      expect(
        BeadsEventsFollower.isEventsJournalEnabled(dir.path, environment: {}),
        isFalse,
      );
    });

    test('detects BD_EVENTS_JOURNAL=1 in environment', () {
      expect(
        BeadsEventsFollower.isEventsJournalEnabled(
          '/nonexistent/workspace',
          environment: {'BD_EVENTS_JOURNAL': '1'},
        ),
        isTrue,
      );
    });
  });

  group('BeadsEventsFollower lifecycle', () {
    test(
      'streams records, advances per-project seq checkpoint, and batches delivery',
      () async {
        final batches = <List<BeadsEventRecord>>[];
        final spawnedArgs = <List<String>>[];
        final procs = <_FakeProcess>[];

        final follower = BeadsEventsFollower(
          onEventsBatch: batches.add,
          onRebaselineNeeded: () {},
          enabledChecker: (_) => true,
          batchWindow: const Duration(milliseconds: 10),
          processStart:
              (
                exe,
                args, {
                workingDirectory,
                environment,
                includeParentEnvironment = true,
                runInShell = false,
                mode = ProcessStartMode.normal,
              }) async {
                spawnedArgs.add(List<String>.from(args));
                final p = _FakeProcess();
                procs.add(p);
                return p;
              },
        );
        addTearDown(follower.dispose);

        follower.start('/repo/a');
        await Future<void>.delayed(const Duration(milliseconds: 10));

        expect(follower.isActive, isTrue);
        expect(spawnedArgs.single, [
          'events',
          'tail',
          '--since',
          '0',
          '--follow',
          '--exit-on-stdin-eof',
          '--json',
        ]);

        procs.single.sendStdoutLine(
          jsonEncode({
            'seq': 10,
            'ts': '2026-04-01T10:00:00Z',
            'op': 'update',
            'issue_id': 'a-1',
            'actor': 'agent',
            'issue': {
              'id': 'a-1',
              'title': 'First',
              'status': 'in_progress',
              'priority': 1,
              'issue_type': 'task',
              'created_at': '2026-04-01T09:00:00Z',
              'updated_at': '2026-04-01T10:00:00Z',
            },
          }),
        );
        procs.single.sendStdoutLine(
          jsonEncode({
            'seq': 11,
            'op': 'close',
            'issue_id': 'a-1',
            'issue': {
              'id': 'a-1',
              'title': 'First',
              'status': 'closed',
              'priority': 1,
              'issue_type': 'task',
              'created_at': '2026-04-01T09:00:00Z',
              'updated_at': '2026-04-01T10:01:00Z',
            },
          }),
        );

        await Future<void>.delayed(const Duration(milliseconds: 40));

        expect(batches, hasLength(1));
        expect(batches.single.map((r) => r.seq), [10, 11]);
        expect(follower.checkpointFor('/repo/a'), 11);

        // Switching to another project stops the first via stdin EOF and uses
        // an independent checkpoint for /repo/b.
        follower.start('/repo/b');
        await Future<void>.delayed(const Duration(milliseconds: 10));

        expect(procs.first.fakeStdin.closed, isTrue);
        expect(spawnedArgs.last, containsAllInOrder(['--since', '0']));
        expect(follower.checkpointFor('/repo/a'), 11);
        expect(follower.checkpointFor('/repo/b'), 0);

        // Returning to /repo/a resumes from seq 11.
        follower.start('/repo/a');
        await Future<void>.delayed(const Duration(milliseconds: 10));
        expect(spawnedArgs.last, containsAllInOrder(['--since', '11']));
      },
    );

    test(
      're-baselines and resumes from head on events_journal_truncated',
      () async {
        var rebaselineCount = 0;
        final spawnedArgs = <List<String>>[];
        final procs = <_FakeProcess>[];

        final follower = BeadsEventsFollower(
          onEventsBatch: (_) {},
          onRebaselineNeeded: () => rebaselineCount++,
          enabledChecker: (_) => true,
          initialRetryDelay: const Duration(milliseconds: 15),
          processStart:
              (
                exe,
                args, {
                workingDirectory,
                environment,
                includeParentEnvironment = true,
                runInShell = false,
                mode = ProcessStartMode.normal,
              }) async {
                spawnedArgs.add(List<String>.from(args));
                final p = _FakeProcess();
                procs.add(p);
                return p;
              },
        );
        addTearDown(follower.dispose);

        follower.start('/repo/trunc', sinceSeq: 5);
        await Future<void>.delayed(const Duration(milliseconds: 10));

        procs.first.sendStdoutLine(
          jsonEncode({
            'code': 'events_journal_truncated',
            'since': 5,
            'floor': 100,
            'head': 250,
          }),
        );
        procs.first.completeExit(1);

        await Future<void>.delayed(const Duration(milliseconds: 60));

        expect(rebaselineCount, 1);
        expect(follower.checkpointFor('/repo/trunc'), 250);
        expect(spawnedArgs, hasLength(2));
        expect(spawnedArgs.last, containsAllInOrder(['--since', '250']));
      },
    );

    test(
      'falls back cleanly without retrying when journal is disabled or bd lacks events',
      () async {
        var spawns = 0;
        final procs = <_FakeProcess>[];

        final follower = BeadsEventsFollower(
          onEventsBatch: (_) {},
          onRebaselineNeeded: () {},
          enabledChecker: (_) => true,
          initialRetryDelay: const Duration(milliseconds: 10),
          processStart:
              (
                exe,
                args, {
                workingDirectory,
                environment,
                includeParentEnvironment = true,
                runInShell = false,
                mode = ProcessStartMode.normal,
              }) async {
                spawns++;
                final p = _FakeProcess();
                procs.add(p);
                return p;
              },
        );
        addTearDown(follower.dispose);

        follower.start('/repo/disabled');
        await Future<void>.delayed(const Duration(milliseconds: 10));
        procs.single.sendStderrLine(
          'note: the events journal is disabled for this workspace',
        );
        procs.single.completeExit(0);

        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(spawns, 1);
        expect(follower.isActive, isFalse);

        // Older bd binary with unknown command -> marks CLI unsupported
        follower.start('/repo/oldcli');
        await Future<void>.delayed(const Duration(milliseconds: 10));
        procs.last.sendStderrLine('Error: unknown command "events" for "bd"');
        procs.last.completeExit(1);

        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(spawns, 2);

        // Subsequent start skips spawning while unsupported cache is set
        follower.start('/repo/another');
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(spawns, 2);
      },
    );

    test('falls back to SIGTERM kill if process ignores stdin EOF', () async {
      final proc = _FakeProcess(exitOnStdinClose: false);
      final follower = BeadsEventsFollower(
        onEventsBatch: (_) {},
        onRebaselineNeeded: () {},
        enabledChecker: (_) => true,
        gracefulStopTimeout: const Duration(milliseconds: 20),
        processStart:
            (
              exe,
              args, {
              workingDirectory,
              environment,
              includeParentEnvironment = true,
              runInShell = false,
              mode = ProcessStartMode.normal,
            }) async => proc,
      );

      follower.start('/repo/stubborn');
      await Future<void>.delayed(const Duration(milliseconds: 10));
      follower.stop();

      expect(proc.fakeStdin.closed, isTrue);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(proc.killed, isTrue);
    });

    test('resetCheckpoint clears seq and restarts follower from 0', () async {
      final spawnedArgs = <List<String>>[];
      final follower = BeadsEventsFollower(
        onEventsBatch: (_) {},
        onRebaselineNeeded: () {},
        enabledChecker: (_) => true,
        processStart:
            (
              exe,
              args, {
              workingDirectory,
              environment,
              includeParentEnvironment = true,
              runInShell = false,
              mode = ProcessStartMode.normal,
            }) async {
              spawnedArgs.add(List<String>.from(args));
              return _FakeProcess();
            },
      );
      addTearDown(follower.dispose);

      follower.start('/repo/sync', sinceSeq: 42);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(follower.checkpointFor('/repo/sync'), 42);

      follower.resetCheckpoint('/repo/sync');
      await Future<void>.delayed(const Duration(milliseconds: 10));

      expect(follower.checkpointFor('/repo/sync'), 0);
      expect(spawnedArgs.last, containsAllInOrder(['--since', '0']));
    });
  });
}
