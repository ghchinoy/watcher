import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:agent_watcher/models/issue.dart';
import 'package:agent_watcher/services/generative_ai_service.dart';
import 'package:agent_watcher/state/settings_repository.dart';

void main() {
  group('GenerativeAiService Tests', () {
    test(
      'generateHealthInsights branches to direct_gemini and uses the provided API key',
      () async {
        final config = GenerativeModelConfig(
          id: 'test-model',
          displayName: 'Test Model',
          identifier: 'gemini-helium',
          region: 'global',
        );

        var didCallMock = false;
        final mockClient = MockClient((request) async {
          didCallMock = true;
          expect(
            request.url.toString(),
            contains('models/gemini-helium:generateContent'),
          );
          expect(request.url.queryParameters['key'], 'dummy-gemini-key');
          expect(request.method, 'POST');

          final payload = jsonDecode(request.body);
          expect(payload['contents'], isNotEmpty);
          expect(
            payload['generationConfig']['responseMimeType'],
            'application/json',
          );
          expect(
            payload['generationConfig']['maxOutputTokens'],
            greaterThanOrEqualTo(8192),
          );

          final responseJson = {
            'candidates': [
              {
                'content': {
                  'parts': [
                    {'thought': true, 'text': 'Analyzing graph...'},
                    {
                      'text': jsonEncode({
                        'summary':
                            'The database structural check shows minor issues.',
                        'recommendations': <dynamic>[],
                      }),
                    },
                  ],
                },
              },
            ],
          };

          return http.Response(jsonEncode(responseJson), 200);
        });

        final result = await GenerativeAiService.generateHealthInsights(
          gcpProjectId: null,
          defaultAiModel: config,
          issues: [],
          diagnostics: [],
          aiProvider: 'direct_gemini',
          geminiApiKey: 'dummy-gemini-key',
          client: mockClient,
        );

        expect(didCallMock, isTrue);
        expect(result, isNotNull);
        final data = jsonDecode(result!) as Map<String, dynamic>;
        expect(
          data['summary'],
          'The database structural check shows minor issues.',
        );
      },
    );

    test(
      'generateHealthInsights returns null if direct_gemini and geminiApiKey is missing',
      () async {
        final config = GenerativeModelConfig(
          id: 'test-model',
          displayName: 'Test Model',
          identifier: 'gemini-helium',
          region: 'global',
        );

        final result = await GenerativeAiService.generateHealthInsights(
          gcpProjectId: null,
          defaultAiModel: config,
          issues: [],
          diagnostics: [],
          aiProvider: 'direct_gemini',
          geminiApiKey: null,
        );

        expect(result, isNull);
      },
    );

    test(
      'summarizeIssueResolution branches to direct_gemini and uses the provided API key',
      () async {
        final config = GenerativeModelConfig(
          id: 'test-model',
          displayName: 'Test Model',
          identifier: 'gemini-helium',
          region: 'global',
        );

        final issue = Issue(
          id: 'watcher-1',
          title: 'Crash on startup',
          description: 'App crashes immediately on startup',
          status: 'open',
          priority: 1,
          issueType: 'bug',
          createdAt: DateTime.now(),
          createdBy: 'user',
          updatedAt: DateTime.now(),
        );

        var didCallMock = false;
        final mockClient = MockClient((request) async {
          didCallMock = true;
          expect(
            request.url.toString(),
            contains('models/gemini-helium:generateContent'),
          );
          expect(request.url.queryParameters['key'], 'dummy-gemini-key');

          final payload = jsonDecode(request.body);
          expect(
            payload['generationConfig']['maxOutputTokens'],
            greaterThanOrEqualTo(2048),
          );

          final responseJson = {
            'candidates': [
              {
                'content': {
                  'parts': [
                    {'thought': true, 'text': 'Summarizing...'},
                    {'text': 'Fixed the initialization race condition.'},
                  ],
                },
              },
            ],
          };

          return http.Response(jsonEncode(responseJson), 200);
        });

        final result = await GenerativeAiService.summarizeIssueResolution(
          gcpProjectId: null,
          defaultAiModel: config,
          issue: issue,
          comments: [],
          aiProvider: 'direct_gemini',
          geminiApiKey: 'dummy-gemini-key',
          client: mockClient,
        );

        expect(didCallMock, isTrue);
        expect(result, 'Fixed the initialization race condition.');
      },
    );

    test(
      'summarizeIssueResolution returns null if direct_gemini and geminiApiKey is missing',
      () async {
        final config = GenerativeModelConfig(
          id: 'test-model',
          displayName: 'Test Model',
          identifier: 'gemini-helium',
          region: 'global',
        );

        final issue = Issue(
          id: 'watcher-1',
          title: 'Crash on startup',
          description: 'App crashes immediately on startup',
          status: 'open',
          priority: 1,
          issueType: 'bug',
          createdAt: DateTime.now(),
          createdBy: 'user',
          updatedAt: DateTime.now(),
        );

        final result = await GenerativeAiService.summarizeIssueResolution(
          gcpProjectId: null,
          defaultAiModel: config,
          issue: issue,
          comments: [],
          aiProvider: 'direct_gemini',
          geminiApiKey: null,
        );

        expect(result, isNull);
      },
    );
  });
}
