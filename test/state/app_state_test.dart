import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:agent_watcher/state/app_state.dart';
import 'package:agent_watcher/state/beads_events_follower.dart';
import 'package:agent_watcher/models/issue.dart';
import 'package:agent_watcher/models/interaction.dart';
import 'package:agent_watcher/services/beads_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  group('Project model', () {
    test('extracts name from path correctly', () {
      final project = Project('/Users/username/projects/my_project');
      expect(project.name, 'my_project');
      expect(project.path, '/Users/username/projects/my_project');
    });

    test('handles path with trailing slash gracefully or normally', () {
      // In Dart, split('/') on string ending in '/' gives empty string last
      // So let's check what it does currently.
      final project = Project('/Users/username/projects/my_project/');
      expect(project.name, ''); // Based on the current simple implementation
    });
  });

  group('AppState', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('dev.fluttercommunity.plus/package_info'),
            (MethodCall methodCall) async {
              if (methodCall.method == 'getAll') {
                return <String, dynamic>{
                  'appName': 'watcher',
                  'packageName': 'wtf.ghc.watcher',
                  'version': '1.0.0',
                  'buildNumber': '1',
                  'buildSignature': '',
                };
              }
              return null;
            },
          );
    });

    test('initializes with empty projects if no shared prefs', () async {
      final state = AppState();
      // AppState calls _loadSettings() which calls PackageInfo.fromPlatform()
      // We need to wait for it to complete.
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(state.projects, isEmpty);
      expect(state.selectedProject, isNull);
    });

    test(
      'addProject adds a project and selects it if it is the first',
      () async {
        final state = AppState();
        await state.addProject('/some/path');

        expect(state.projects.length, 1);
        expect(state.projects.first.path, '/some/path');
        expect(state.selectedProject?.path, '/some/path');
      },
    );

    test(
      'addProject selects the new project even when one is already selected',
      () async {
        final state = AppState();
        await state.addProject('/some/path1');
        expect(state.selectedProject?.path, '/some/path1');

        await state.addProject('/some/path2');

        // The newly added project must become selected immediately.
        expect(state.projects.length, 2);
        expect(state.selectedProject?.path, '/some/path2');
      },
    );

    test(
      'removeProject removes the project and updates selected project',
      () async {
        final state = AppState();
        await state.addProject('/some/path1');
        await state.addProject('/some/path2');

        expect(state.projects.length, 2);

        final p1 = state.projects.firstWhere((p) => p.path == '/some/path1');
        await state.removeProject(p1);

        expect(state.projects.length, 1);
        expect(state.projects.first.path, '/some/path2');
      },
    );

    test('first-run seed uses gemini-helium as default', () async {
      // Empty prefs → seed path
      final state = AppState();
      await Future<void>.delayed(const Duration(milliseconds: 200));

      expect(state.aiModels, isNotEmpty);
      final defaultModel = state.defaultAiModel;
      expect(defaultModel, isNotNull);
      expect(defaultModel!.identifier, 'gemini-helium');
      expect(defaultModel.region, 'global');
    });

    test(
      'v3 migration replaces legacy defaults with gemini-helium and removes 3.1 models',
      () async {
        // Simulate an existing install with legacy preview + a 3.1 model,
        // seed version absent (defaults to 1).
        final oldModel = GenerativeModelConfig(
          id: 'default-flash-3',
          displayName: 'Gemini 3 Flash (Preview)',
          identifier: 'gemini-3-flash-preview',
          region: 'global',
        );
        final removed31 = GenerativeModelConfig(
          id: 'old-31',
          displayName: 'Gemini 3.1 Flash Lite',
          identifier: 'gemini-3.1-flash-lite',
          region: 'global',
        );
        final prefs = await SharedPreferences.getInstance();
        await prefs.setStringList('ai_models', [
          jsonEncode(oldModel.toJson()),
          jsonEncode(removed31.toJson()),
        ]);
        await prefs.setString('default_ai_model_id', 'default-flash-3');
        await prefs.remove('model_seed_version');

        final state = AppState();
        await Future<void>.delayed(const Duration(milliseconds: 200));

        // 3.1 removed, old entry migrated in-place to Gemini Helium
        expect(state.aiModels.length, 1);
        expect(state.aiModels.first.id, 'default-flash-3'); // id preserved
        expect(state.aiModels.first.identifier, 'gemini-helium');
        expect(state.aiModels.first.region, 'global');

        // defaultAiModelId still resolves correctly
        expect(state.defaultAiModel?.identifier, 'gemini-helium');
      },
    );

    test(
      'v3 migration is idempotent for installs already on current seed',
      () async {
        // Simulate an install already on v3
        final currentModel = GenerativeModelConfig(
          id: 'default-gemini-helium',
          displayName: 'Gemini Helium',
          identifier: 'gemini-helium',
          region: 'global',
        );
        final prefs = await SharedPreferences.getInstance();
        await prefs.setStringList('ai_models', [
          jsonEncode(currentModel.toJson()),
        ]);
        await prefs.setString('default_ai_model_id', 'default-gemini-helium');
        await prefs.setInt('model_seed_version', 3);

        final state = AppState();
        await Future<void>.delayed(const Duration(milliseconds: 200));

        // Nothing changed
        expect(state.aiModels.first.identifier, 'gemini-helium');
        expect(state.defaultAiModel?.identifier, 'gemini-helium');
      },
    );

    test(
      'refreshData coalesces concurrent triggers via trailing-edge coalescing (RACE-02)',
      () async {
        final state = AppState();
        state.selectedProject = Project('/dummy');
        final fakeService = FakeBeadsService();
        state.currentServiceForTesting = fakeService;

        // Trigger multiple refreshes concurrently/synchronously (without awaiting)
        final f1 = state.refreshDataForTesting();
        final f2 = state.refreshDataForTesting();
        final f3 = state.refreshDataForTesting();

        await Future.wait([f1, f2, f3]);

        // The first run runs immediately. The second and third runs are queued.
        // The second run starts when the first finishes.
        // The third run is queued during the second run's loop, or during the first run's loop.
        // Thus, getIssues() should be called exactly TWICE!
        expect(fakeService.getIssuesCount, 2);
      },
    );

    group('isAIAssistantConfigured permutations', () {
      test('is false when aiEnabled is false', () {
        final state = AppState();
        state.aiEnabled = false;
        state.aiProvider = 'direct_gemini';
        state.geminiApiKey = 'key123';
        state.gcpProjectId = 'project123';
        expect(state.isAIAssistantConfigured, isFalse);
      });

      test(
        'is false when aiEnabled is true but direct_gemini and geminiApiKey is null/empty',
        () {
          final state = AppState();
          state.aiEnabled = true;
          state.aiProvider = 'direct_gemini';
          state.geminiApiKey = null;
          expect(state.isAIAssistantConfigured, isFalse);

          state.geminiApiKey = '';
          expect(state.isAIAssistantConfigured, isFalse);
        },
      );

      test(
        'is true when aiEnabled is true, direct_gemini and geminiApiKey is configured',
        () {
          final state = AppState();
          state.aiEnabled = true;
          state.aiProvider = 'direct_gemini';
          state.geminiApiKey = 'valid-key';
          expect(state.isAIAssistantConfigured, isTrue);
        },
      );

      test(
        'is false when aiEnabled is true but gcp_vertex and gcpProjectId is null/empty',
        () {
          final state = AppState();
          state.aiEnabled = true;
          state.aiProvider = 'gcp_vertex';
          state.gcpProjectId = null;
          expect(state.isAIAssistantConfigured, isFalse);

          state.gcpProjectId = '';
          expect(state.isAIAssistantConfigured, isFalse);
        },
      );

      test(
        'is true when aiEnabled is true, gcp_vertex and gcpProjectId is configured',
        () {
          final state = AppState();
          state.aiEnabled = true;
          state.aiProvider = 'gcp_vertex';
          state.gcpProjectId = 'valid-project-id';
          expect(state.isAIAssistantConfigured, isTrue);
        },
      );
    });

    group('SchemaMigrationGate', () {
      test('parses remote migration json correctly', () {
        final jsonMap = {
          'pending': 4,
          'current_version': 'v49',
          'target_version': 'v53',
          'mode': 'remote',
          'commands': [
            'BD_ALLOW_REMOTE_MIGRATE=1 bd migrate schema',
            'bd dolt push',
          ],
        };
        final gate = SchemaMigrationGate.fromJson(jsonMap);
        expect(gate.pending, 4);
        expect(gate.currentVersion, 'v49');
        expect(gate.targetVersion, 'v53');
        expect(gate.mode, 'remote');
        expect(gate.commands, [
          'BD_ALLOW_REMOTE_MIGRATE=1 bd migrate schema',
          'bd dolt push',
        ]);
      });

      test('parses local migration json correctly', () {
        final jsonMap = {
          'pending': 2,
          'current_version': 'v52',
          'target_version': 'v54',
          'mode': 'local',
          'commands': ['bd migrate schema'],
        };
        final gate = SchemaMigrationGate.fromJson(jsonMap);
        expect(gate.pending, 2);
        expect(gate.currentVersion, 'v52');
        expect(gate.targetVersion, 'v54');
        expect(gate.mode, 'local');
        expect(gate.commands, ['bd migrate schema']);
      });

      test('uses defaults for missing fields', () {
        final gate = SchemaMigrationGate.fromJson({});
        expect(gate.pending, 0);
        expect(gate.currentVersion, '');
        expect(gate.targetVersion, '');
        expect(gate.mode, 'remote');
        expect(gate.commands, isEmpty);
      });
    });

    group('applyEventRecords (bd events tail)', () {
      test(
        'applies create, update, close, and delete incrementally while preserving dependencies',
        () async {
          final state = AppState();
          state.selectedProject = Project('/dummy');
          final fakeService = FakeBeadsService();
          state.currentServiceForTesting = fakeService;

          final existing = Issue(
            id: 'w-1',
            title: 'Original',
            status: 'open',
            priority: 2,
            issueType: 'task',
            createdAt: DateTime.utc(2026, 4, 1, 9),
            updatedAt: DateTime.utc(2026, 4, 1, 9),
            dependencies: [
              Dependency(issueId: 'w-1', dependsOnId: 'w-0', type: 'blocks'),
            ],
          );
          state.currentIssues = [existing];
          state.selectedIssue = existing;

          // Update without dependencies -> preserves existing dependencies and
          // does not require an immediate full refresh RPC.
          state.applyEventRecords([
            BeadsEventRecord.tryFromJson({
              'seq': 1,
              'op': 'update',
              'issue_id': 'w-1',
              'issue': {
                'id': 'w-1',
                'title': 'Updated via agent',
                'status': 'in_progress',
                'priority': 1,
                'issue_type': 'task',
                'created_at': '2026-04-01T09:00:00Z',
                'updated_at': '2026-04-01T10:00:00Z',
              },
            })!,
          ]);

          expect(state.currentIssues, hasLength(1));
          expect(state.currentIssues.first.title, 'Updated via agent');
          expect(state.currentIssues.first.status, 'in_progress');
          expect(state.currentIssues.first.dependencies, hasLength(1));
          expect(state.selectedIssue?.title, 'Updated via agent');
          expect(fakeService.getIssuesCount, 0);

          // Delete removes issue, clears selectedIssue, and triggers refresh.
          state.applyEventRecords([
            const BeadsEventRecord(seq: 2, op: 'delete', issueId: 'w-1'),
          ]);

          expect(state.currentIssues, isEmpty);
          expect(state.selectedIssue, isNull);
          await Future<void>.delayed(const Duration(milliseconds: 30));
          expect(fakeService.getIssuesCount, 1);
        },
      );

      test('triggers coalesced refresh on dep_add and comment ops', () async {
        final state = AppState();
        state.selectedProject = Project('/dummy');
        final fakeService = FakeBeadsService();
        state.currentServiceForTesting = fakeService;

        state.applyEventRecords([
          const BeadsEventRecord(
            seq: 3,
            op: 'dep_add',
            issueId: 'w-2',
            dep: {'kind': 'blocks', 'target': 'w-1'},
          ),
          const BeadsEventRecord(
            seq: 4,
            op: 'comment',
            issueId: 'w-2',
            comment: {'id': 'c-1', 'author': 'agent', 'text': 'Done'},
          ),
        ]);

        await Future<void>.delayed(const Duration(milliseconds: 30));
        expect(fakeService.getIssuesCount, 1);
      });
    });

    group('cached project activity (watcher-4h4)', () {
      test(
        'hasUnreadActivity, getProjectLastActivity, and activity sort read from async cache',
        () {
          final state = AppState();
          final older = Project('/nonexistent/alpha');
          final newer = Project('/nonexistent/beta');
          state.projects = [older, newer];
          state.selectedProject = older;

          final now = DateTime.now();
          state.setProjectLastActivityForTesting(
            older.path,
            now.subtract(const Duration(hours: 3)),
          );
          state.setProjectLastActivityForTesting(
            newer.path,
            now.subtract(const Duration(minutes: 5)),
          );
          state.projectLastViewed[newer.path] = now.subtract(
            const Duration(hours: 1),
          );

          expect(state.hasUnreadActivity(older), isFalse); // selected
          expect(state.hasUnreadActivity(newer), isTrue); // modified > viewed
          expect(state.getProjectLastActivity(older), '3h');
          expect(state.getProjectLastActivity(newer), '5m');

          state.sidebarSortOrder = SidebarSortOrder.activity;
          expect(state.sortedProjects.map((p) => p.path), [
            newer.path,
            older.path,
          ]);
        },
      );
    });
  });
}

class FakeBeadsService implements BeadsService {
  int getIssuesCount = 0;
  final Duration delay;

  FakeBeadsService({this.delay = const Duration(milliseconds: 10)});

  @override
  Future<List<Issue>> getIssues() async {
    getIssuesCount++;
    await Future<void>.delayed(delay);
    return [];
  }

  @override
  Future<List<Interaction>> getInteractions() async {
    await Future<void>.delayed(delay);
    return [];
  }

  @override
  Future<List<Map<String, String>>> getPeers() async {
    await Future<void>.delayed(delay);
    return [];
  }

  @override
  Future<HealthCheckResult> checkHealth() async {
    return HealthCheckResult(status: 'healthy', diagnostics: []);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
