import 'package:material_ui/material_ui.dart';

import '../app/app_state.dart';
import 'library_page.dart';

class AssetVaultApp extends StatelessWidget {
  const AssetVaultApp({super.key, required this.state});

  final AppState state;

  @override
  Widget build(BuildContext context) {
    return AppScope(
      state: state,
      child: MaterialApp(
        title: 'Asset Vault',
        debugShowCheckedModeBanner: false,
        themeMode: ThemeMode.dark,
        darkTheme: ThemeData(
          colorScheme:
              ColorScheme.fromSeed(
                seedColor: const Color(0xFF4A7AB8),
                brightness: Brightness.dark,
              ).copyWith(
                surface: const Color(0xFF0D141C),
                primary: const Color(0xFFA7C8EE),
                secondaryContainer: const Color(0xFF33475F),
              ),
          // Dropdown popups paint with canvasColor; lift them off the page background.
          canvasColor: const Color(0xFF1F2B3A),
          visualDensity: VisualDensity.compact,
        ),
        theme: ThemeData(
          colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF4A7AB8)),
          visualDensity: VisualDensity.compact,
        ),
        // flutter_widget_from_html_core still uses package:flutter/material.dart
        // (link colours, title tooltips); remove once it migrates.
        builder: (context, child) =>
            // ignore: deprecated_member_use
            MaterialUiCompatibilityBridge(child: child!),
        home: const LibraryPage(),
      ),
    );
  }
}
