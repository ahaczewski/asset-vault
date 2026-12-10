import 'package:material_ui/material_ui.dart';

import '../app/asset.dart';
import '../app/query.dart';
import 'thumb.dart';

/// One grid cell. Kept cheap to build: no shadows, no per-card listeners.
class AssetCard extends StatelessWidget {
  const AssetCard({
    super.key,
    required this.asset,
    required this.decodeWidth,
    required this.selected,
    required this.favorite,
    required this.hidden,
    required this.onTap,
    this.owners,
    this.flags = 0,
  });

  final Asset asset;

  /// Thumbnail decode width in physical pixels.
  final int decodeWidth;
  final bool selected;
  final bool favorite;
  final bool hidden;

  /// Owning account names to show, or null to show none.
  final List<String>? owners;
  final VoidCallback onTap;

  /// [AssetFlag] bits shown as badges.
  final int flags;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final text = theme.textTheme;
    return GestureDetector(
      onTap: onTap,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: selected
              ? colors.secondaryContainer
              : colors.surfaceContainerHigh,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: selected ? colors.primary : Colors.transparent,
            width: 2,
          ),
        ),
        child: Opacity(
          opacity: hidden ? 0.5 : 1,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: ClipRRect(
                  borderRadius: const BorderRadius.vertical(
                    top: Radius.circular(6),
                  ),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      ThumbImage(url: asset.thumbUrl, decodeWidth: decodeWidth),
                      Positioned(
                        left: 6,
                        top: 6,
                        child: _Badge(
                          asset.item.isLegacy
                              ? '${asset.kind.label} - Legacy'
                              : asset.kind.label,
                        ),
                      ),
                      if (favorite)
                        const Positioned(
                          right: 6,
                          top: 4,
                          child: Icon(
                            Icons.star,
                            color: Colors.amber,
                            size: 20,
                          ),
                        ),
                      if (owners != null)
                        Positioned(
                          left: 6,
                          bottom: 6,
                          child: _Badge(owners!.join(' + ')),
                        ),
                      if (flags != 0)
                        Positioned(
                          right: 6,
                          bottom: 6,
                          child: _StatusBadge(flags),
                        ),
                    ],
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 6, 8, 6),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      asset.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: text.bodyMedium,
                    ),
                    Text(
                      asset.item.seller ?? '',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: text.bodySmall?.copyWith(
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Badge extends StatelessWidget {
  const _Badge(this.label);

  final String label;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      color: Colors.black.withValues(alpha: 0.65),
      borderRadius: BorderRadius.circular(4),
    ),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      child: Text(
        label,
        style: const TextStyle(fontSize: 11, color: Colors.white),
      ),
    ),
  );
}

/// In-vault, installed, update and downloading icons.
class _StatusBadge extends StatelessWidget {
  const _StatusBadge(this.flags);

  final int flags;

  @override
  Widget build(BuildContext context) {
    Widget icon(IconData i, String tip, [Color color = Colors.white]) =>
        Tooltip(
          message: tip,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 2),
            child: Icon(i, size: 16, color: color),
          ),
        );
    return DecoratedBox(
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.65),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 2),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (flags & AssetFlag.downloading != 0)
              icon(Icons.downloading, 'Downloading'),
            if (flags & AssetFlag.update != 0)
              icon(Icons.upgrade, 'Update available', Colors.amber),
            if (flags & AssetFlag.installed != 0)
              icon(Icons.check_circle_outline, 'Installed in project'),
            if (flags & AssetFlag.inVault != 0)
              icon(Icons.inventory_2_outlined, 'In vault'),
          ],
        ),
      ),
    );
  }
}
