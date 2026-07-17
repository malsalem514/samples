// Copyright 2026 The Flutter team. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/musa_qa_interactive_testing_app.dart';

Map<String, Object?> _tap(String selector, {String source = 'key'}) =>
    <String, Object?>{
      'selector': selector,
      'selector_source': source,
      'action_type': 'tap',
      'risk': 'safe',
    };

Map<String, Object?> _state(Map<String, Object?> result) =>
    (result['state']! as Map).cast<String, Object?>();

Map<String, Object?> _observation(Map<String, Object?> result) =>
    (_state(result)['observation']! as Map).cast<String, Object?>();

List<Map<String, Object?>> _actions(Map<String, Object?> result) =>
    (result['actions']! as List)
        .map((item) => (item! as Map).cast<String, Object?>())
        .toList(growable: false);

Set<String> _actionSelectors(Map<String, Object?> result) =>
    _actions(result).map((action) => action['selector']! as String).toSet();

void _expectSanitized(Object? value) {
  if (value is Map) {
    expect(
      value.keys,
      isNot(contains(anyOf('label', 'text', 'value', 'hint', 'tooltip'))),
    );
    for (final child in value.values) {
      _expectSanitized(child);
    }
  } else if (value is List) {
    for (final child in value) {
      _expectSanitized(child);
    }
  }
}

Future<MusaQaInteractiveException> _captureInteractiveFailure(
  Future<Object?> future,
) async {
  MusaQaInteractiveException? caught;
  try {
    await future;
  } on MusaQaInteractiveException catch (error) {
    caught = error;
  }
  expect(caught, isNotNull);
  return caught!;
}

void main() {
  testWidgets(
    'replays exact mutations, navigation, removal, and fresh reset',
    (
      tester,
    ) async {
      final root = await runTestingAppInteractivePlan(
        tester,
        buildMusaQaInteractivePlanForTest(1, <Map<String, Object?>>[]),
      );
      expect(_state(root)['active_screen'], 'Home');
      expect(
        _actionSelectors(root),
        containsAll(<String>['favorites_nav', 'icon_0']),
      );
      _expectSanitized(root);

      final toggled = await runTestingAppInteractivePlan(
        tester,
        buildMusaQaInteractivePlanForTest(2, <Map<String, Object?>>[
          _tap('icon_0'),
        ]),
      );
      expect(_state(toggled)['active_screen'], 'Home');
      expect(
        _state(toggled)['state_discriminator_sha256'],
        isNot(_state(root)['state_discriminator_sha256']),
      );

      final favorites = await runTestingAppInteractivePlan(
        tester,
        buildMusaQaInteractivePlanForTest(3, <Map<String, Object?>>[
          _tap('icon_0'),
          _tap('favorites_nav'),
        ]),
      );
      expect(_state(favorites)['active_screen'], 'Favorites');
      expect(_actionSelectors(favorites), contains('remove_icon_0'));

      final removed = await runTestingAppInteractivePlan(
        tester,
        buildMusaQaInteractivePlanForTest(4, <Map<String, Object?>>[
          _tap('icon_0'),
          _tap('favorites_nav'),
          _tap('remove_icon_0'),
        ]),
      );
      expect(_state(removed)['active_screen'], 'Favorites');
      expect(_actionSelectors(removed), isEmpty);

      final reset = await runTestingAppInteractivePlan(
        tester,
        buildMusaQaInteractivePlanForTest(5, <Map<String, Object?>>[]),
      );
      expect(_state(reset)['active_screen'], 'Home');
      expect(
        _state(reset)['state_discriminator_sha256'],
        _state(root)['state_discriminator_sha256'],
      );
      expect(_observation(reset), _observation(root));
      expect(reset['reset'], <String, Object?>{'status': 'exact'});
      expect(reset['limitations'], <String>['scroll_unsupported']);
    },
  );

  testWidgets(
    'rejects tampered, stale, valued, wrong, and untappable actions',
    (
      tester,
    ) async {
      final tampered = buildMusaQaInteractivePlanForTest(
        10,
        <Map<String, Object?>>[],
      )..['plan_sha256'] = '0' * 64;
      expect(
        (await _captureInteractiveFailure(
          runTestingAppInteractivePlan(tester, tampered),
        )).code,
        'plan_hash_mismatch',
      );

      final explicitNull = buildMusaQaInteractivePlanForTest(
        17,
        <Map<String, Object?>>[_tap('icon_0')],
      );
      ((explicitNull['actions']! as List).single as Map)['value'] = null;
      expect(
        (await _captureInteractiveFailure(
          runTestingAppInteractivePlan(tester, explicitNull),
        )).code,
        'schema_rejected',
      );

      final rejectedPlans = <Map<String, Object?>>[
        buildMusaQaInteractivePlanForTest(11, <Map<String, Object?>>[
          _tap('unknown'),
        ]),
        buildMusaQaInteractivePlanForTest(12, <Map<String, Object?>>[
          _tap('favorites_nav', source: 'semantics'),
        ]),
        buildMusaQaInteractivePlanForTest(13, <Map<String, Object?>>[
          <String, Object?>{
            ..._tap('favorites_nav'),
            'risk': 'unknown',
          },
        ]),
        buildMusaQaInteractivePlanForTest(14, <Map<String, Object?>>[
          <String, Object?>{
            'selector': 'favorites_nav',
            'selector_source': 'key',
            'action_type': 'input',
            'risk': 'safe',
            'value': 'not-adapter-owned',
            'value_persistence': 'sensitive',
          },
        ]),
        buildMusaQaInteractivePlanForTest(15, <Map<String, Object?>>[
          _tap('favorites_nav'),
          _tap('icon_0'),
        ]),
        buildMusaQaInteractivePlanForTest(16, <Map<String, Object?>>[
          _tap('icon_99'),
        ]),
      ];
      for (final plan in rejectedPlans) {
        await _captureInteractiveFailure(
          runTestingAppInteractivePlan(tester, plan),
        );
      }
    },
  );

  testWidgets('rejects duplicate onstage key selectors', (tester) async {
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(
      const MaterialApp(
        home: Row(
          children: <Widget>[
            Column(
              children: <Widget>[
                Text('first', key: ValueKey<String>('duplicate')),
              ],
            ),
            Column(
              children: <Widget>[
                Text('second', key: ValueKey<String>('duplicate')),
              ],
            ),
          ],
        ),
      ),
    );
    expect(
      () => collectMusaQaInteractiveElements(tester),
      throwsA(
        isA<MusaQaInteractiveException>().having(
          (error) => error.code,
          'code',
          'ambiguous_selector',
        ),
      ),
    );
    semantics.dispose();
  });

  test('publishes one private atomic result and refuses overwrite', () async {
    final dir = await Directory.systemTemp.createTemp(
      'musa-qa-interactive-dart-',
    );
    addTearDown(() => dir.delete(recursive: true));
    final resultPath = '${dir.path}/result.json';
    final result = <String, Object?>{'bounded': true};
    await writeMusaQaInteractiveResultAtomic(resultPath, result);
    final file = File(resultPath);
    expect(await file.readAsString(), '${jsonEncode(result)}\n');
    if (!Platform.isWindows) {
      expect((await file.stat()).mode & 0x1ff, 0x180);
    }
    expect(
      dir.listSync().whereType<File>().map((entry) => entry.path),
      <String>[resultPath],
    );
    await expectLater(
      writeMusaQaInteractiveResultAtomic(resultPath, result),
      throwsA(
        isA<MusaQaInteractiveException>().having(
          (error) => error.code,
          'code',
          'result_already_exists',
        ),
      ),
    );
  });
}
