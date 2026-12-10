import 'package:flutter/material.dart';
import 'package:stitcher/l10n/app_localizations.dart';
import 'package:stitcher_platform_api/stitcher_platform_api.dart';

/// Prompts the user for an HTTPS endpoint URL and a session-only bearer token.
///
/// The token field always starts empty and is never persisted by this dialog.
Future<Uri?> showToolsEndpointConfigDialog({
  required BuildContext context,
  required String title,
  required String description,
  required String endpointLabel,
  required String tokenLabel,
  required String tokenHelper,
  required void Function(Uri endpoint, String bearerToken) onConfigure,
  String? initialEndpoint,
}) {
  return showDialog<Uri>(
    context: context,
    builder: (_) => ToolsEndpointConfigDialog(
      title: title,
      description: description,
      endpointLabel: endpointLabel,
      tokenLabel: tokenLabel,
      tokenHelper: tokenHelper,
      initialEndpoint: initialEndpoint,
      onConfigure: onConfigure,
    ),
  );
}

class ToolsEndpointConfigDialog extends StatefulWidget {
  final String title;
  final String description;
  final String endpointLabel;
  final String tokenLabel;
  final String tokenHelper;
  final String? initialEndpoint;
  final void Function(Uri endpoint, String bearerToken) onConfigure;

  const ToolsEndpointConfigDialog({
    super.key,
    required this.title,
    required this.description,
    required this.endpointLabel,
    required this.tokenLabel,
    required this.tokenHelper,
    required this.onConfigure,
    this.initialEndpoint,
  });

  @override
  State<ToolsEndpointConfigDialog> createState() =>
      _ToolsEndpointConfigDialogState();
}

class _ToolsEndpointConfigDialogState extends State<ToolsEndpointConfigDialog> {
  late final TextEditingController _endpointController;
  final TextEditingController _tokenController = TextEditingController();
  bool _obscureToken = true;
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    _endpointController = TextEditingController(
      text: widget.initialEndpoint ?? '',
    );
  }

  @override
  void dispose() {
    _endpointController.dispose();
    _tokenController.dispose();
    super.dispose();
  }

  void _submit() {
    final strings = AppLocalizations.of(context);
    final rawEndpoint = _endpointController.text.trim();
    final uri = Uri.tryParse(rawEndpoint);
    if (rawEndpoint.isEmpty ||
        uri == null ||
        uri.scheme.toLowerCase() != 'https' ||
        uri.host.isEmpty ||
        (uri.hasPort && uri.port <= 0) ||
        uri.userInfo.isNotEmpty) {
      setState(() => _errorMessage = strings.advancedToolsConfigInvalidUrl);
      return;
    }
    final token = _tokenController.text.trim();
    if (token.isEmpty) {
      setState(() => _errorMessage = strings.advancedToolsConfigEmptyToken);
      return;
    }
    try {
      widget.onConfigure(uri, token);
    } on PlatformServiceException catch (error) {
      setState(() => _errorMessage = error.message);
      return;
    }
    Navigator.of(context).pop(uri);
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    return AlertDialog(
      title: Text(widget.title),
      content: SingleChildScrollView(
        child: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(widget.description),
              const SizedBox(height: 16),
              TextField(
                key: const Key('tools-config-endpoint-field'),
                controller: _endpointController,
                keyboardType: TextInputType.url,
                autocorrect: false,
                enableSuggestions: false,
                decoration: InputDecoration(
                  labelText: widget.endpointLabel,
                  hintText: strings.advancedToolsWebUrlHint,
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                key: const Key('tools-config-token-field'),
                controller: _tokenController,
                obscureText: _obscureToken,
                autocorrect: false,
                enableSuggestions: false,
                decoration: InputDecoration(
                  labelText: widget.tokenLabel,
                  helperText: widget.tokenHelper,
                  helperMaxLines: 2,
                  suffixIcon: IconButton(
                    key: const Key('tools-config-token-visibility'),
                    tooltip: _obscureToken
                        ? strings.advancedToolsShowToken
                        : strings.advancedToolsHideToken,
                    icon: Icon(
                      _obscureToken
                          ? Icons.visibility_outlined
                          : Icons.visibility_off_outlined,
                    ),
                    onPressed: () =>
                        setState(() => _obscureToken = !_obscureToken),
                  ),
                ),
                onSubmitted: (_) => _submit(),
              ),
              if (_errorMessage case final String error) ...[
                const SizedBox(height: 12),
                Semantics(
                  liveRegion: true,
                  child: Text(
                    error,
                    key: const Key('tools-config-error'),
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(strings.advancedToolsCancel),
        ),
        FilledButton(
          key: const Key('tools-config-save'),
          onPressed: _submit,
          child: Text(strings.advancedToolsSave),
        ),
      ],
    );
  }
}
