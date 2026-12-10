import 'dart:io';

import 'package:asset_vault/epic/epic.dart';
import 'package:asset_vault/vault/vault.dart';
import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../app/app_state.dart';
import '../app/asset.dart';
import '../app/browser.dart';
import '../app/downloads.dart';

// The flows outlive the widget that started them (the detail panel may
// close), so they show dialogs and snackbars through the navigator overlay.
BuildContext _root(BuildContext context) =>
    Navigator.of(context).overlay!.context;

/// Shows [message] in a snackbar, with a Reveal action for [path].
void tell(
  BuildContext context,
  String message, {
  String? path,
  bool error = false,
}) {
  final colors = Theme.of(context).colorScheme;
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(
      content: Text(
        message,
        style: error ? TextStyle(color: colors.onErrorContainer) : null,
      ),
      backgroundColor: error ? colors.errorContainer : null,
      duration: Duration(seconds: error ? 10 : 6),
      // An action would otherwise keep the snackbar up until dismissed.
      persist: false,
      action: path == null
          ? null
          : SnackBarAction(
              label: 'Reveal',
              onPressed: () => revealInFileManager(path),
            ),
    ),
  );
}

/// Asks for a yes/no; [ok] labels the confirming button.
Future<bool> confirm(
  BuildContext context,
  String title,
  String body, {
  required String ok,
}) async =>
    await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: SingleChildScrollView(child: Text(body)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(ok),
          ),
        ],
      ),
    ) ??
    false;

/// Lets the user pick a `.uproject`, adds it to the known projects and
/// returns its path; null when cancelled or unreadable.
Future<String?> addProject(BuildContext context) async {
  final ctx = _root(context);
  final projects = AppScope.of(ctx).projects;
  final file = await openFile(
    acceptedTypeGroups: const [
      XTypeGroup(label: 'Unreal project', extensions: ['uproject']),
    ],
    confirmButtonText: 'Add project',
  );
  if (file == null) return null;
  try {
    return await projects.add(file.path);
  } on Object catch (e) {
    if (ctx.mounted) {
      tell(ctx, 'Not an Unreal project: ${describeError(e)}', error: true);
    }
    return null;
  }
}

/// Asks which engine version to use; [versions] are offered.
Future<String?> askEngine(
  BuildContext context,
  String why,
  List<String> versions,
) => showDialog<String>(
  context: context,
  builder: (context) => SimpleDialog(
    title: Text(why),
    children: [
      for (final v in versions.reversed)
        SimpleDialogOption(
          onPressed: () => Navigator.pop(context, v),
          child: Text(engineLabel(v)),
        ),
    ],
  ),
);

String engineLabel(String v) => v.replaceFirst('UE_', 'UE ');

/// The complete vault entry of [version] to install from, downloading it
/// when missing. A complete entry of another build or platform is replaced
/// only when the user chooses to: Epic serves only the newest build, so the
/// old one cannot be fetched again. Null when the user cancels or the
/// download fails or is cancelled (reported).
Future<VaultEntry?> _ensure(
  BuildContext ctx,
  Asset asset,
  String account,
  ProjectVersion version,
  String platform,
) async {
  final downloads = AppScope.of(ctx).downloads;
  final e = downloads.entries[version.artifactId];
  var replace = false;
  if (e != null &&
      e.complete &&
      downloads.jobFor(version.artifactId)?.active != true &&
      !Downloads.isCurrent(e, asset.byAccount[account]!, platform)) {
    final otherPlatform = e.platform != null && e.platform != platform;
    final choice = await showDialog<bool>(
      context: ctx,
      builder: (context) => AlertDialog(
        title: Text('${asset.title}: use the build in the vault?'),
        content: Text(
          otherPlatform
              ? 'The vault has the ${e.platform} build; this install asks '
                    'for $platform. Downloading the $platform build '
                    'replaces it once it is complete.'
              : 'The vault has build ${e.buildVersion ?? '?'}; the library '
                    'lists a newer one. Updating replaces the vault build '
                    'once the new one is complete. Epic serves only the '
                    'newest build, so the old one cannot be downloaded '
                    'again.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Install the build in the vault'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(
              otherPlatform
                  ? 'Download the $platform build first'
                  : 'Update vault first',
            ),
          ),
        ],
      ),
    );
    if (choice == null || !ctx.mounted) return null;
    replace = choice;
  }
  try {
    return await (replace
        ? downloads.download(asset, account, version, platform).result
        : downloads.ensure(asset, account, version, platform));
  } on DownloadCancelled {
    if (ctx.mounted) tell(ctx, 'Download of ${asset.title} cancelled.');
  } on Object catch (e) {
    if (ctx.mounted) {
      tell(ctx, '${asset.title}: ${describeError(e)}', error: true);
    }
  }
  return null;
}

/// Runs [flow] holding the install lock of [dest] (see
/// [Projects.exclusive]); a second flow into [dest] is refused with a
/// message.
Future<void> _locked(
  BuildContext ctx,
  String dest,
  Future<void> Function() flow,
) async {
  try {
    await AppScope.of(ctx).projects.exclusive(dest, flow);
  } on StateError catch (e) {
    if (ctx.mounted) tell(ctx, e.message, error: true);
  }
}

/// The whole "install into a project" path: picks the build for the
/// project's engine (asks when unknown), downloads it to the vault when
/// needed, then installs by kind. [platform] is used when that build lists
/// it. Holds the project's install lock throughout.
Future<void> installToProject(
  BuildContext context,
  Asset asset,
  String account,
  String uproject, {
  String? platform,
}) {
  final ctx = _root(context);
  return _locked(
    ctx,
    uproject,
    () => _installToProject(ctx, asset, account, uproject, platform),
  );
}

Future<void> _installToProject(
  BuildContext ctx,
  Asset asset,
  String account,
  String uproject,
  String? platform,
) async {
  final state = AppScope.of(ctx);
  final item = asset.byAccount[account]!;
  final UProject project;
  try {
    project = await readUProject(uproject);
  } on Object catch (e) {
    if (ctx.mounted) {
      tell(ctx, 'Cannot open the project: ${describeError(e)}', error: true);
    }
    return;
  }
  var engine = project.engineVersion;
  if (engine == null) {
    if (!ctx.mounted) return;
    engine = await askEngine(
      ctx,
      'The engine of ${project.name} was not found. Which version is it?',
      engineVersionsOf(item),
    );
    if (engine == null) return;
  }
  final choice = pickArtifact(item, engine);
  if (choice == null) {
    if (ctx.mounted) {
      tell(
        ctx,
        '${asset.title} has no build for ${engineLabel(engine)}.',
        error: true,
      );
    }
    return;
  }
  final targets = choice.version.targetPlatforms;
  final plat = targets.contains(platform)
      ? platform!
      : pickPlatform(choice.version);
  if (!ctx.mounted) return;
  final entry = await _ensure(ctx, asset, account, choice.version, plat);
  if (entry == null || !ctx.mounted) return;
  try {
    // Entries of other tools carry no kind; the library knows it.
    switch (entry.kind ??
        switch (asset.kind) {
          AssetKind.plugin => ContentKind.plugin,
          AssetKind.assetPack => ContentKind.assetPack,
          _ => null,
        }) {
      case ContentKind.plugin:
        await _plugin(ctx, state, entry, project);
      case ContentKind.assetPack:
        await _pack(ctx, state, entry, project);
      default:
        tell(
          ctx,
          '${asset.title} is not a plugin or asset pack; '
          'use Create project instead.',
          error: true,
        );
    }
  } on Object catch (e) {
    if (ctx.mounted) {
      tell(ctx, 'Install failed: ${describeError(e)}', error: true);
    }
  }
}

Future<void> _plugin(
  BuildContext ctx,
  AppState state,
  VaultEntry entry,
  UProject project,
) async {
  List<String> dirs;
  try {
    dirs = await state.projects.installPlugin(entry.artifactId, project.path);
  } on ForeignPluginException catch (e) {
    if (!ctx.mounted) return;
    final names = e.folders.map(p.basename).join(', ');
    final ok = await confirm(
      ctx,
      'Replace $names?',
      '${project.name} already has plugin folders that Asset Vault did not '
          'install:\n\n${e.folders.join('\n')}\n\n'
          'Replacing deletes them, including any changes made to them.',
      ok: 'Replace',
    );
    if (!ok) return;
    dirs = await state.projects.installPlugin(
      entry.artifactId,
      project.path,
      replaceForeign: true,
    );
  }
  if (ctx.mounted) {
    tell(
      ctx,
      'Installed ${entry.title} into ${project.name}: ${dirs.join(', ')}',
      path: dirs.first,
    );
  }
}

Future<void> _pack(
  BuildContext ctx,
  AppState state,
  VaultEntry entry,
  UProject project,
) async {
  final plan = await state.projects.planPack(entry.artifactId, project.path);
  if (!ctx.mounted) return;
  final content = p.join(project.dir, 'Content');
  if (plan.add.isEmpty && plan.overwrite.isEmpty) {
    tell(
      ctx,
      '${entry.title} is already in ${project.name}: '
      '${plan.unchanged.length} files identical.',
      path: content,
    );
    return;
  }
  final shown = plan.overwrite.take(15).join('\n');
  final more = plan.overwrite.length > 15
      ? '\n... and ${plan.overwrite.length - 15} more'
      : '';
  final ok = await confirm(
    ctx,
    'Install ${entry.title} into ${project.name}?',
    '${plan.add.length} new files\n'
        '${plan.overwrite.length} files would be overwritten\n'
        '${plan.unchanged.length} files identical'
        '${plan.overwrite.isEmpty ? '' : '\n\nOverwritten:\n$shown$more'}',
    ok: plan.overwrite.isEmpty
        ? 'Install'
        : 'Overwrite ${plan.overwrite.length} and install',
  );
  if (!ok) return;
  final done = await state.projects.installPack(
    entry.artifactId,
    project.path,
    overwrite: plan.overwrite.isNotEmpty,
  );
  if (ctx.mounted) {
    tell(
      ctx,
      'Installed ${entry.title}: ${done.add.length + done.overwrite.length} '
      'files copied into ${project.name}/Content.',
      path: content,
    );
  }
}

/// Downloads [choice] if needed and copies the plugin into an engine the
/// user picks (launcher engines, registered source builds or a folder).
Future<void> installToEngine(
  BuildContext context,
  Asset asset,
  String account,
  ProjectVersion version,
  String platform,
) async {
  final ctx = _root(context);
  final state = AppScope.of(ctx);
  final engines = await installedEngines();
  if (!ctx.mounted) return;
  final matching = [
    for (final e in engines)
      if (version.engineVersions.any(
        (v) => normalizeEngineVersion(v) == e.version,
      ))
        e,
  ];
  final root = await showDialog<String>(
    context: ctx,
    builder: (context) => SimpleDialog(
      title: Text('Install ${asset.title} into which engine?'),
      children: [
        for (final e in matching)
          SimpleDialogOption(
            onPressed: () => Navigator.pop(context, e.location),
            child: Text('${engineLabel(e.version)}  ${e.location}'),
          ),
        if (matching.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 8),
            child: Text(
              'No installed engine matches this build '
              '(${version.engineVersions.map(engineLabel).join(', ')}).',
            ),
          ),
        SimpleDialogOption(
          onPressed: () async {
            final nav = Navigator.of(context);
            nav.pop(await getDirectoryPath());
          },
          child: const Text('Choose engine folder...'),
        ),
      ],
    ),
  );
  if (root == null || !ctx.mounted) return;
  await _locked(ctx, root, () async {
    final entry = await _ensure(ctx, asset, account, version, platform);
    if (entry == null || !ctx.mounted) return;
    try {
      final dirs = await state.projects.installToEngine(entry.artifactId, root);
      if (ctx.mounted) {
        tell(
          ctx,
          'Installed ${asset.title}: ${dirs.join(', ')}',
          path: dirs.first,
        );
      }
    } on Object catch (e) {
      if (ctx.mounted) {
        tell(ctx, 'Install failed: ${describeError(e)}', error: true);
      }
    }
  });
}

/// Downloads a complete project if needed and copies it into a folder the
/// user picks: the folder itself when empty, else a new subfolder named
/// after the asset.
Future<void> createProjectFlow(
  BuildContext context,
  Asset asset,
  String account,
  ProjectVersion version,
  String platform,
) async {
  final ctx = _root(context);
  final state = AppScope.of(ctx);
  final picked = await getDirectoryPath(confirmButtonText: 'Create here');
  if (picked == null || !ctx.mounted) return;
  final empty = await Directory(picked).list().isEmpty;
  final name = asset.title.replaceAll(RegExp(r'[^A-Za-z0-9_-]+'), '');
  final target = empty
      ? picked
      : p.join(picked, name.isEmpty ? 'Project' : name);
  if (!ctx.mounted) return;
  await _locked(ctx, target, () async {
    final entry = await _ensure(ctx, asset, account, version, platform);
    if (entry == null || !ctx.mounted) return;
    try {
      final paths = await state.projects.create(entry.artifactId, target);
      if (ctx.mounted) {
        tell(
          ctx,
          'Created ${asset.title} at $target',
          path: paths.isEmpty ? target : paths.first,
        );
      }
    } on Object catch (e) {
      if (ctx.mounted) {
        tell(ctx, 'Create project failed: ${describeError(e)}', error: true);
      }
    }
  });
}
