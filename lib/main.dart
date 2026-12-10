import 'dart:ui';

import 'package:asset_vault/epic/epic.dart';
import 'package:material_ui/material_ui.dart';

import 'app/app_state.dart';
import 'ui/app.dart';

void main() {
  runAssetVault(AppState.forDataDir(dataDir()));
}

/// Starts the app on [state]; the library sync runs in the background.
void runAssetVault(AppState state, {bool sync = true}) {
  WidgetsFlutterBinding.ensureInitialized();
  // Grid thumbnails are decoded at card size (~100-300 KB each); keep a few
  // screens' worth so scrolling back does not decode again.
  PaintingBinding.instance.imageCache
    ..maximumSize = 600
    ..maximumSizeBytes = 256 << 20;
  AppLifecycleListener(
    onExitRequested: () async {
      await state.organization.flush();
      await state.downloads.shutdown();
      return AppExitResponse.exit;
    },
  );
  state.start(sync: sync);
  runApp(AssetVaultApp(state: state));
}
