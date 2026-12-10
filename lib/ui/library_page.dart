import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../app/app_state.dart';
import 'add_account_dialog.dart';
import 'asset_grid.dart';
import 'detail_panel.dart';
import 'sidebar.dart';
import 'toolbar.dart';

/// The main window: sidebar, toolbar + grid, and the detail panel when
/// something is selected.
class LibraryPage extends StatefulWidget {
  const LibraryPage({super.key});

  @override
  State<LibraryPage> createState() => _LibraryPageState();
}

class _LibraryPageState extends State<LibraryPage> {
  final _searchFocus = FocusNode(debugLabel: 'search');

  @override
  void dispose() {
    _searchFocus.dispose();

    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyF, meta: true):
            _searchFocus.requestFocus,
        const SingleActivator(LogicalKeyboardKey.keyF, control: true):
            _searchFocus.requestFocus,
      },
      child: Scaffold(
        body: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const SizedBox(width: 250, child: Sidebar()),
            const VerticalDivider(width: 1),
            Expanded(
              child: Column(
                children: [
                  Toolbar(searchFocus: _searchFocus, density: state.density),
                  const Divider(height: 1),
                  Expanded(
                    child: ListenableBuilder(
                      listenable: state.library,
                      builder: (context, _) => _content(state),
                    ),
                  ),
                ],
              ),
            ),
            ListenableBuilder(
              listenable: state.browse,
              builder: (context, _) {
                final browse = state.browse;
                if (browse.selected.isEmpty) return const SizedBox.shrink();
                final focused = browse.focused;
                return Row(
                  children: [
                    const VerticalDivider(width: 1),
                    SizedBox(
                      width: 400,
                      child: focused != null
                          ? DetailPanel(
                              key: ValueKey(focused.key),
                              asset: focused,
                            )
                          : const BulkPanel(),
                    ),
                  ],
                );
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget _content(AppState state) {
    final library = state.library;
    if (!library.loaded) {
      return const Center(child: CircularProgressIndicator());
    }
    if (library.error case final error?) {
      return Center(
        child: Text(
          error,
          style: TextStyle(color: Theme.of(context).colorScheme.error),
        ),
      );
    }
    if (library.accounts.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.inventory_2_outlined, size: 64),
            const SizedBox(height: 16),
            const Text('No Epic accounts yet.'),
            const SizedBox(height: 4),
            const Text('Add one to see the assets it owns on Fab.'),
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: () => showAddAccountDialog(context),
              icon: const Icon(Icons.person_add),
              label: const Text('Add account'),
            ),
          ],
        ),
      );
    }
    if (library.assets.isEmpty) {
      final syncing = library.accounts.any((a) => a.syncing);
      return Center(
        child: syncing
            ? const Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  CircularProgressIndicator(),
                  SizedBox(height: 16),
                  Text('Loading the library from Fab...'),
                ],
              )
            : const Text('No assets. Use Sync to load the library.'),
      );
    }
    return AssetGrid(density: state.density);
  }
}
