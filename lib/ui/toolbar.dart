import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../app/app_state.dart';
import '../app/downloads.dart';
import '../app/query.dart';
import 'download_all_dialog.dart';
import 'downloads_dialog.dart';
import 'install_flow.dart';
import 'settings_dialog.dart';

/// Search, result count, sort and card size above the grid.
class Toolbar extends StatefulWidget {
  const Toolbar({super.key, required this.searchFocus, required this.density});

  final FocusNode searchFocus;
  final ValueNotifier<Density> density;

  @override
  State<Toolbar> createState() => _ToolbarState();
}

class _ToolbarState extends State<Toolbar> {
  late final _search = TextEditingController(
    text: AppScope.of(context).browse.query.text,
  );

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final browse = AppScope.of(context).browse;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: ListenableBuilder(
        listenable: browse,
        builder: (context, _) {
          if (_search.text != browse.query.text) {
            _search.text = browse.query.text;
          }
          return Row(
            children: [
              Expanded(
                child: CallbackShortcuts(
                  bindings: {
                    const SingleActivator(LogicalKeyboardKey.escape): () {
                      _search.clear();
                      browse.setText('');
                    },
                  },
                  child: TextField(
                    controller: _search,
                    focusNode: widget.searchFocus,
                    onChanged: browse.setText,
                    decoration: InputDecoration(
                      isDense: true,
                      prefixIcon: const Icon(Icons.search),
                      hintText: 'Search title, seller, category, tag',
                      border: const OutlineInputBorder(),
                      suffixIcon: browse.query.text.isEmpty
                          ? null
                          : IconButton(
                              tooltip: 'Clear',
                              icon: const Icon(Icons.clear),
                              onPressed: () {
                                _search.clear();
                                browse.update((q) => q.text = '');
                              },
                            ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 16),
              SizedBox(
                width: 110,
                child: Text(
                  browse.results.length == 1
                      ? '1 asset'
                      : '${browse.results.length} assets',
                  textAlign: TextAlign.end,
                ),
              ),
              const _DownloadAllButton(),
              const SizedBox(width: 8),
              DropdownButton<SortBy>(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                borderRadius: BorderRadius.circular(8),
                menuMaxHeight: 420,
                value: browse.query.sort,
                underline: const SizedBox.shrink(),
                items: [
                  for (final s in SortBy.values)
                    DropdownMenuItem(value: s, child: Text('Sort: ${s.label}')),
                ],
                onChanged: (s) => browse.update((q) => q.sort = s!),
              ),
              const SizedBox(width: 16),
              ValueListenableBuilder(
                valueListenable: widget.density,
                builder: (context, density, _) => SegmentedButton<Density>(
                  showSelectedIcon: false,
                  segments: [
                    for (final d in Density.values)
                      ButtonSegment(
                        value: d,
                        label: Text(d.label),
                        tooltip: 'Card size ${d.label}',
                      ),
                  ],
                  selected: {density},
                  onSelectionChanged: (s) => widget.density.value = s.single,
                ),
              ),
              const SizedBox(width: 8),
              const _DownloadsButton(),
              IconButton(
                tooltip: 'Settings',
                icon: const Icon(Icons.settings_outlined),
                onPressed: () => showSettingsDialog(context),
              ),
            ],
          );
        },
      ),
    );
  }
}

/// The current project: installs default to it, and cards show what is
/// installed in it.
class ProjectPicker extends StatelessWidget {
  const ProjectPicker({super.key});

  static const _add = '\u0000add';

  @override
  Widget build(BuildContext context) {
    final projects = AppScope.of(context).projects;
    return ListenableBuilder(
      listenable: projects,
      builder: (context, _) {
        final current = projects.current?.path;
        final engine = projects.current?.engineVersion;
        return Tooltip(
          message:
              projects.error ??
              (current == null
                  ? 'Choose the project to install into'
                  : '$current${engine == null ? '' : ' (${engineLabel(engine)})'}'),
          child: DropdownButton<String?>(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            borderRadius: BorderRadius.circular(8),
            menuMaxHeight: 420,
            isExpanded: true,
            value: current,
            underline: const SizedBox.shrink(),
            icon: Icon(
              projects.error == null ? Icons.arrow_drop_down : Icons.error,
            ),
            hint: const Text('No project'),
            items: [
              const DropdownMenuItem(value: null, child: Text('No project')),
              for (final k in projects.known)
                DropdownMenuItem(
                  value: k,
                  child: Text(p.basenameWithoutExtension(k)),
                ),
              const DropdownMenuItem(
                value: _add,
                child: Text('Add project...'),
              ),
            ],
            onChanged: (v) async {
              if (v != _add) return projects.select(v);
              final path = await addProject(context);
              if (path != null) await projects.select(path);
            },
          ),
        );
      },
    );
  }
}

class _DownloadsButton extends StatelessWidget {
  const _DownloadsButton();

  @override
  Widget build(BuildContext context) {
    final downloads = AppScope.of(context).downloads;
    return ListenableBuilder(
      listenable: downloads,
      builder: (context, _) {
        final active = downloads.jobs.where((j) => j.active).length;
        final failed = downloads.jobs.any((j) => j.state == JobState.failed);
        return IconButton(
          tooltip: 'Downloads and vault',
          onPressed: () => showDownloadsDialog(context),
          icon: Badge(
            isLabelVisible: active > 0 || failed,
            backgroundColor: failed && active == 0
                ? Theme.of(context).colorScheme.error
                : null,
            label: Text(active > 0 ? '$active' : '!'),
            child: const Icon(Icons.download_outlined),
          ),
        );
      },
    );
  }
}

/// Queues every shown asset that is missing from the vault, incomplete or
/// outdated there, after a confirmation.
class _DownloadAllButton extends StatelessWidget {
  const _DownloadAllButton();

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    return ListenableBuilder(
      listenable: Listenable.merge([state.browse, state.downloads]),
      builder: (context, _) => IconButton(
        tooltip: 'Download all shown',
        icon: const Icon(Icons.cloud_download_outlined),
        onPressed:
            state.browse.results.any(
              (a) => state.downloads.planFor(a).isNotEmpty,
            )
            ? () => _downloadAll(context)
            : null,
      ),
    );
  }

  static Future<void> _downloadAll(BuildContext context) async {
    final state = AppScope.of(context);
    final downloads = state.downloads;
    final picked = await showDownloadAllDialog(
      context,
      downloads.plan(state.browse.results),
    );
    if (picked != null) downloads.downloadAll(picked);
  }
}
