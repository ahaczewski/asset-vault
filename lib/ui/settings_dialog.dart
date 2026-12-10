import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart' show appBuildName;
import 'package:material_ui/material_ui.dart';

import '../app/app_state.dart';
import '../app/browser.dart';
import '../app/library.dart';
import 'add_account_dialog.dart';
import 'install_flow.dart';

const repoUrl = 'https://github.com/ahaczewski/asset-vault';

/// The pubspec version; `flutter run` and `flutter build` define it, tests do not.
const appVersion = appBuildName ?? 'dev';

/// Vault folder, known projects, accounts and about.
Future<void> showSettingsDialog(BuildContext context) =>
    showDialog(context: context, builder: (context) => const _SettingsDialog());

class _SettingsDialog extends StatelessWidget {
  const _SettingsDialog();

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final text = Theme.of(context).textTheme;
    final muted = TextStyle(color: Theme.of(context).colorScheme.outline);
    return AlertDialog(
      title: const Text('Settings'),
      content: SizedBox(
        width: 600,
        child: ListenableBuilder(
          listenable: Listenable.merge([
            state.downloads,
            state.projects,
            state.library,
          ]),
          builder: (context, _) => ListView(
            shrinkWrap: true,
            children: [
              Text('Vault folder', style: text.titleSmall),
              Row(
                children: [
                  Expanded(child: SelectableText(state.downloads.root)),
                  TextButton(
                    onPressed: () => _changeVault(context),
                    child: const Text('Change...'),
                  ),
                ],
              ),
              Text(
                'Changing the folder does not move downloads already in the '
                'old one; move them yourself if you want to keep them.',
                style: muted,
              ),
              const SizedBox(height: 16),
              Text('Projects', style: text.titleSmall),
              if (state.projects.known.isEmpty)
                Text('No projects yet.', style: muted),
              for (final path in state.projects.known)
                Row(
                  children: [
                    Expanded(child: Text(path)),
                    IconButton(
                      tooltip: 'Forget project (files are not touched)',
                      icon: const Icon(Icons.remove_circle_outline),
                      onPressed: () => state.projects.remove(path),
                    ),
                  ],
                ),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: () => addProject(context),
                  icon: const Icon(Icons.add),
                  label: const Text('Add project...'),
                ),
              ),
              const SizedBox(height: 16),
              Text('Epic accounts', style: text.titleSmall),
              for (final a in state.library.accounts) Text(a.name),
              Text(
                'Sync or remove an account from its menu in the sidebar.',
                style: muted,
              ),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: () => showAddAccountDialog(context),
                  icon: const Icon(Icons.person_add),
                  label: const Text('Add account'),
                ),
              ),
              const SizedBox(height: 16),
              Text('About', style: text.titleSmall),
              Text('Asset Vault $appVersion'),
              Text(
                'Open source under the MIT license. Not affiliated with or '
                'endorsed by Epic Games.',
                style: muted,
              ),
              Row(
                children: [
                  TextButton.icon(
                    onPressed: () => _open(context, repoUrl),
                    icon: const Icon(Icons.open_in_new),
                    label: const Text('Source code'),
                  ),
                  TextButton(
                    onPressed: () => showLicensePage(
                      context: context,
                      applicationName: 'Asset Vault',
                      applicationVersion: appVersion,
                    ),
                    child: const Text('Licenses'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Close'),
        ),
      ],
    );
  }

  Future<void> _open(BuildContext context, String url) async {
    try {
      await openInBrowser(url);
    } on Object catch (e) {
      if (context.mounted) tell(context, describeError(e), error: true);
    }
  }

  Future<void> _changeVault(BuildContext context) async {
    final downloads = AppScope.of(context).downloads;
    final path = await getDirectoryPath(
      initialDirectory: downloads.root,
      confirmButtonText: 'Use as vault',
    );
    if (path == null || path == downloads.root || !context.mounted) return;
    final ok = await confirm(
      context,
      'Use $path as the vault?',
      'New downloads go there. Files in ${downloads.root} are not moved or '
          'deleted.',
      ok: 'Use folder',
    );
    if (!ok) return;
    try {
      await downloads.setRoot(path);
    } on Object catch (e) {
      if (context.mounted) tell(context, describeError(e), error: true);
    }
  }
}
