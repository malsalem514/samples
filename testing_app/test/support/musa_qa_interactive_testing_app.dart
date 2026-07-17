// Copyright 2026 The Flutter team. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:testing_app/main.dart';
import 'package:testing_app/models/favorites.dart';
import 'package:testing_app/screens/favorites.dart';
import 'package:testing_app/screens/home.dart';

const String musaQaInteractiveVersion = 'musa_qa_flutter_interactive.v1';
const int _maxPayloadBytes = 1024 * 1024;
const int _maxStringBytes = 16 * 1024;
const int _maxActionValueBytes = 4 * 1024;
const int _maxActions = 500;
const int _maxElements = 2000;
const int _maxJsonDepth = 12;
const int _maxTotalArrayItems = 5000;

class MusaQaInteractiveException implements Exception {
  const MusaQaInteractiveException(this.code);

  final String code;

  @override
  String toString() => 'MusaQaInteractiveException: $code';
}

Never _reject(String code) => throw MusaQaInteractiveException(code);

String _sha256Json(Object? value) =>
    sha256.convert(utf8.encode(jsonEncode(value))).toString();

void _assertExactKeys(
  Map<String, Object?> value, {
  required Set<String> required,
  required Set<String> allowed,
}) {
  if (!value.keys.toSet().containsAll(required) ||
      value.keys.any((key) => !allowed.contains(key))) {
    _reject('schema_rejected');
  }
}

Map<String, Object?> _stringMap(Object? value) {
  if (value is! Map) _reject('schema_rejected');
  try {
    return Map<String, Object?>.from(value);
  } on TypeError {
    _reject('schema_rejected');
  }
}

String _boundedString(Object? value) {
  if (value is! String ||
      value.isEmpty ||
      utf8.encode(value).length > _maxStringBytes) {
    _reject('schema_rejected');
  }
  return value;
}

void _assertWireBounds(Object? value) {
  var totalArrayItems = 0;

  void visit(Object? item, int depth) {
    if (depth > _maxJsonDepth) _reject('wire_bound_exceeded');
    if (item is String) {
      if (utf8.encode(item).length > _maxStringBytes) {
        _reject('wire_bound_exceeded');
      }
      return;
    }
    if (item is List) {
      totalArrayItems += item.length;
      if (totalArrayItems > _maxTotalArrayItems) {
        _reject('wire_bound_exceeded');
      }
      for (final Object? child in item) {
        visit(child, depth + 1);
      }
      return;
    }
    if (item is Map) {
      for (final Object? child in item.values) {
        visit(child, depth + 1);
      }
    }
  }

  visit(value, 0);
}

class MusaQaInteractiveAction {
  const MusaQaInteractiveAction({
    required this.selector,
    required this.selectorSource,
    required this.actionType,
    required this.risk,
    this.value,
    this.valuePersistence,
  });

  factory MusaQaInteractiveAction.fromWire(Object? raw) {
    final map = _stringMap(raw);
    _assertExactKeys(
      map,
      required: <String>{'selector', 'selector_source', 'action_type', 'risk'},
      allowed: <String>{
        'selector',
        'selector_source',
        'action_type',
        'risk',
        'value',
        'value_persistence',
      },
    );
    final selector = _boundedString(map['selector']);
    final selectorSource = _boundedString(map['selector_source']);
    final actionType = _boundedString(map['action_type']);
    final risk = _boundedString(map['risk']);
    if (!<String>{'semantics', 'key'}.contains(selectorSource) ||
        !<String>{'tap', 'input'}.contains(actionType) ||
        !<String>{'safe', 'destructive', 'unknown'}.contains(risk)) {
      _reject('schema_rejected');
    }
    final hasValue = map.containsKey('value');
    final rawValue = map['value'];
    if (hasValue && rawValue is! String) {
      _reject('schema_rejected');
    }
    final value = rawValue as String?;
    if (value != null && utf8.encode(value).length > _maxActionValueBytes) {
      _reject('schema_rejected');
    }
    final hasPersistence = map.containsKey('value_persistence');
    final rawPersistence = map['value_persistence'];
    if (hasPersistence && rawPersistence is! String) {
      _reject('schema_rejected');
    }
    final valuePersistence = rawPersistence as String?;
    if (valuePersistence != null &&
        !<String>{'public', 'sensitive'}.contains(valuePersistence)) {
      _reject('schema_rejected');
    }
    if ((actionType == 'input' && value == null) ||
        (actionType == 'tap' && value != null) ||
        (value == null && valuePersistence != null)) {
      _reject('schema_rejected');
    }
    return MusaQaInteractiveAction(
      selector: selector,
      selectorSource: selectorSource,
      actionType: actionType,
      risk: risk,
      value: value,
      valuePersistence: valuePersistence,
    );
  }

  final String selector;
  final String selectorSource;
  final String actionType;
  final String risk;
  final String? value;
  final String? valuePersistence;

  Map<String, Object?> toCanonicalWire() => <String, Object?>{
    'selector': selector,
    'selector_source': selectorSource,
    'action_type': actionType,
    'risk': risk,
    if (value != null) 'value': value,
    if (value != null) 'value_persistence': valuePersistence ?? 'sensitive',
  };

  bool sameAs(MusaQaInteractiveAction other) =>
      selector == other.selector &&
      selectorSource == other.selectorSource &&
      actionType == other.actionType &&
      risk == other.risk &&
      value == other.value &&
      (value == null || valuePersistence == other.valuePersistence);
}

class _InteractivePlan {
  const _InteractivePlan({
    required this.seq,
    required this.planSha256,
    required this.actions,
  });

  final int seq;
  final String planSha256;
  final List<MusaQaInteractiveAction> actions;
}

Map<String, Object?> buildMusaQaInteractivePlanForTest(
  int seq,
  List<Map<String, Object?>> actions,
) {
  final parsed = actions
      .map<MusaQaInteractiveAction>(MusaQaInteractiveAction.fromWire)
      .toList(growable: false);
  if (seq < 0 || seq > 1000000 || parsed.length > _maxActions) {
    _reject('schema_rejected');
  }
  final body = <String, Object?>{
    'schema_version': musaQaInteractiveVersion,
    'seq': seq,
    'actions': parsed
        .map<Map<String, Object?>>((action) => action.toCanonicalWire())
        .toList(growable: false),
  };
  _assertWireBounds(body);
  final canonical = jsonEncode(body);
  if (utf8.encode(canonical).length > _maxPayloadBytes) {
    _reject('payload_too_large');
  }
  return <String, Object?>{
    ...body,
    'plan_sha256': _sha256Json(body),
  };
}

_InteractivePlan _parsePlan(String raw) {
  if (utf8.encode(raw).length > _maxPayloadBytes) {
    _reject('payload_too_large');
  }
  Object? decoded;
  try {
    decoded = jsonDecode(raw);
  } on FormatException {
    _reject('invalid_json');
  }
  _assertWireBounds(decoded);
  final map = _stringMap(decoded);
  _assertExactKeys(
    map,
    required: <String>{'schema_version', 'seq', 'actions', 'plan_sha256'},
    allowed: <String>{'schema_version', 'seq', 'actions', 'plan_sha256'},
  );
  if (map['schema_version'] != musaQaInteractiveVersion) {
    _reject('schema_rejected');
  }
  final rawSeq = map['seq'];
  if (rawSeq is! int || rawSeq < 0 || rawSeq > 1000000) {
    _reject('schema_rejected');
  }
  final rawActions = map['actions'];
  if (rawActions is! List || rawActions.length > _maxActions) {
    _reject('schema_rejected');
  }
  final actions = rawActions
      .map<MusaQaInteractiveAction>(MusaQaInteractiveAction.fromWire)
      .toList(growable: false);
  final planSha256 = map['plan_sha256'];
  if (planSha256 is! String ||
      !RegExp(r'^[a-f0-9]{64}$').hasMatch(planSha256)) {
    _reject('schema_rejected');
  }
  final body = <String, Object?>{
    'schema_version': musaQaInteractiveVersion,
    'seq': rawSeq,
    'actions': actions
        .map<Map<String, Object?>>((action) => action.toCanonicalWire())
        .toList(growable: false),
  };
  if (_sha256Json(body) != planSha256) _reject('plan_hash_mismatch');
  return _InteractivePlan(
    seq: rawSeq,
    planSha256: planSha256,
    actions: actions,
  );
}

String _semanticsRole(SemanticsData data) {
  if (data.flagsCollection.isButton) return 'button';
  if (data.flagsCollection.isTextField) return 'field';
  if (data.flagsCollection.isImage) return 'image';
  if (data.label.isNotEmpty || data.flagsCollection.isHeader) {
    return 'text';
  }
  return 'other';
}

String _keyRole(Widget widget) {
  final type = widget.runtimeType.toString();
  if (type.contains('Button')) return 'button';
  if (type.contains('TextField') || type.contains('TextFormField')) {
    return 'field';
  }
  if (<String>{'Text', 'RichText', 'SelectableText'}.contains(type)) {
    return 'text';
  }
  if (type == 'Image') return 'image';
  return 'other';
}

List<Map<String, Object?>> collectMusaQaInteractiveElements(
  WidgetTester tester,
) {
  final owner = tester.binding.rootPipelineOwner.semanticsOwner;
  if (owner == null) _reject('semantics_not_enabled');
  final byIdentifier = <String, Map<String, Object?>>{};

  void walk(SemanticsNode node) {
    final data = node.getSemanticsData();
    final identifier = data.identifier;
    if (identifier.isNotEmpty) {
      if (utf8.encode(identifier).length > _maxStringBytes) {
        _reject('wire_bound_exceeded');
      }
      if (byIdentifier.containsKey(identifier)) {
        _reject('ambiguous_selector');
      }
      byIdentifier[identifier] = <String, Object?>{
        'identifier': identifier,
        'role': _semanticsRole(data),
        'source': 'semantics',
      };
    }
    node.visitChildren((child) {
      walk(child);
      return true;
    });
  }

  final root = owner.rootSemanticsNode;
  if (root != null) walk(root);

  final keyCounts = <String, int>{};
  final keyElements = <String, Element>{};
  final elements = tester.elementList(
    find.byElementPredicate(
      (element) => element.widget.key is ValueKey,
      skipOffstage: true,
    ),
  );
  for (final element in elements) {
    final key = element.widget.key;
    if (key is! ValueKey) continue;
    final value = key.value;
    if (value is! String || value.trim().isEmpty) continue;
    if (utf8.encode(value).length > _maxStringBytes) {
      _reject('wire_bound_exceeded');
    }
    keyCounts[value] = (keyCounts[value] ?? 0) + 1;
    keyElements.putIfAbsent(value, () => element);
  }
  for (final entry in keyCounts.entries) {
    if (byIdentifier.containsKey(entry.key)) continue;
    if (entry.value != 1) _reject('ambiguous_selector');
    final element = keyElements[entry.key]!;
    byIdentifier[entry.key] = <String, Object?>{
      'identifier': entry.key,
      'role': _keyRole(element.widget),
      'widget': element.widget.runtimeType.toString(),
      'source': 'key',
    };
  }
  if (byIdentifier.length > _maxElements) _reject('wire_bound_exceeded');
  final result = byIdentifier.values.toList(growable: false)
    ..sort(
      (a, b) =>
          (a['identifier']! as String).compareTo(b['identifier']! as String),
    );
  return result;
}

class _AppSnapshot {
  const _AppSnapshot({
    required this.screen,
    required this.favorites,
    required this.elements,
    required this.actions,
  });

  final String screen;
  final List<int> favorites;
  final List<Map<String, Object?>> elements;
  final List<MusaQaInteractiveAction> actions;

  String get discriminator => _sha256Json(<String, Object?>{
    'active_screen': screen,
    'favorites': favorites,
  });
}

Finder _finderFor(String selector, String source) => switch (source) {
  'key' => find.byKey(ValueKey<String>(selector), skipOffstage: true),
  'semantics' => find.bySemanticsIdentifier(selector, skipOffstage: true),
  _ => throw const MusaQaInteractiveException('schema_rejected'),
};

bool _isUniquelyHitTestable(String selector, String source) {
  final finder = _finderFor(selector, source);
  return finder.evaluate().length == 1 &&
      finder.hitTestable().evaluate().length == 1;
}

int? _numberedSelector(String selector, String prefix) {
  final match = RegExp(
    '^${RegExp.escape(prefix)}([0-9]+)\$',
  ).firstMatch(selector);
  if (match == null) return null;
  final value = int.tryParse(match.group(1)!);
  if (value == null || selector != '$prefix$value') return null;
  return value;
}

Future<_AppSnapshot> _snapshot(WidgetTester tester) async {
  final home = find.byType(HomePage, skipOffstage: true);
  final favoritesPage = find.byType(FavoritesPage, skipOffstage: true);
  final homeCount = home.evaluate().length;
  final favoritesCount = favoritesPage.evaluate().length;
  if ((homeCount == 1) == (favoritesCount == 1)) {
    _reject('active_screen_ambiguous');
  }
  final screen = homeCount == 1 ? 'Home' : 'Favorites';
  final contextElement = tester.element(homeCount == 1 ? home : favoritesPage);
  final modelItems = List<int>.from(contextElement.read<Favorites>().items)
    ..sort();
  if (modelItems.any((item) => item < 0 || item > 99) ||
      modelItems.toSet().length != modelItems.length) {
    _reject('public_state_invalid');
  }
  final elements = collectMusaQaInteractiveElements(tester);
  final sources = <String, String>{
    for (final element in elements)
      element['identifier']! as String: element['source']! as String,
  };
  final actions = <MusaQaInteractiveAction>[];
  for (final entry in sources.entries) {
    final selector = entry.key;
    final number = screen == 'Home'
        ? _numberedSelector(selector, 'icon_')
        : _numberedSelector(selector, 'remove_icon_');
    final appKnown = screen == 'Home'
        ? selector == 'favorites_nav' ||
              (number != null && number >= 0 && number <= 99)
        : number != null && modelItems.contains(number);
    if (!appKnown || !_isUniquelyHitTestable(selector, entry.value)) continue;
    actions.add(
      MusaQaInteractiveAction(
        selector: selector,
        selectorSource: entry.value,
        actionType: 'tap',
        risk: 'safe',
      ),
    );
  }
  actions.sort((a, b) => a.selector.compareTo(b.selector));
  return _AppSnapshot(
    screen: screen,
    favorites: modelItems,
    elements: elements,
    actions: actions,
  );
}

Future<void> _freshLaunch(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump();
  await tester.pumpWidget(TestingApp(key: UniqueKey()));
  await tester.pumpAndSettle();
  final root = await _snapshot(tester);
  if (root.screen != 'Home' || root.favorites.isNotEmpty) {
    _reject('fresh_launch_reset_failed');
  }
}

Future<void> _applyAction(
  WidgetTester tester,
  MusaQaInteractiveAction requested,
) async {
  final before = await _snapshot(tester);
  MusaQaInteractiveAction? offered;
  for (final candidate in before.actions) {
    if (candidate.sameAs(requested)) {
      offered = candidate;
      break;
    }
  }
  if (offered == null ||
      requested.value != null ||
      requested.valuePersistence != null) {
    _reject('action_not_offered');
  }
  final finder = _finderFor(offered.selector, offered.selectorSource);
  if (finder.evaluate().length != 1 ||
      finder.hitTestable().evaluate().length != 1) {
    _reject('action_not_exact');
  }

  final expected = List<int>.from(before.favorites);
  final iconNumber = _numberedSelector(offered.selector, 'icon_');
  final removeNumber = _numberedSelector(offered.selector, 'remove_icon_');
  String expectedScreen;
  if (before.screen == 'Home' && iconNumber != null) {
    expectedScreen = 'Home';
    if (expected.contains(iconNumber)) {
      expected.remove(iconNumber);
    } else {
      expected.add(iconNumber);
    }
  } else if (before.screen == 'Home' && offered.selector == 'favorites_nav') {
    expectedScreen = 'Favorites';
  } else if (before.screen == 'Favorites' && removeNumber != null) {
    expectedScreen = 'Favorites';
    if (!expected.remove(removeNumber)) _reject('state_transition_mismatch');
  } else {
    _reject('action_not_offered');
  }
  expected.sort();

  await tester.tap(finder);
  await tester.pumpAndSettle();
  final after = await _snapshot(tester);
  if (after.screen != expectedScreen ||
      jsonEncode(after.favorites) != jsonEncode(expected)) {
    _reject('state_transition_mismatch');
  }
}

Future<Map<String, Object?>> runTestingAppInteractivePlan(
  WidgetTester tester,
  Map<String, Object?> planWire,
) async {
  final plan = _parsePlan(jsonEncode(planWire));
  final semantics = tester.ensureSemantics();
  try {
    await _freshLaunch(tester);
    for (final action in plan.actions) {
      await _applyAction(tester, action);
    }
    final finalState = await _snapshot(tester);
    final result = <String, Object?>{
      'schema_version': musaQaInteractiveVersion,
      'seq': plan.seq,
      'plan_sha256': plan.planSha256,
      'state': <String, Object?>{
        'active_screen': finalState.screen,
        'state_discriminator_sha256': finalState.discriminator,
        'observation': <String, Object?>{
          'schema_version': '1',
          'screen': finalState.screen,
          'elements': finalState.elements,
        },
      },
      'actions': finalState.actions
          .map<Map<String, Object?>>((action) => action.toCanonicalWire())
          .toList(growable: false),
      'reset': <String, Object?>{'status': 'exact'},
      'limitations': <String>['scroll_unsupported'],
    };
    _assertWireBounds(result);
    if (utf8.encode(jsonEncode(result)).length > _maxPayloadBytes) {
      _reject('payload_too_large');
    }
    return result;
  } finally {
    semantics.dispose();
  }
}

Future<void> writeMusaQaInteractiveResultAtomic(
  String resultPath,
  Map<String, Object?> result,
) async {
  final payload = '${jsonEncode(result)}\n';
  if (utf8.encode(payload).length > _maxPayloadBytes) {
    _reject('payload_too_large');
  }
  final target = File(resultPath);
  if (await FileSystemEntity.type(target.path, followLinks: false) !=
      FileSystemEntityType.notFound) {
    _reject('result_already_exists');
  }
  final temporary = File('$resultPath.tmp-$pid');
  try {
    await temporary.create(exclusive: true);
    await temporary.writeAsString(payload, flush: true);
    if (!Platform.isWindows) {
      final chmod = await Process.run('chmod', <String>[
        '600',
        temporary.path,
      ]);
      if (chmod.exitCode != 0 ||
          ((await temporary.stat()).mode & 0x1ff) != 0x180) {
        _reject('result_permission_failed');
      }
    }
    if (await FileSystemEntity.type(target.path, followLinks: false) !=
        FileSystemEntityType.notFound) {
      _reject('result_already_exists');
    }
    await temporary.rename(target.path);
  } finally {
    if (await temporary.exists()) await temporary.delete();
  }
}

Future<void> runTestingAppInteractiveFromEnvironment(
  WidgetTester tester,
) async {
  final planPath = Platform.environment['MUSA_QA_INTERACTIVE_PLAN'];
  final resultPath = Platform.environment['MUSA_QA_INTERACTIVE_RESULT'];
  if (planPath == null || resultPath == null) {
    _reject('protocol_environment_incomplete');
  }
  final raw = await tester.runAsync(() => File(planPath).readAsString());
  if (raw == null) _reject('plan_read_failed');
  final plan = _parsePlan(raw);
  final normalizedWire = buildMusaQaInteractivePlanForTest(
    plan.seq,
    plan.actions
        .map<Map<String, Object?>>((action) => action.toCanonicalWire())
        .toList(growable: false),
  );
  if (normalizedWire['plan_sha256'] != plan.planSha256) {
    _reject('plan_hash_mismatch');
  }
  final result = await runTestingAppInteractivePlan(tester, normalizedWire);
  await tester.runAsync(
    () => writeMusaQaInteractiveResultAtomic(resultPath, result),
  );
}
