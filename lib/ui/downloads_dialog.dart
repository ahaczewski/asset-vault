import 'package:asset_vault/vault/vault.dart';
import 'package:material_ui/material_ui.dart';

import '../app/app_state.dart';
import '../app/browser.dart';
import '../app/downloads.dart';
import 'asset_actions.dart';
import 'install_flow.dart';

/// Downloads of this run and everything in the vault, in two tabs.
Future<void> showDownloadsDialog(BuildContext context, {int tab = 0}) =>
    showDialog(
      context: context,
      builder: (context) => Dialog(
        child: SizedBox(
          width: 760,
          height: 600,
          child: DefaultTabController(
            length: 2,
            initialIndex: tab,
            child: Column(
              children: [
                Row(
                  children: [
                    const Expanded(
                      child: TabBar(
                        tabs: [
                          Tab(text: 'Downloads'),
                          Tab(text: 'Vault'),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: 'Close',
                      icon: const Icon(Icons.close),
                      onPressed: () => Navigator.pop(context),
                    ),
                  ],
                ),
                const Expanded(
                  child: TabBarView(children: [_JobList(), _VaultList()]),
                ),
              ],
            ),
          ),
        ),
      ),
    );

class _JobList extends StatelessWidget {
  const _JobList();

  @override
  Widget build(BuildContext context) {
    final downloads = AppScope.of(context).downloads;
    return ListenableBuilder(
      listenable: downloads,
      builder: (context, _) {
        final jobs = downloads.jobs.reversed.toList();
        return Column(
          children: [
            Expanded(
              child: jobs.isEmpty
                  ? const Center(child: Text('No downloads yet.'))
                  : ListView.separated(
                      padding: const EdgeInsets.all(16),
                      itemCount: jobs.length,
                      separatorBuilder: (_, _) => const Divider(),
                      itemBuilder: (context, i) => _JobTile(jobs[i]),
                    ),
            ),
            if (jobs.isNotEmpty)
              Padding(
                padding: const EdgeInsets.all(8),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    if (jobs.any((j) => j.active))
                      TextButton(
                        onPressed: downloads.cancelAll,
                        child: const Text('Cancel all'),
                      ),
                    if (jobs.any((j) => !j.active))
                      TextButton(
                        onPressed: downloads.clearFinished,
                        child: const Text('Clear finished'),
                      ),
                  ],
                ),
              ),
          ],
        );
      },
    );
  }
}

class _JobTile extends StatelessWidget {
  const _JobTile(this.job);

  final DownloadJob job;

  @override
  Widget build(BuildContext context) {
    final downloads = AppScope.of(context).downloads;
    final colors = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '${job.title}  (${job.artifactId}, ${job.platform})',
          style: Theme.of(context).textTheme.titleSmall,
        ),
        if (job.active)
          JobProgress(job)
        else
          Row(
            children: [
              Expanded(
                child: Text(
                  switch (job.state) {
                    JobState.done => 'Done - ${formatBytes(job.bytesTotal)}',
                    JobState.cancelled =>
                      'Cancelled - downloading again resumes',
                    _ => job.error ?? 'Failed',
                  },
                  style: TextStyle(
                    color: job.state == JobState.failed
                        ? colors.error
                        : colors.outline,
                  ),
                ),
              ),
              if (job.state != JobState.done)
                TextButton(
                  onPressed: () {
                    try {
                      downloads.retry(job);
                    } on StateError catch (e) {
                      tell(context, e.message, error: true);
                    }
                  },
                  child: Text(
                    job.state == JobState.cancelled ? 'Resume' : 'Retry',
                  ),
                ),
            ],
          ),
      ],
    );
  }
}

class _VaultList extends StatefulWidget {
  const _VaultList();

  @override
  State<_VaultList> createState() => _VaultListState();
}

class _VaultListState extends State<_VaultList> {
  bool _orphansOnly = false;

  @override
  Widget build(BuildContext context) {
    final downloads = AppScope.of(context).downloads;
    return ListenableBuilder(
      listenable: downloads,
      builder: (context, _) {
        final orphans = {for (final e in downloads.orphans) e.artifactId};
        final shown =
            (_orphansOnly ? downloads.orphans : downloads.entries.values)
                .toList()
              ..sort(
                (a, b) =>
                    a.title.toLowerCase().compareTo(b.title.toLowerCase()),
              );
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      downloads.root,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  FilterChip(
                    label: Text('Not in library (${orphans.length})'),
                    selected: _orphansOnly,
                    onSelected: (v) => setState(() => _orphansOnly = v),
                  ),
                  IconButton(
                    tooltip: 'Rescan',
                    icon: const Icon(Icons.refresh),
                    onPressed: downloads.refresh,
                  ),
                ],
              ),
            ),
            if (downloads.error != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                child: Text(
                  downloads.error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            Expanded(
              child: !downloads.loaded
                  ? const Center(child: CircularProgressIndicator())
                  : shown.isEmpty
                  ? const Center(child: Text('Nothing here.'))
                  : ListView.builder(
                      padding: const EdgeInsets.all(8),
                      itemCount: shown.length,
                      itemBuilder: (context, i) => _EntryTile(
                        key: ValueKey(shown[i].dir),
                        shown[i],
                        orphan: orphans.contains(shown[i].artifactId),
                      ),
                    ),
            ),
          ],
        );
      },
    );
  }
}

class _EntryTile extends StatefulWidget {
  const _EntryTile(this.entry, {super.key, required this.orphan});

  final VaultEntry entry;
  final bool orphan;

  @override
  State<_EntryTile> createState() => _EntryTileState();
}

class _EntryTileState extends State<_EntryTile> {
  // Foreign entries carry no size; count once per tile, not per rebuild.
  late final _counted = widget.entry.size != null
      ? null
      : AppScope.of(context).downloads.diskSize(widget.entry);

  @override
  Widget build(BuildContext context) {
    final downloads = AppScope.of(context).downloads;
    final entry = widget.entry;
    final orphan = widget.orphan;
    final known = entry.size;
    final details = [
      entry.artifactId,
      ?entry.kind?.name,
      ?entry.platform,
      if (!entry.complete) 'incomplete',
      if (entry.partialUpdate && !downloads.isBusy(entry.artifactId))
        'update partly downloaded',
      if (orphan) 'not in library',
    ].join(' - ');
    return ListTile(
      title: Text(entry.title),
      subtitle: Text(details),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (known != null)
            Text(formatBytes(known))
          else
            FutureBuilder(
              future: _counted,
              builder: (context, s) =>
                  Text(s.hasData ? formatBytes(s.data!) : '...'),
            ),
          IconButton(
            tooltip: 'Reveal in file manager',
            icon: const Icon(Icons.folder_open),
            onPressed: () => revealInFileManager(entry.dir),
          ),
          IconButton(
            tooltip: 'Delete from vault',
            icon: const Icon(Icons.delete_outline),
            onPressed: downloads.isBusy(entry.artifactId)
                ? null
                : () => deleteFromVault(context, entry),
          ),
          if (entry.partialUpdate)
            IconButton(
              tooltip: 'Discard partial update',
              icon: const Icon(Icons.delete_sweep_outlined),
              onPressed: downloads.isBusy(entry.artifactId)
                  ? null
                  : () => discardPartialUpdate(context, entry),
            ),
        ],
      ),
    );
  }
}
