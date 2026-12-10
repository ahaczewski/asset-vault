import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../app/app_state.dart';
import '../app/browser.dart';
import '../app/library.dart';
import '../app/query.dart';
import 'add_account_dialog.dart';
import 'downloads_dialog.dart';
import 'install_flow.dart';
import 'toolbar.dart' show ProjectPicker;

/// Accounts with sync state, filter groups and tags.
class Sidebar extends StatelessWidget {
  const Sidebar({super.key});

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final browse = state.browse;
    return ListenableBuilder(
      listenable: Listenable.merge([
        state.library,
        browse,
        state.projects,
        state.downloads,
      ]),
      builder: (context, _) {
        final library = state.library;
        final q = browse.query;
        final facets = browse.facets;
        final tags = state.organization.tagCounts();
        final projectEngine = state.projects.current?.engineVersion;
        final errors = [
          ?state.settings?.loadError,
          ?state.downloads.error,
          ?state.organization.loadError,
          ?state.organization.saveError,
        ];
        return ListView(
          padding: const EdgeInsets.symmetric(vertical: 8),
          children: [
            const _Header('Current project'),
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 8),
              child: ProjectPicker(),
            ),
            _Header(
              'Accounts',
              trailing: IconButton(
                tooltip: 'Sync all',
                icon: const Icon(Icons.sync, size: 20),
                onPressed: library.accounts.any((a) => a.syncing)
                    ? null
                    : library.syncAll,
              ),
            ),
            _Item(
              label: 'All accounts',
              count: library.assets.length,
              selected: q.account == null,
              onTap: () => browse.update((q) => q.account = null),
            ),
            for (final a in library.accounts) _AccountItem(a),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: () => showAddAccountDialog(context),
                  icon: const Icon(Icons.person_add, size: 18),
                  label: const Text('Add account'),
                ),
              ),
            ),
            for (final e in errors)
              Padding(
                padding: const EdgeInsets.all(12),
                child: Text(
                  e,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            const Divider(),
            _Item(
              label: 'Favorites',
              icon: Icons.star,
              selected: q.favoritesOnly,
              onTap: () =>
                  browse.update((q) => q.favoritesOnly = !q.favoritesOnly),
            ),
            _Item(
              label: 'Show hidden',
              icon: q.showHidden ? Icons.visibility : Icons.visibility_off,
              selected: q.showHidden,
              onTap: () => browse.update((q) => q.showHidden = !q.showHidden),
            ),
            if (q.hasFilters)
              _Item(
                label: 'Clear filters',
                icon: Icons.filter_alt_off,
                onTap: browse.clearFilters,
              ),
            const _Header('Vault and project'),
            for (final (flag, label, icon) in [
              (AssetFlag.inVault, 'In vault', Icons.inventory_2_outlined),
              (AssetFlag.update, 'Update available', Icons.upgrade),
              if (state.projects.current != null ||
                  q.flags & AssetFlag.installed != 0)
                (
                  AssetFlag.installed,
                  'Installed in ${state.projects.current?.name ?? 'project'}',
                  Icons.check_circle_outline,
                ),
            ])
              _Item(
                label: label,
                icon: icon,
                selected: q.flags & flag != 0,
                onTap: () => browse.update((q) => q.flags ^= flag),
              ),
            _Item(
              label: 'Hide downloaded',
              icon: Icons.download_done,
              selected: q.hideCurrent,
              onTap: () => browse.update((q) => q.hideCurrent = !q.hideCurrent),
            ),
            _Item(
              label: 'Downloads and vault...',
              icon: Icons.download_outlined,
              onTap: () => showDownloadsDialog(context, tab: 1),
            ),
            const _Header('Kind'),
            for (final k in facets.sortedKinds)
              _Item(
                label: k.label,
                count: facets.kinds[k],
                selected: q.kind == k,
                onTap: () =>
                    browse.update((q) => q.kind = q.kind == k ? null : k),
              ),
            if (facets.sources[true] != null || q.legacy != null) ...[
              const _Header('Source'),
              for (final (legacy, label) in [
                (false, 'Fab'),
                (true, 'Legacy only'),
              ])
                _Item(
                  label: label,
                  count: facets.sources[legacy] ?? 0,
                  selected: q.legacy == legacy,
                  onTap: () => browse.update(
                    (q) => q.legacy = q.legacy == legacy ? null : legacy,
                  ),
                ),
            ],
            const _Header('Engine version'),
            if (projectEngine != null)
              _Item(
                label:
                    'Fits ${state.projects.current!.name} '
                    '(${engineLabel(projectEngine)})',
                icon: Icons.link,
                selected: q.engineVersion == projectEngine,
                onTap: () => browse.update(
                  (q) => q.engineVersion = q.engineVersion == projectEngine
                      ? null
                      : projectEngine,
                ),
              ),
            _Picker(
              hint: 'Any engine',
              value: q.engineVersion,
              options: facets.sortedEngineVersions,
              name: (v) => v.replaceFirst('UE_', 'UE '),
              count: (v) => facets.engineVersions[v]!,
              onChanged: (v) => browse.update((q) => q.engineVersion = v),
            ),
            const _Header('Listing type'),
            _Picker(
              hint: 'Any type',
              value: q.listingType,
              options: facets.sortedListingTypes,
              name: (v) => v,
              count: (v) => facets.listingTypes[v]!,
              onChanged: (v) => browse.update((q) => q.listingType = v),
            ),
            const _Header('Category'),
            _Picker(
              hint: 'Any category',
              value: q.category,
              options: facets.sortedCategories,
              name: (v) => v,
              count: (v) => facets.categories[v]!,
              onChanged: (v) => browse.update((q) => q.category = v),
            ),
            const _Header('Tags'),
            if (tags.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                child: Text('No tags yet. Add them in the detail panel.'),
              ),
            for (final MapEntry(key: t, value: n) in tags.entries)
              _Item(
                label: t,
                icon: Icons.label_outline,
                count: n,
                selected: q.tag == t,
                onTap: () =>
                    browse.update((q) => q.tag = q.tag == t ? null : t),
              ),
          ],
        );
      },
    );
  }
}

class _AccountItem extends StatelessWidget {
  const _AccountItem(this.account);

  final AccountState account;

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final browse = state.browse;
    final error = account.error;
    final synced = account.syncedAt;
    return _Item(
      label: account.name,
      count: account.count,
      selected: browse.query.account == account.id,
      onTap: () => browse.update((q) => q.account = account.id),
      tooltip:
          error ??
          (synced == null ? 'Not synced yet' : 'Synced ${_ago(synced)}'),
      status: account.syncing
          ? const SizedBox.square(
              dimension: 14,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : account.needsLogin
          ? IconButton(
              tooltip: 'Log in again',
              icon: const Icon(Icons.login, size: 18),
              color: Theme.of(context).colorScheme.error,
              onPressed: () => showAddAccountDialog(context),
            )
          : account.continuationUrl != null
          ? IconButton(
              tooltip: 'Epic needs you to act on the web: open the page',
              icon: const Icon(Icons.open_in_browser, size: 18),
              color: Theme.of(context).colorScheme.error,
              onPressed: () => openInBrowser(account.continuationUrl!),
            )
          : error != null
          ? Icon(
              Icons.error_outline,
              size: 18,
              color: Theme.of(context).colorScheme.error,
            )
          : null,
      menu: PopupMenuButton<String>(
        tooltip: 'Account actions',
        icon: const Icon(Icons.more_vert, size: 18),
        onSelected: (v) {
          if (v == 'sync') state.library.sync(account.id);
          if (v == 'remove') _confirmRemove(context);
        },
        itemBuilder: (_) => [
          PopupMenuItem(
            value: 'sync',
            enabled: !account.syncing,
            child: const Text('Sync'),
          ),
          const PopupMenuItem(value: 'remove', child: Text('Remove...')),
        ],
      ),
    );
  }

  Future<void> _confirmRemove(BuildContext context) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Remove ${account.name}?'),
        content: const Text(
          'This deletes the stored login and the cached library of this '
          'account from this computer. Your tags and notes are kept.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (ok != true || !context.mounted) return;
    final browse = AppScope.of(context).browse;
    if (browse.query.account == account.id) {
      browse.update((q) => q.account = null);
    }
    await AppScope.of(context).removeAccount(account.id);
  }
}

String _ago(DateTime t) {
  final d = DateTime.now().difference(t);
  if (d.inMinutes < 1) return 'just now';
  if (d.inHours < 1) return '${d.inMinutes} min ago';
  if (d.inDays < 1) return '${d.inHours} h ago';
  return '${d.inDays} days ago';
}

class _Header extends StatelessWidget {
  const _Header(this.title, {this.trailing});

  final String title;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 12, 8, 4),
    child: Row(
      children: [
        Expanded(
          child: Text(
            title.toUpperCase(),
            style: Theme.of(context).textTheme.labelSmall?.copyWith(
              color: Theme.of(context).colorScheme.outline,
              letterSpacing: 1,
            ),
          ),
        ),
        ?trailing,
      ],
    ),
  );
}

class _Item extends StatelessWidget {
  const _Item({
    required this.label,
    required this.onTap,
    this.icon,
    this.count,
    this.selected = false,
    this.status,
    this.menu,
    this.tooltip,
  });

  final String label;
  final VoidCallback onTap;
  final IconData? icon;
  final int? count;
  final bool selected;
  final Widget? status;
  final Widget? menu;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    Widget tile = ListTile(
      dense: true,
      selected: selected,
      selectedTileColor: colors.secondaryContainer,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      contentPadding: const EdgeInsets.only(left: 12, right: 4),
      leading: icon == null ? null : Icon(icon, size: 18),
      minLeadingWidth: 0,
      title: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          ?status,
          if (count != null)
            Padding(
              padding: const EdgeInsets.only(left: 6, right: 8),
              child: Text('$count'),
            ),
          ?menu,
        ],
      ),
      onTap: onTap,
    );
    if (tooltip != null) tile = Tooltip(message: tooltip, child: tile);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: tile,
    );
  }
}

/// A dropdown for one filter with many values; null means any. Typing
/// narrows the list to values containing the text (case-insensitive).
class _Picker extends StatefulWidget {
  const _Picker({
    required this.hint,
    required this.value,
    required this.options,
    required this.name,
    required this.count,
    required this.onChanged,
  });

  final String hint;
  final String? value;
  final List<String> options;
  final String Function(String v) name;
  final int Function(String v) count;
  final void Function(String? v) onChanged;

  @override
  State<_Picker> createState() => _PickerState();
}

class _PickerState extends State<_Picker> {
  final _text = TextEditingController();
  // Esc is seen here before the menu's own shortcut closes the menu.
  late final _focus = FocusNode(
    onKeyEvent: (_, e) {
      if (e is KeyDownEvent && e.logicalKey == LogicalKeyboardKey.escape) {
        _reset();
      }
      return KeyEventResult.ignored;
    },
  );

  @override
  void initState() {
    super.initState();
    _focus.addListener(_onFocus);
  }

  @override
  void didUpdateWidget(_Picker old) {
    super.didUpdateWidget(old);
    if (old.value != widget.value) _reset();
  }

  @override
  void dispose() {
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  // Typed text that selected nothing must not linger in the field.
  void _reset() {
    final v = widget.value;
    _text.text = v != null && widget.options.contains(v) ? widget.name(v) : '';
  }

  void _onFocus() {
    if (!_focus.hasFocus) return _reset();
    // After the tap has placed the caret, so typing replaces the shown value.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_focus.hasFocus) {
        _text.selection = TextSelection(
          baseOffset: 0,
          extentOffset: _text.text.length,
        );
      }
    });
  }

  static final _itemStyle = MenuItemButton.styleFrom(
    padding: const EdgeInsets.symmetric(horizontal: 12),
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
  );
  static Widget _label(String s) =>
      Text(s, maxLines: 1, overflow: TextOverflow.ellipsis);
  static final _noMatch = DropdownMenuEntry<String?>(
    value: null,
    label: '',
    labelWidget: _label('No matches'),
    enabled: false,
    style: _itemStyle,
  );

  List<DropdownMenuEntry<String?>>? _entries;
  (String, List<String>, List<int>)? _entriesKey;

  // DropdownMenu drops its keyboard highlight whenever the entries list
  // changes identity, and the sidebar rebuilds on every download tick.
  List<DropdownMenuEntry<String?>> _menuEntries() {
    final w = widget;
    final key = (w.hint, w.options, [for (final o in w.options) w.count(o)]);
    final old = _entriesKey;
    if (old != null &&
        old.$1 == key.$1 &&
        listEquals(old.$2, key.$2) &&
        listEquals(old.$3, key.$3)) {
      return _entries!;
    }
    _entriesKey = key;
    return _entries = [
      // Empty label: the field shows the hint and typing starts from scratch.
      DropdownMenuEntry(
        value: null,
        label: '',
        labelWidget: _label(w.hint),
        style: _itemStyle,
      ),
      for (final o in w.options)
        DropdownMenuEntry(
          value: o,
          label: w.name(o),
          labelWidget: _label(w.name(o)),
          trailingIcon: Text('${w.count(o)}'),
          style: _itemStyle,
        ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final entries = _menuEntries();
    final any = entries.first;
    bool matches(DropdownMenuEntry<String?> e, String t) =>
        e.value != null && e.label.toLowerCase().contains(t.toLowerCase());
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      child: LayoutBuilder(
        builder: (context, box) => DropdownMenu<String?>(
          controller: _text,
          focusNode: _focus,
          requestFocusOnTap: true,
          enableFilter: true,
          expandedInsets: EdgeInsets.zero,
          hintText: widget.hint,
          initialSelection: widget.options.contains(widget.value)
              ? widget.value
              : null,
          inputDecorationTheme: const InputDecorationThemeData(
            isDense: true,
            contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 8),
            border: UnderlineInputBorder(),
            constraints: BoxConstraints.tightFor(height: 40),
          ),
          menuStyle: MenuStyle(
            backgroundColor: WidgetStatePropertyAll(theme.canvasColor),
            side: WidgetStatePropertyAll(
              BorderSide(color: theme.colorScheme.outlineVariant),
            ),
            shape: WidgetStatePropertyAll(
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
            ),
            padding: const WidgetStatePropertyAll(EdgeInsets.all(4)),
            // Not menuHeight: it lifts the width cap, and long labels would
            // widen the menu past the sidebar instead of ellipsizing.
            maximumSize: WidgetStatePropertyAll(Size(box.maxWidth, 420)),
          ),
          // "Any" stays first; an empty result shows a disabled row instead.
          filterCallback: (_, t) {
            final hits = entries.where((e) => matches(e, t)).toList();
            return [
              any,
              ...hits.isEmpty ? [_noMatch] : hits,
            ];
          },
          // With no match, highlight the disabled row so Enter selects
          // nothing instead of clearing the filter.
          searchCallback: (shown, t) {
            if (t.isEmpty) return null;
            final i = shown.indexWhere((e) => matches(e, t));
            if (i != -1) return i;
            final none = shown.indexWhere((e) => !e.enabled);
            return none == -1 ? null : none;
          },
          dropdownMenuEntries: entries,
          onSelected: (v) {
            if (v != widget.value) widget.onChanged(v);
          },
        ),
      ),
    );
  }
}
