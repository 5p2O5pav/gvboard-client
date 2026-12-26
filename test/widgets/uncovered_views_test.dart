import 'dart:async';

import 'package:gvboard/models/models.dart';
import 'package:gvboard/pages/editor.dart';
import 'package:gvboard/providers/providers.dart';
import 'package:gvboard/state.dart';
import 'package:gvboard/ui/icons/icons.dart';
import 'package:gvboard/views/config/scripts.dart';
import 'package:gvboard/widgets/widgets.dart';
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../helpers/context_menu.dart';
import '../helpers/glyph_finders.dart';
import '../helpers/test_app.dart';
import '../helpers/test_profiles.dart';
import '../plugins/code_forge/support.dart';

class _TestScripts extends Scripts {
  _TestScripts(this.initial);

  final List<Script> initial;
  final orders = <(int, int)>[];

  @override
  Stream<List<Script>> build() => Stream.value(initial);

  @override
  void order(int oldIndex, int newIndex) {
    orders.add((oldIndex, newIndex));
  }
}

class _RecordingScriptsAction extends ScriptsAction {
  final updated = <Script>[];

  @override
  Future<void> updateScript(Script script) async {
    updated.add(script);
  }
}

ProviderContainer _containerFor(
  WidgetTester tester, {
  List<Override> overrides = const [],
  List<Profile>? profiles,
  Size size = const Size(1400, 1000),
}) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  final container = ProviderContainer(
    overrides: [
      profilesProvider.overrideWith(
        profiles == null ? TestProfiles.new : () => TestProfiles(profiles),
      ),
      ...overrides,
    ],
  );
  addTearDown(container.dispose);
  globalState.container = container;
  container.read(viewSizeProvider.notifier).update((_) => size);
  return container;
}

void main() {
  testWidgets('scripts view lists scripts and offers the add menu', (
    tester,
  ) async {
    final scripts = List.generate(
      4,
      (index) => Script(
        id: index + 1,
        label: 'Script $index',
        lastUpdateTime: DateTime(2026, 1, index + 1),
      ),
    );
    final container = _containerFor(
      tester,
      overrides: [scriptsProvider.overrideWith(() => _TestScripts(scripts))],
    );

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const TestApp(child: ScriptsView()),
      ),
    );
    await tester.pump();

    expect(find.byType(ScriptsView), findsOneWidget);
    expect(find.text('Script 0'), findsOneWidget);
    expect(find.text('Script 3'), findsOneWidget);
    expect(find.byGlyph(AppGlyphs.more), findsNothing);
    expect(find.text('Local'), findsNWidgets(4));
    expect(tester.takeException(), null);

    await tester.tap(find.byTooltip('Add'));
    await tester.pumpAndSettle();
    expect(find.text('Start from scratch'), findsOneWidget);
    expect(find.text('Import from URL'), findsOneWidget);
    expect(find.text('Import from file'), findsOneWidget);
  });

  testWidgets('a new script asks before a name alone is discarded', (
    tester,
  ) async {
    await tester.runAsync(initEditorNative);
    final container = _containerFor(
      tester,
      overrides: [scriptsProvider.overrideWith(() => _TestScripts(const []))],
    );
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const TestApp(child: ScriptsView()),
      ),
    );
    await tester.pump();
    await tester.tap(find.byTooltip('Add'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Start from scratch'));
    await settle(tester, 22);

    await tester.enterText(
      find.descendant(
        of: find.byType(EditorPage),
        matching: find.byType(TextField),
      ),
      'Named',
    );
    await tester.pump();
    await tester.binding.handlePopRoute();
    await settle(tester, 12);

    expect(find.text('Save the changes?'), findsOneWidget);
  });

  testWidgets('scripts view offers sync only for scripts with a source URL', (
    tester,
  ) async {
    const url = 'https://example.com/remote.js';
    final local = Script(
      id: 1,
      label: 'Local script',
      lastUpdateTime: DateTime(2026),
    );
    final remote = Script(
      id: 2,
      label: 'Remote script',
      lastUpdateTime: DateTime(2026),
      url: url,
    );
    final action = _RecordingScriptsAction();
    final container = _containerFor(
      tester,
      overrides: [
        scriptsProvider.overrideWith(() => _TestScripts([local, remote])),
        scriptsActionProvider.overrideWith(() => action),
      ],
    );

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const TestApp(child: ScriptsView()),
      ),
    );
    await tester.pump();

    expect(find.text(url), findsNothing);
    expect(find.byType(LastUpdateTimeText), findsNWidgets(2));
    expect(find.text('Local'), findsOneWidget);
    expect(find.text('Remote'), findsOneWidget);

    await rightClick(tester, find.text('Local script'));
    await tester.pumpAndSettle();
    expect(find.text('Edit'), findsOneWidget);
    expect(find.text('Delete'), findsOneWidget);
    expect(find.text('Sync'), findsNothing);
    expect(find.text('URL'), findsNothing);
    await tester.tapAt(Offset.zero);
    await tester.pumpAndSettle();

    await tester.longPress(find.text('Remote script'));
    await tester.pumpAndSettle();
    expect(find.text('Sync'), findsOneWidget);
    expect(find.text('URL'), findsOneWidget);

    await tester.tap(find.text('Sync'));
    await tester.pump();

    expect(action.updated, [remote]);
  });

  testWidgets('scripts view reorders a script by its handle in sort mode', (
    tester,
  ) async {
    final scripts = List.generate(
      3,
      (index) => Script(
        id: index + 1,
        label: 'Script $index',
        lastUpdateTime: DateTime(2026),
      ),
    );
    final notifier = _TestScripts(scripts);
    final container = _containerFor(
      tester,
      overrides: [scriptsProvider.overrideWith(() => notifier)],
    );

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const TestApp(child: ScriptsView()),
      ),
    );
    await tester.pump();

    final to = tester.getCenter(find.text('Script 2'));
    final pressed = await tester.startGesture(
      tester.getCenter(find.text('Script 0')),
    );
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));
    await pressed.moveTo(to + const Offset(0, 100));
    await tester.pump();
    await pressed.up();
    await tester.pumpAndSettle();
    expect(notifier.orders, isEmpty);
    await tester.tapAt(Offset.zero);
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Sort'));
    await tester.pumpAndSettle();
    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(SortHandle).first),
    );
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));
    await gesture.moveTo(
      Offset(tester.getCenter(find.byType(SortHandle).first).dx, to.dy + 100),
    );
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();

    expect(notifier.orders, [(0, 2)]);
  });

  testWidgets('scripts view renders an empty state without scripts', (
    tester,
  ) async {
    final container = _containerFor(
      tester,
      overrides: [scriptsProvider.overrideWith(() => _TestScripts(const []))],
    );

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const TestApp(child: ScriptsView()),
      ),
    );
    await tester.pump();

    expect(find.byType(ScriptsView), findsOneWidget);
    expect(find.text('Script 0'), findsNothing);
    expect(tester.takeException(), null);
  });
}
