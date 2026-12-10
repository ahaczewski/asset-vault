import 'package:asset_vault/epic/epic.dart';
import 'package:asset_vault/vault/vault.dart';
import 'package:material_ui/material_ui.dart';

import '../app/app_state.dart';
import '../app/asset.dart';
import '../app/browser.dart';
import '../app/downloads.dart';
import '../app/query.dart';
import 'install_flow.dart';

/// Download, vault and install actions for one asset, in the detail panel:
/// engine version, account and platform choice, the vault state of the
/// chosen build, and installing into projects or engines.
class AssetActions extends StatefulWidget {
  const AssetActions(this.asset, {super.key});

  final Asset asset;

  @override
  State<AssetActions> createState() => _AssetActionsState();
}

class _AssetActionsState extends State<AssetActions> {
  String? _engine;
  String? _account;
  String? _platform;

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    return ListenableBuilder(
      listenable: Listenable.merge([state.downloads, state.projects]),
      builder: (context, _) => _build(context, state),
    );
  }

  Widget _build(BuildContext context, AppState state) {
    final asset = widget.asset;
    final downloads = state.downloads;
    final names = {for (final a in state.library.accounts) a.id: a.name};
    final owners = asset.owners.toList();
    final inVault = owners.where(
      (o) => asset.item.projectVersions.any(
        (v) => downloads.entries[v.artifactId]?.accountId == o,
      ),
    );
    final account = owners.contains(_account)
        ? _account!
        : inVault.firstOrNull ?? owners.first;
    final item = asset.byAccount[account]!;
    final versions = engineVersionsOf(item);
    if (versions.isEmpty) return const Text('Nothing to download.');
    final project = state.projects.current;
    final projectEngine = project?.engineVersion;
    final engine = _engine ?? projectEngine ?? versions.last;
    final engines = {...versions, engine}.toList()..sort(compareEngineVersions);
    final choice = pickArtifact(item, engine);
    final targets = choice?.version.targetPlatforms ?? const <String>[];
    final platform = targets.contains(_platform)
        ? _platform!
        : choice == null
        ? hostPlatform
        : pickPlatform(choice.version);
    final muted = TextStyle(color: Theme.of(context).colorScheme.outline);

    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 12,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              _Choice(
                key: const Key('engine'),
                tooltip: 'Engine version',
                value: engine,
                options: engines,
                label: engineLabel,
                onChanged: (v) => setState(() => _engine = v),
              ),
              if (owners.length > 1)
                _Choice(
                  key: const Key('account'),
                  tooltip: 'Download with account',
                  value: account,
                  options: owners,
                  label: (o) => names[o] ?? o,
                  onChanged: (v) => setState(() => _account = v),
                ),
              if (targets.length > 1)
                _Choice(
                  key: const Key('platform'),
                  tooltip: 'Platform',
                  value: platform,
                  options: targets,
                  label: (v) => v,
                  onChanged: (v) => setState(() => _platform = v),
                ),
            ],
          ),
          if (choice == null)
            Text(
              asset.codePlugin
                  ? 'No build for ${engineLabel(engine)}: code plugins need '
                        'their exact engine version.'
                  : 'No build for ${engineLabel(engine)} or older.',
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            )
          else if (!choice.exact)
            Text(
              'No ${engineLabel(engine)} build; uses the '
              '${engineLabel(choice.engineVersion)} one, which usually works '
              'in newer engines.',
              style: muted,
            ),
          const SizedBox(height: 8),
          if (choice != null)
            _VaultRow(
              asset: asset,
              account: account,
              version: choice.version,
              platform: platform,
            ),
          if (choice != null) ...[
            const SizedBox(height: 8),
            _InstallRow(
              asset: asset,
              account: account,
              version: choice.version,
              platform: platform,
            ),
          ],
        ],
      ),
    );
  }
}

/// The vault state of one build: Download, progress with Cancel, In vault
/// with Reveal and Delete, or Update; Discard for a partial update.
class _VaultRow extends StatelessWidget {
  const _VaultRow({
    required this.asset,
    required this.account,
    required this.version,
    required this.platform,
  });

  final Asset asset;
  final String account;
  final ProjectVersion version;
  final String platform;

  @override
  Widget build(BuildContext context) {
    final downloads = AppScope.of(context).downloads;
    final id = version.artifactId;
    final job = downloads.jobFor(id);
    if (job != null && job.active) return JobProgress(job);
    final entry = downloads.entries[id];
    final item = asset.byAccount[account]!;
    final colors = Theme.of(context).colorScheme;
    void download() {
      try {
        downloads.download(asset, account, version, platform);
      } on StateError catch (e) {
        tell(context, e.message, error: true);
      }
    }

    final failed = job?.state == JobState.failed ? job!.error : null;
    final otherPlatform =
        entry != null &&
        entry.complete &&
        entry.platform != null &&
        entry.platform != platform;
    final Widget primary;
    String? note;
    if (entry != null && entry.complete && !otherPlatform) {
      final update = updateAvailable(entry, item);
      note =
          'In vault: build ${entry.buildVersion ?? '?'}'
          '${entry.size == null ? '' : ', ${formatBytes(entry.size!)}'}'
          '${update ? '. Library has ${version.buildVersions[platform] ?? version.buildVersions.values.first}.' : ''}';
      primary = update
          ? FilledButton.icon(
              onPressed: download,
              icon: const Icon(Icons.upgrade),
              label: const Text('Update'),
            )
          : const Chip(
              avatar: Icon(Icons.inventory_2_outlined, size: 18),
              label: Text('In vault'),
            );
    } else {
      if (otherPlatform) {
        note =
            'The vault has the ${entry.platform} build; downloading '
            'replaces it.';
      }
      primary = FilledButton.icon(
        onPressed: download,
        icon: const Icon(Icons.download),
        label: Text(
          failed != null
              ? 'Retry'
              : entry != null && !entry.complete
              ? 'Resume download'
              : 'Download',
        ),
      );
    }
    if (entry != null && entry.partialUpdate) {
      note = '${note == null ? '' : '$note '}Update partly downloaded.';
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            primary,
            if (entry != null)
              IconButton(
                tooltip: 'Reveal in file manager',
                icon: const Icon(Icons.folder_open),
                onPressed: () => revealInFileManager(entry.dir),
              ),
            if (entry != null)
              IconButton(
                tooltip: 'Delete from vault',
                icon: const Icon(Icons.delete_outline),
                onPressed: () => deleteFromVault(context, entry),
              ),
            if (entry != null && entry.partialUpdate)
              IconButton(
                tooltip: 'Discard partial update',
                icon: const Icon(Icons.delete_sweep_outlined),
                onPressed: downloads.isBusy(entry.artifactId)
                    ? null
                    : () => discardPartialUpdate(context, entry),
              ),
          ],
        ),
        if (note != null) Text(note, style: TextStyle(color: colors.outline)),
        if (failed != null) Text(failed, style: TextStyle(color: colors.error)),
      ],
    );
  }
}

/// Asks, then deletes [entry] from the vault.
Future<void> deleteFromVault(BuildContext context, VaultEntry entry) async {
  final downloads = AppScope.of(context).downloads;
  final ok = await confirm(
    context,
    'Delete ${entry.title} from the vault?',
    'This deletes ${entry.dir}'
        '${entry.size == null ? '' : ' (${formatBytes(entry.size!)})'}.\n\n'
        'Copies installed in projects or engines are not touched.',
    ok: 'Delete',
  );
  if (!ok) return;
  try {
    await downloads.delete(entry.artifactId);
  } on Object catch (e) {
    if (context.mounted) tell(context, describeError(e), error: true);
  }
}

/// Asks, then deletes the partly downloaded update of [entry], keeping the
/// build in the vault.
Future<void> discardPartialUpdate(
  BuildContext context,
  VaultEntry entry,
) async {
  final downloads = AppScope.of(context).downloads;
  final ok = await confirm(
    context,
    'Discard the partial update of ${entry.title}?',
    'This deletes the partly downloaded update in ${entry.dir}. The current '
        'build${entry.buildVersion == null ? '' : ' ${entry.buildVersion}'} '
        'stays in the vault and can still be installed.\n\n'
        'Downloading the update again starts it over.',
    ok: 'Discard',
  );
  if (!ok) return;
  try {
    await downloads.discardUpdate(entry.artifactId);
  } on Object catch (e) {
    if (context.mounted) tell(context, describeError(e), error: true);
  }
}

/// Install buttons by kind: into the current or another project, into an
/// engine, or as a new project.
class _InstallRow extends StatelessWidget {
  const _InstallRow({
    required this.asset,
    required this.account,
    required this.version,
    required this.platform,
  });

  final Asset asset;
  final String account;
  final ProjectVersion version;
  final String platform;

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final projects = state.projects;
    final current = projects.current;
    final colors = Theme.of(context).colorScheme;
    // Some legacy items have no telling category; their build does.
    final kind = asset.kind != AssetKind.other
        ? asset.kind
        : switch (state.downloads.entries[version.artifactId]?.kind) {
            ContentKind.plugin => AssetKind.plugin,
            ContentKind.assetPack => AssetKind.assetPack,
            ContentKind.completeProject => AssetKind.completeProject,
            _ => AssetKind.other,
          };
    switch (kind) {
      case AssetKind.completeProject:
        return OutlinedButton.icon(
          onPressed: () =>
              createProjectFlow(context, asset, account, version, platform),
          icon: const Icon(Icons.create_new_folder_outlined),
          label: const Text('Create project...'),
        );
      case AssetKind.other:
        return const SizedBox.shrink();
      case AssetKind.plugin || AssetKind.assetPack:
    }
    void install(String uproject) =>
        installToProject(context, asset, account, uproject, platform: platform);
    final installed = projects.installed[asset.key];
    final update = projects.flagsOf(asset.key) & AssetFlag.update != 0;
    final others = [
      for (final k in projects.known)
        if (k != current?.path) k,
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            if (current != null)
              Tooltip(
                message:
                    'Downloads the build for ${current.engineVersion == null ? 'its engine' : engineLabel(current.engineVersion!)} '
                    'if needed, then installs',
                child: FilledButton.tonalIcon(
                  key: const Key('install-current'),
                  onPressed: projects.isInstalling(current.path)
                      ? null
                      : () => install(current.path),
                  icon: const Icon(Icons.add_box_outlined),
                  label: Text(
                    installed != null && update
                        ? 'Update in ${current.name}'
                        : installed != null
                        ? 'Reinstall in ${current.name}'
                        : 'Install to ${current.name}',
                  ),
                ),
              ),
            MenuAnchor(
              menuChildren: [
                for (final k in others)
                  MenuItemButton(
                    onPressed: projects.isInstalling(k)
                        ? null
                        : () => install(k),
                    child: Text(k),
                  ),
                MenuItemButton(
                  leadingIcon: const Icon(Icons.add),
                  onPressed: () async {
                    final path = await addProject(context);
                    if (path != null && context.mounted) install(path);
                  },
                  child: const Text('Add project...'),
                ),
              ],
              builder: (context, menu, _) => OutlinedButton.icon(
                onPressed: () => menu.isOpen ? menu.close() : menu.open(),
                icon: const Icon(Icons.folder_special_outlined),
                label: Text(
                  current == null
                      ? 'Install to project...'
                      : 'Other project...',
                ),
              ),
            ),
            if (kind == AssetKind.plugin)
              OutlinedButton.icon(
                onPressed: () =>
                    installToEngine(context, asset, account, version, platform),
                icon: const Icon(Icons.memory),
                label: const Text('Install to engine...'),
              ),
          ],
        ),
        if (installed != null && current != null)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              'Installed in ${current.name}: build '
              '${installed.buildVersion ?? '?'}'
              '${update ? ' - update available' : ''}',
              style: TextStyle(
                color: update ? colors.tertiary : colors.outline,
              ),
            ),
          ),
      ],
    );
  }
}

/// Progress bar, numbers and Cancel for a queued or running [job].
class JobProgress extends StatelessWidget {
  const JobProgress(this.job, {super.key});

  final DownloadJob job;

  @override
  Widget build(BuildContext context) {
    final downloads = AppScope.of(context).downloads;
    return ListenableBuilder(
      listenable: job,
      builder: (context, _) {
        final muted = TextStyle(color: Theme.of(context).colorScheme.outline);
        final String status;
        if (job.cancelRequested) {
          status = 'Cancelling...';
        } else if (job.state == JobState.queued) {
          status = 'Queued';
        } else if (job.bytesTotal == 0) {
          status = 'Starting...';
        } else {
          final pct = (job.fraction! * 100).floor();
          status =
              '$pct% - ${formatBytes(job.bytesDone)} of '
              '${formatBytes(job.bytesTotal)}'
              '${job.currentFile == null ? ' - checking files' : ' - ${formatBytes(job.speed.round())}/s'}';
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: LinearProgressIndicator(
                    value: job.state == JobState.running ? job.fraction : null,
                  ),
                ),
                IconButton(
                  tooltip: 'Cancel download',
                  icon: const Icon(Icons.close),
                  onPressed: job.cancelRequested
                      ? null
                      : () => downloads.cancel(job),
                ),
              ],
            ),
            Text(status),
            if (job.currentFile != null)
              Text(
                job.currentFile!,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: muted,
              ),
          ],
        );
      },
    );
  }
}

class _Choice extends StatelessWidget {
  const _Choice({
    super.key,
    required this.tooltip,
    required this.value,
    required this.options,
    required this.label,
    required this.onChanged,
  });

  final String tooltip;
  final String value;
  final List<String> options;
  final String Function(String) label;
  final void Function(String) onChanged;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: tooltip,
    // Shifts the focus padding outside the panel's left edge so the text stays aligned.
    child: Transform.translate(
      offset: const Offset(-8, 0),
      child: DropdownButton<String>(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        borderRadius: BorderRadius.circular(8),
        menuMaxHeight: 420,
        value: value,
        items: [
          for (final o in options)
            DropdownMenuItem(value: o, child: Text(label(o))),
        ],
        onChanged: (v) => onChanged(v!),
      ),
    ),
  );
}

/// `1.5 GB`, `320 MB`, `12 KB`.
String formatBytes(int n) {
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  var v = n.toDouble();
  var i = 0;
  while (v >= 1000 && i < units.length - 1) {
    v /= 1000;
    i++;
  }
  return '${v.toStringAsFixed(v < 10 && i > 0 ? 1 : 0)} ${units[i]}';
}
