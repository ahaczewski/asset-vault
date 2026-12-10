import 'package:asset_vault/vault/vault.dart' show compareEngineVersions;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_widget_from_html_core/flutter_widget_from_html_core.dart';

import '../app/app_state.dart';
import '../app/asset.dart';
import '../app/browser.dart';
import '../app/organization.dart';
import 'asset_actions.dart';
import 'thumb.dart';

/// Everything about one asset, plus editing of the user's notes on it.
class DetailPanel extends StatefulWidget {
  const DetailPanel({super.key, required this.asset});

  final Asset asset;

  @override
  State<DetailPanel> createState() => _DetailPanelState();
}

class _DetailPanelState extends State<DetailPanel> {
  late final _note = TextEditingController(
    text: AppScope.of(context).organization[widget.asset.key]?.note ?? '',
  );
  late final _description = htmlToText(widget.asset.item.description ?? '');

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final asset = widget.asset;
    final item = asset.item;
    final text = Theme.of(context).textTheme;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final names = {for (final a in state.library.accounts) a.id: a.name};
    final url = item.url;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(child: SelectableText(item.title, style: text.titleLarge)),
            IconButton(
              tooltip: 'Close (Esc)',
              icon: const Icon(Icons.close),
              onPressed: state.browse.clearSelection,
            ),
          ],
        ),
        if (item.seller != null) Text(item.seller!, style: text.titleSmall),
        if (item.isLegacy)
          const Align(
            alignment: Alignment.centerLeft,
            child: Tooltip(
              message:
                  'Owned on the old Unreal Engine Marketplace and not listed '
                  'in your Fab library.',
              child: Chip(
                avatar: Icon(Icons.history, size: 18),
                label: Text('Legacy Marketplace'),
                visualDensity: VisualDensity.compact,
              ),
            ),
          ),
        const SizedBox(height: 12),
        ClipRRect(
          borderRadius: BorderRadius.circular(8),
          child: AspectRatio(
            aspectRatio: 16 / 9,
            child: ThumbImage(
              url: asset.thumbUrl,
              decodeWidth: (400 * dpr).round(),
              fit: BoxFit.contain,
            ),
          ),
        ),
        const SizedBox(height: 12),
        AssetActions(asset),
        ListenableBuilder(
          listenable: state.organization,
          builder: (context, _) =>
              _NotesEditor(asset: asset, notes: state.organization[asset.key]),
        ),
        const SizedBox(height: 8),
        TextField(
          controller: _note,
          minLines: 2,
          maxLines: 6,
          decoration: const InputDecoration(
            labelText: 'Note',
            border: OutlineInputBorder(),
          ),
          onChanged: (v) =>
              state.organization.update([asset.key], (n) => n.note = v),
        ),
        const SizedBox(height: 16),
        _Field('Kind', [asset.kind.label, ?item.listingType].join(' - ')),
        _Field(
          'Owned by',
          [for (final o in asset.owners) names[o] ?? o].join(', '),
        ),
        if (asset.categories.isNotEmpty)
          _Field('Categories', asset.categories.join(', ')),
        if (url != null)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: () => openInBrowser(url),
              icon: const Icon(Icons.open_in_new, size: 18),
              label: const Text('Open on Fab'),
            ),
          ),
        const SizedBox(height: 8),
        Text('Versions', style: text.titleSmall),
        const SizedBox(height: 4),
        _Versions(asset),
        if (_description.isNotEmpty) ...[
          const SizedBox(height: 16),
          Text('Description', style: text.titleSmall),
          const SizedBox(height: 4),
          SelectionArea(
            child: HtmlWidget(
              widget.asset.item.description ?? '',
              // Seller-written HTML: no embedded media, so the app only ever
              // contacts Epic and Fab hosts on its own.
              customWidgetBuilder: (e) =>
                  const {
                    'img',
                    'iframe',
                    'video',
                    'audio',
                  }.contains(e.localName)
                  ? const SizedBox.shrink()
                  : null,
              onTapUrl: (url) {
                final scheme = Uri.tryParse(url)?.scheme;
                if (scheme == 'https' || scheme == 'http') openInBrowser(url);
                return true;
              },
            ),
          ),
        ],
      ],
    );
  }
}

class _Field extends StatelessWidget {
  const _Field(this.label, this.value);

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 2),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 90,
          child: Text(
            label,
            style: TextStyle(color: Theme.of(context).colorScheme.outline),
          ),
        ),
        Expanded(child: SelectableText(value)),
      ],
    ),
  );
}

class _Versions extends StatelessWidget {
  const _Versions(this.asset);

  final Asset asset;

  @override
  Widget build(BuildContext context) {
    final versions = asset.item.projectVersions;
    if (versions.isEmpty) return const Text('No downloadable versions.');
    final outline = TextStyle(color: Theme.of(context).colorScheme.outline);
    return Table(
      columnWidths: const {
        0: FlexColumnWidth(3),
        1: FlexColumnWidth(3),
        2: IntrinsicColumnWidth(),
      },
      children: [
        TableRow(
          children: [
            Text('Artifact', style: outline),
            Text('Engines', style: outline),
            Text('Platforms', style: outline),
          ],
        ),
        for (final v in versions)
          TableRow(
            children: [
              Padding(
                padding: const EdgeInsets.only(right: 8, top: 2),
                child: SelectableText(
                  v.isLegacy && !asset.item.isLegacy
                      ? '${v.artifactId} (legacy)'
                      : v.artifactId,
                ),
              ),
              Padding(
                padding: const EdgeInsets.only(right: 8, top: 2),
                child: Text(
                  (v.engineVersions.toList()..sort(compareEngineVersions))
                      .map((e) => e.replaceFirst('UE_', ''))
                      .join(', '),
                ),
              ),
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(v.targetPlatforms.join(', ')),
              ),
            ],
          ),
      ],
    );
  }
}

/// Favorite and hidden toggles plus tag chips for [asset].
class _NotesEditor extends StatelessWidget {
  const _NotesEditor({required this.asset, required this.notes});

  final Asset asset;
  final AssetNotes? notes;

  @override
  Widget build(BuildContext context) {
    final org = AppScope.of(context).organization;
    final keys = [asset.key];
    final favorite = notes?.favorite ?? false;
    final hidden = notes?.hidden ?? false;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            FilterChip(
              avatar: Icon(favorite ? Icons.star : Icons.star_border),
              label: const Text('Favorite'),
              selected: favorite,
              showCheckmark: false,
              onSelected: (v) => org.update(keys, (n) => n.favorite = v),
            ),
            const SizedBox(width: 8),
            FilterChip(
              avatar: Icon(hidden ? Icons.visibility_off : Icons.visibility),
              label: const Text('Hidden'),
              selected: hidden,
              showCheckmark: false,
              onSelected: (v) => org.update(keys, (n) => n.hidden = v),
            ),
          ],
        ),
        const SizedBox(height: 8),
        TagEditor(
          tags: notes?.tags ?? const [],
          onAdd: (t) => org.update(keys, (n) => n.tags.add(t)),
          onRemove: (t) => org.update(keys, (n) => n.tags.remove(t)),
        ),
      ],
    );
  }
}

/// Tag chips with delete buttons and a field to add a tag, suggesting tags
/// already in use.
class TagEditor extends StatelessWidget {
  const TagEditor({
    super.key,
    required this.tags,
    required this.onAdd,
    required this.onRemove,
  });

  final List<String> tags;
  final void Function(String tag) onAdd;
  final void Function(String tag) onRemove;

  @override
  Widget build(BuildContext context) {
    final known = AppScope.of(context).organization.tagCounts().keys.toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (tags.isNotEmpty)
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final t in tags)
                InputChip(label: Text(t), onDeleted: () => onRemove(t)),
            ],
          ),
        const SizedBox(height: 8),
        Autocomplete<String>(
          optionsBuilder: (v) {
            final q = v.text.trim().toLowerCase();
            if (q.isEmpty) return const [];
            return known.where(
              (t) => t.toLowerCase().contains(q) && !tags.contains(t),
            );
          },
          onSelected: onAdd,
          fieldViewBuilder: (context, controller, focus, _) => TextField(
            controller: controller,
            focusNode: focus,
            decoration: const InputDecoration(
              isDense: true,
              labelText: 'Add tag',
              border: OutlineInputBorder(),
            ),
            onSubmitted: (v) {
              if (v.trim().isNotEmpty) onAdd(v.trim());
              controller.clear();
              focus.requestFocus();
            },
          ),
        ),
      ],
    );
  }
}

/// Bulk edits for several selected assets.
class BulkPanel extends StatelessWidget {
  const BulkPanel({super.key});

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final org = state.organization;
    return ListenableBuilder(
      listenable: Listenable.merge([state.browse, org]),
      builder: (context, _) {
        final keys = state.browse.selected.toList();
        void set(void Function(AssetNotes n) f) => org.update(keys, f);
        final tags = {for (final k in keys) ...?org[k]?.tags}.toList()..sort();
        return ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    '${keys.length} selected',
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                ),
                IconButton(
                  tooltip: 'Clear selection (Esc)',
                  icon: const Icon(Icons.close),
                  onPressed: state.browse.clearSelection,
                ),
              ],
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton.icon(
                  onPressed: () => set((n) => n.favorite = true),
                  icon: const Icon(Icons.star),
                  label: const Text('Favorite'),
                ),
                OutlinedButton.icon(
                  onPressed: () => set((n) => n.favorite = false),
                  icon: const Icon(Icons.star_border),
                  label: const Text('Unfavorite'),
                ),
                OutlinedButton.icon(
                  onPressed: () => set((n) => n.hidden = true),
                  icon: const Icon(Icons.visibility_off),
                  label: const Text('Hide'),
                ),
                OutlinedButton.icon(
                  onPressed: () => set((n) => n.hidden = false),
                  icon: const Icon(Icons.visibility),
                  label: const Text('Unhide'),
                ),
              ],
            ),
            const SizedBox(height: 16),
            Text(
              'Tags (removing a chip removes it from all selected)',
              style: Theme.of(context).textTheme.titleSmall,
            ),
            const SizedBox(height: 8),
            TagEditor(
              tags: tags,
              onAdd: (t) => set((n) => n.tags.add(t)),
              onRemove: (t) => set((n) => n.tags.remove(t)),
            ),
          ],
        );
      },
    );
  }
}
