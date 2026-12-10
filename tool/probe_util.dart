// Helpers for the probes in this folder: screenshots, frame timings and
// taps on the running app.
// ignore_for_file: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member

import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:asset_vault/app/library.dart';
import 'package:asset_vault/epic/epic.dart';
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';

Future<void> waitFor(bool Function() ok, {int seconds = 120}) async {
  for (var i = 0; i < seconds * 10 && !ok(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
  if (!ok()) throw TimeoutException('condition not met in ${seconds}s');
}

/// Elements whose widget passes [test], in tree order (overlays last).
List<Element> findAll(bool Function(Widget w) test) {
  final out = <Element>[];
  void visit(Element e) {
    if (test(e.widget)) out.add(e);
    e.visitChildren(visit);
  }

  WidgetsBinding.instance.rootElement!.visitChildren(visit);
  return out;
}

Future<void> tapElement(Element e) async {
  final box = e.findRenderObject()! as RenderBox;
  final at = box.localToGlobal(box.size.center(Offset.zero));
  final b = GestureBinding.instance;
  final id = _pointer++;
  b.handlePointerEvent(PointerDownEvent(pointer: id, position: at));
  await Future<void>.delayed(const Duration(milliseconds: 60));
  b.handlePointerEvent(PointerUpEvent(pointer: id, position: at));
  await Future<void>.delayed(const Duration(milliseconds: 400));
  await SchedulerBinding.instance.endOfFrame;
}

int _pointer = 100;

/// Taps the last (topmost) `Text` showing exactly [text].
Future<void> tapText(String text) =>
    tapElement(findAll((w) => w is Text && w.data == text).last);

Future<void> tapTooltip(String message) =>
    tapElement(findAll((w) => w is Tooltip && w.message == message).last);

Future<void> tapKey(Key key) => tapElement(findAll((w) => w.key == key).last);

bool showsText(String text) =>
    findAll((w) => w is Text && (w.data?.contains(text) ?? false)).isNotEmpty;

ScrollPosition gridPosition() {
  ScrollPosition? best;
  void visit(Element e) {
    if (e is StatefulElement && e.state is ScrollableState) {
      final p = (e.state as ScrollableState).position;
      if (p.axis == Axis.vertical &&
          p.hasContentDimensions &&
          (best == null || p.maxScrollExtent > best!.maxScrollExtent)) {
        best = p;
      }
    }
    e.visitChildren(visit);
  }

  WidgetsBinding.instance.rootElement!.visitChildren(visit);
  return best!;
}

/// Frame build/raster/total percentiles (ms) of the frames during [run].
Future<Map<String, Object>> timed(Future<void> Function() run) async {
  final frames = <ui.FrameTiming>[];
  void collect(List<ui.FrameTiming> t) => frames.addAll(t);
  SchedulerBinding.instance.addTimingsCallback(collect);
  await run();
  // Timings are reported in batches; let the last one arrive.
  await Future<void>.delayed(const Duration(milliseconds: 1500));
  SchedulerBinding.instance.removeTimingsCallback(collect);
  Map<String, double> pct(Duration Function(ui.FrameTiming) f) {
    final v = frames.map((t) => f(t).inMicroseconds / 1000).toList()..sort();
    double at(double p) => v.isEmpty ? 0 : v[((v.length - 1) * p).round()];
    return {
      'p50': at(.5),
      'p90': at(.9),
      'p99': at(.99),
      'max': v.isEmpty ? 0 : v.last,
    };
  }

  return {
    'frames': frames.length,
    'build': pct((t) => t.buildDuration),
    'raster': pct((t) => t.rasterDuration),
    'total': pct((t) => t.totalSpan),
    'over16ms': frames
        .where(
          (t) =>
              t.buildDuration.inMicroseconds > 16000 ||
              t.rasterDuration.inMicroseconds > 16000,
        )
        .length,
  };
}

Future<void> shot(String out, String name) async {
  await SchedulerBinding.instance.endOfFrame;
  final view = WidgetsBinding.instance.renderViews.first;
  final layer = view.layer! as OffsetLayer;
  // The root layer already scales by the device pixel ratio.
  final image = await layer.toImage(
    Offset.zero & (view.size * view.flutterView.devicePixelRatio),
  );
  final png = await image.toByteData(format: ui.ImageByteFormat.png);
  await File('$out/$name.png').writeAsBytes(png!.buffer.asUint8List());
}

/// Scrolls the grid up and down while [go] holds (max 60 s); frame timings.
Future<Map<String, Object>> scrollWhile(bool Function() go) => timed(() async {
  final grid = gridPosition();
  final end = DateTime.now().add(const Duration(seconds: 60));
  var down = true;
  while (go() && DateTime.now().isBefore(end)) {
    final target = down ? grid.maxScrollExtent : 0.0;
    await grid.animateTo(
      target,
      duration: const Duration(seconds: 3),
      curve: Curves.linear,
    );
    down = !down;
    await SchedulerBinding.instance.endOfFrame;
  }
});

/// Shows the accounts as "Account 1", "Account 2", ... for this run only, so
/// screenshots carry no real account names. Nothing is written to disk.
void aliasAccounts(Library library) {
  for (final (i, a) in library.accounts.indexed) {
    a.account = Account(a.id, 'Account ${i + 1}');
  }
  library.notifyListeners();
}
