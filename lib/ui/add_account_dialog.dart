import 'package:asset_vault/epic/epic.dart';
import 'package:material_ui/material_ui.dart';

import '../app/app_state.dart';
import '../app/browser.dart';
import '../app/library.dart';

Future<void> showAddAccountDialog(BuildContext context) =>
    showDialog(context: context, builder: (_) => const AddAccountDialog());

/// Login flow: open Epic's login page in the browser, paste the code back.
class AddAccountDialog extends StatefulWidget {
  const AddAccountDialog({super.key});

  @override
  State<AddAccountDialog> createState() => _AddAccountDialogState();
}

class _AddAccountDialogState extends State<AddAccountDialog> {
  final _code = TextEditingController();
  String? _error;
  String? _continuation;
  bool _busy = false;

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  Future<void> _openLogin() async {
    try {
      await openInBrowser(loginUrl(logoutFirst: true));
    } on Object catch (e) {
      setState(() => _error = 'Could not open the browser: $e');
    }
  }

  Future<void> _add() async {
    setState(() {
      _busy = true;
      _error = null;
      _continuation = null;
    });
    try {
      await AppScope.of(context).library.addAccount(_code.text);
      if (mounted) Navigator.pop(context);
    } on Object catch (e) {
      if (mounted) {
        setState(() {
          _error = describeError(e);
          _continuation = e is EpicApiException ? e.continuationUrl : null;
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Add Epic account'),
      content: SizedBox(
        width: 480,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              '1. Open the Epic login page and sign in with the account to add '
              '(or whose login expired). Any account signed in in the '
              'browser is signed out first.',
            ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: _openLogin,
              icon: const Icon(Icons.open_in_browser),
              label: const Text('Open Epic login'),
            ),
            const SizedBox(height: 16),
            const Text(
              '2. The page then shows a short JSON text. Paste the '
              'authorizationCode value, or the whole page, here:',
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _code,
              autofocus: true,
              maxLines: 3,
              minLines: 1,
              decoration: InputDecoration(
                border: const OutlineInputBorder(),
                hintText: 'authorizationCode or the JSON page',
                errorText: _error,
                errorMaxLines: 4,
              ),
              onSubmitted: (_) => _busy ? null : _add(),
            ),
            if (_continuation case final url?)
              TextButton.icon(
                onPressed: () => openInBrowser(url),
                icon: const Icon(Icons.open_in_browser),
                label: const Text('Open the page Epic asks for'),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _busy ? null : _add,
          child: _busy
              ? const SizedBox.square(
                  dimension: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Text('Add'),
        ),
      ],
    );
  }
}
