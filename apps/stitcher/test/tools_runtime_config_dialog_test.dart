import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stitcher/features/tools/tools_runtime_config_dialog.dart';
import 'package:stitcher/l10n/app_localizations.dart';
import 'package:stitcher_platform_api/stitcher_platform_api.dart';

void main() {
  testWidgets(
    'ToolsEndpointConfigDialog prefills endpoint, obscures token, and validates inputs',
    (tester) async {
      Uri? configuredUri;
      String? configuredToken;
      Uri? dialogResult;

      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: FilledButton(
                  onPressed: () async {
                    dialogResult = await showToolsEndpointConfigDialog(
                      context: context,
                      title: 'Configure endpoint',
                      description: 'Enter endpoint details.',
                      endpointLabel: 'HTTPS endpoint URL',
                      tokenLabel: 'Bearer token',
                      tokenHelper:
                          'Kept in memory for this session only and never written to disk.',
                      initialEndpoint: 'https://saved.example.test/api',
                      onConfigure: (uri, token) {
                        if (token == 'bad-service-token') {
                          throw const PlatformServiceException(
                            code: 'invalid_token',
                            message: 'Rejected by service policy.',
                          );
                        }
                        configuredUri = uri;
                        configuredToken = token;
                      },
                    );
                  },
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      final endpointField = tester.widget<TextField>(
        find.byKey(const Key('tools-config-endpoint-field')),
      );
      final tokenField = tester.widget<TextField>(
        find.byKey(const Key('tools-config-token-field')),
      );
      expect(endpointField.controller?.text, 'https://saved.example.test/api');
      expect(tokenField.controller?.text, isEmpty);
      expect(tokenField.obscureText, isTrue);

      // Token visibility toggle reveals and re-obscures the bearer token.
      final visibilityToggle = find.byKey(
        const Key('tools-config-token-visibility'),
      );
      expect(visibilityToggle, findsOneWidget);
      expect(tester.widget<IconButton>(visibilityToggle).tooltip, 'Show token');
      await tester.tap(visibilityToggle);
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<TextField>(
              find.byKey(const Key('tools-config-token-field')),
            )
            .obscureText,
        isFalse,
      );
      expect(tester.widget<IconButton>(visibilityToggle).tooltip, 'Hide token');
      await tester.tap(visibilityToggle);
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<TextField>(
              find.byKey(const Key('tools-config-token-field')),
            )
            .obscureText,
        isTrue,
      );
      expect(tester.widget<IconButton>(visibilityToggle).tooltip, 'Show token');

      // Empty token is rejected inline.
      await tester.tap(find.byKey(const Key('tools-config-save')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('tools-config-error')), findsOneWidget);
      expect(find.byType(ToolsEndpointConfigDialog), findsOneWidget);
      expect(configuredUri, isNull);

      // HTTP endpoint is rejected inline.
      await tester.enterText(
        find.byKey(const Key('tools-config-endpoint-field')),
        'http://insecure.example.test/api',
      );
      await tester.enterText(
        find.byKey(const Key('tools-config-token-field')),
        'session-token',
      );
      await tester.tap(find.byKey(const Key('tools-config-save')));
      await tester.pumpAndSettle();
      expect(
        find.text('Enter a valid HTTPS URL without embedded credentials.'),
        findsOneWidget,
      );
      expect(configuredUri, isNull);

      // Embedded credentials in URL are rejected inline.
      await tester.enterText(
        find.byKey(const Key('tools-config-endpoint-field')),
        'https://alice:secret@sync.example.test/api',
      );
      await tester.tap(find.byKey(const Key('tools-config-save')));
      await tester.pumpAndSettle();
      expect(
        find.text('Enter a valid HTTPS URL without embedded credentials.'),
        findsOneWidget,
      );
      expect(configuredUri, isNull);

      // PlatformServiceException from onConfigure renders inline.
      await tester.enterText(
        find.byKey(const Key('tools-config-endpoint-field')),
        'https://sync.example.test/api',
      );
      await tester.enterText(
        find.byKey(const Key('tools-config-token-field')),
        'bad-service-token',
      );
      await tester.tap(find.byKey(const Key('tools-config-save')));
      await tester.pumpAndSettle();
      expect(find.text('Rejected by service policy.'), findsOneWidget);
      expect(find.byType(ToolsEndpointConfigDialog), findsOneWidget);

      // Valid HTTPS + non-empty token closes dialog and passes values.
      await tester.enterText(
        find.byKey(const Key('tools-config-token-field')),
        'valid-session-token',
      );
      await tester.tap(find.byKey(const Key('tools-config-save')));
      await tester.pumpAndSettle();
      expect(find.byType(ToolsEndpointConfigDialog), findsNothing);
      expect(configuredUri, Uri.parse('https://sync.example.test/api'));
      expect(configuredToken, 'valid-session-token');
      expect(dialogResult, Uri.parse('https://sync.example.test/api'));
    },
  );
}
