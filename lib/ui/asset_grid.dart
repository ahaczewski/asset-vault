import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../app/app_state.dart';
import '../app/query.dart';
import 'asset_card.dart';

const _gap = 12.0;
const _infoHeight = 52.0;

/// The asset grid with fixed-extent cards. Arrow keys move the selection,
/// Escape clears it.
class AssetGrid extends StatefulWidget {
  const AssetGrid({super.key, required this.density});

  final ValueNotifier<Density> density;

  @override
  State<AssetGrid> createState() => _AssetGridState();
}

class _AssetGridState extends State<AssetGrid> {
  final _scroll = ScrollController();
  final _focus = FocusNode(debugLabel: 'grid');
  int _columns = 1;
  double _rowExtent = 0;

  @override
  void dispose() {
    _scroll.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _move(int delta) {
    final i = AppScope.of(context).browse.move(delta);
    if (i == null || !_scroll.hasClients) return;
    final top = (i ~/ _columns) * (_rowExtent + _gap);
    final pos = _scroll.position;
    if (top < pos.pixels) {
      _scroll.jumpTo(top);
    } else if (top + _rowExtent + 2 * _gap >
        pos.pixels + pos.viewportDimension) {
      _scroll.jumpTo(
        (top + _rowExtent + 2 * _gap - pos.viewportDimension).clamp(
          0,
          pos.maxScrollExtent,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final browse = state.browse;
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.arrowLeft): () => _move(-1),
        const SingleActivator(LogicalKeyboardKey.arrowRight): () => _move(1),
        const SingleActivator(LogicalKeyboardKey.arrowUp): () =>
            _move(-_columns),
        const SingleActivator(LogicalKeyboardKey.arrowDown): () =>
            _move(_columns),
        const SingleActivator(LogicalKeyboardKey.escape): browse.clearSelection,
      },
      child: Focus(
        focusNode: _focus,
        autofocus: true,
        child: ValueListenableBuilder(
          valueListenable: widget.density,
          builder: (context, density, _) => LayoutBuilder(
            builder: (context, box) {
              final inner = box.maxWidth - _gap;
              _columns = (inner / (density.cardWidth + _gap)).round().clamp(
                1,
                1000,
              );
              final cardWidth = inner / _columns - _gap;
              _rowExtent = cardWidth * 9 / 16 + _infoHeight;
              final dpr = MediaQuery.devicePixelRatioOf(context);
              // Bucketed so resizing the window does not re-decode every
              // thumbnail for each pixel of width.
              final decodeWidth = ((cardWidth * dpr) / 128).ceil() * 128;
              final names = {
                for (final a in state.library.accounts) a.id: a.name,
              };
              return ListenableBuilder(
                listenable: browse,
                builder: (context, _) {
                  final results = browse.results;
                  if (results.isEmpty) return _NoResults(browse.clearFilters);
                  final showOwners =
                      browse.query.account == null && names.length > 1;
                  return Scrollbar(
                    controller: _scroll,
                    child: GridView.builder(
                      controller: _scroll,
                      padding: const EdgeInsets.all(_gap),
                      addAutomaticKeepAlives: false,
                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: _columns,
                        mainAxisExtent: _rowExtent,
                        crossAxisSpacing: _gap,
                        mainAxisSpacing: _gap,
                      ),
                      itemCount: results.length,
                      itemBuilder: (context, i) {
                        final a = results[i];
                        final notes = state.organization[a.key];
                        return AssetCard(
                          key: ValueKey(a.key),
                          asset: a,
                          decodeWidth: decodeWidth,
                          selected: browse.selected.contains(a.key),
                          favorite: notes?.favorite ?? false,
                          hidden: notes?.hidden ?? false,
                          flags: state.flagsOf(a.key),
                          owners: showOwners
                              ? [for (final o in a.owners) names[o] ?? o]
                              : null,
                          onTap: () {
                            _focus.requestFocus();
                            final keys = HardwareKeyboard.instance;
                            browse.select(
                              i,
                              toggle:
                                  keys.isMetaPressed || keys.isControlPressed,
                              range: keys.isShiftPressed,
                            );
                          },
                        );
                      },
                    ),
                  );
                },
              );
            },
          ),
        ),
      ),
    );
  }
}

class _NoResults extends StatelessWidget {
  const _NoResults(this.clear);

  final VoidCallback clear;

  @override
  Widget build(BuildContext context) => Center(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Text('No assets match.'),
        const SizedBox(height: 12),
        OutlinedButton(onPressed: clear, child: const Text('Clear filters')),
      ],
    ),
  );
}
