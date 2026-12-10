import 'package:asset_vault/vault/vault.dart' show compareEngineVersions;
import 'package:material_ui/material_ui.dart';

import '../app/app_state.dart';
import '../app/downloads.dart';
import 'install_flow.dart';

/// Lets the user pick which downloads of [plan] to queue and their engine
/// versions. Returns the picked downloads, or null when cancelled.
Future<List<PlannedDownload>?> showDownloadAllDialog(
  BuildContext context,
  DownloadPlan plan,
) => showDialog(
  context: context,
  builder: (context) => _DownloadAllDialog(plan),
);

class _Row {
  _Row(this.plan);

  final PlannedDownload plan;
  final checked = ValueNotifier(true);

  /// Engine version chosen for this row only; null follows the dialog's.
  final engine = ValueNotifier<String?>(null);

  PlannedDownload resolve(String? all) {
    final e = engine.value ?? all;
    return e == null ? plan : plan.forEngine(e);
  }

  /// A new download that keeps its newest version: [all] is not offered.
  bool lacks(String? all) =>
      all != null &&
      engine.value == null &&
      plan.kind == PlannedKind.download &&
      !plan.engines.contains(all);

  void dispose() {
    checked.dispose();
    engine.dispose();
  }
}

class _DownloadAllDialog extends StatefulWidget {
  const _DownloadAllDialog(this.plan);

  final DownloadPlan plan;

  @override
  State<_DownloadAllDialog> createState() => _DownloadAllDialogState();
}

class _DownloadAllDialogState extends State<_DownloadAllDialog> {
  late final _rows = [for (final d in widget.plan.downloads) _Row(d)];
  late final _count = ValueNotifier(_rows.length);

  /// Engine version for every new download; null is each one's newest.
  final _all = ValueNotifier<String?>(null);
  late final _engines = {for (final r in _rows) ...r.plan.engines}.toList()
    ..sort((a, b) => compareEngineVersions(b, a));

  @override
  void dispose() {
    for (final r in _rows) {
      r.dispose();
    }
    _count.dispose();
    _all.dispose();
    super.dispose();
  }

  void _checkAll(bool Function(_Row) v) {
    for (final r in _rows) {
      _check(r, v(r));
    }
  }

  void _check(_Row r, bool v) {
    if (r.checked.value == v) return;
    r.checked.value = v;
    _count.value += v ? 1 : -1;
  }

  @override
  Widget build(BuildContext context) {
    final downloads = AppScope.of(context).downloads;
    final skipped = widget.plan.skipped;
    final muted = TextStyle(color: Theme.of(context).colorScheme.outline);
    return Dialog(
      child: SizedBox(
        width: 760,
        height: 640,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Download all shown assets',
                style: Theme.of(context).textTheme.titleLarge,
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  ValueListenableBuilder(
                    valueListenable: _all,
                    builder: (context, all, _) => DropdownButton<String?>(
                      key: const Key('engine-all'),
                      value: all,
                      menuMaxHeight: 420,
                      items: [
                        const DropdownMenuItem(
                          value: null,
                          child: Text('Engine version: Newest'),
                        ),
                        for (final e in _engines)
                          DropdownMenuItem(
                            value: e,
                            child: Text('Engine version: ${engineLabel(e)}'),
                          ),
                      ],
                      onChanged: (v) => _all.value = v,
                    ),
                  ),
                  TextButton(
                    onPressed: () => _checkAll((_) => true),
                    child: const Text('Select all'),
                  ),
                  TextButton(
                    onPressed: () => _checkAll((_) => false),
                    child: const Text('Select none'),
                  ),
                  TextButton(
                    onPressed: () => _checkAll((r) => !r.checked.value),
                    child: const Text('Invert selection'),
                  ),
                ],
              ),
              Expanded(
                child: ListView.builder(
                  itemCount: _rows.length,
                  itemExtent: 48,
                  itemBuilder: (context, i) => _RowTile(_rows[i], _all, _check),
                ),
              ),
              const SizedBox(height: 8),
              if (skipped > 0)
                Text(
                  '$skipped shown asset${skipped == 1 ? '' : 's'} skipped: '
                  'already current in the vault, already downloading, or '
                  'nothing to download.',
                  style: muted,
                ),
              Text(
                'Sizes are unknown until each download starts: check that '
                'the vault drive has enough free space (${downloads.root}).',
                style: muted,
              ),
              Text(
                '${downloads.parallel} run at a time. Downloads and vault in '
                'the toolbar shows them and can cancel all.',
                style: muted,
              ),
              const SizedBox(height: 8),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('Cancel'),
                  ),
                  const SizedBox(width: 8),
                  ValueListenableBuilder(
                    valueListenable: _count,
                    builder: (context, n, _) => FilledButton(
                      onPressed: n == 0
                          ? null
                          : () => Navigator.pop(context, [
                              for (final r in _rows)
                                if (r.checked.value) r.resolve(_all.value),
                            ]),
                      child: Text('Queue $n download${n == 1 ? '' : 's'}'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _RowTile extends StatelessWidget {
  const _RowTile(this.row, this.all, this.check);

  final _Row row;
  final ValueNotifier<String?> all;
  final void Function(_Row, bool) check;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([row.checked, row.engine, all]),
    builder: (context, _) {
      final d = row.resolve(all.value);
      final lacks = row.lacks(all.value);
      return Row(
        children: [
          Checkbox(value: row.checked.value, onChanged: (v) => check(row, v!)),
          Expanded(
            child: Text(
              d.asset.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          SizedBox(width: 90, child: Text(d.kind.label)),
          SizedBox(
            width: 150,
            child: d.engines.isEmpty
                ? Text(d.engine.isEmpty ? '-' : engineLabel(d.engine))
                : DropdownButton<String>(
                    value: d.engine,
                    isExpanded: true,
                    underline: const SizedBox.shrink(),
                    items: [
                      for (final e in d.engines.reversed)
                        DropdownMenuItem(value: e, child: Text(engineLabel(e))),
                    ],
                    onChanged: (v) => row.engine.value = v,
                  ),
          ),
          SizedBox(
            width: 32,
            child: lacks
                ? Tooltip(
                    message:
                        'No ${engineLabel(all.value!)} build; keeps '
                        'its newest version',
                    child: Icon(
                      Icons.warning_amber,
                      color: Theme.of(context).colorScheme.tertiary,
                    ),
                  )
                : null,
          ),
        ],
      );
    },
  );
}
