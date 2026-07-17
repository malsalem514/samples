// Copyright 2020 The Flutter team. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:testing_app/main.dart';
import 'package:testing_app/models/favorites.dart';
import 'package:testing_app/musa_qa_grounding.dart';

Map<String, Object?> _readGrounding(Directory dir, String state) =>
    (jsonDecode(File('${dir.path}/$state.json').readAsStringSync()) as Map)
        .cast<String, Object?>();

Set<String> _selectors(Map<String, Object?> grounding) =>
    (grounding['elements'] as List<Object?>)
        .cast<Map<String, Object?>>()
        .map((element) => element['identifier'])
        .whereType<String>()
        .toSet();

void main() {
  testWidgets('writes deterministic Home and Favorites grounding states', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final dir = groundingDir();

    await tester.pumpWidget(const TestingApp());
    await tester.pumpAndSettle();

    await recordGrounding(tester, 'HomeEmpty');
    final homeEmpty = _readGrounding(dir, 'HomeEmpty');
    expect(
      _selectors(homeEmpty),
      containsAll(<String>['favorites_nav', 'icon_0', 'text_0']),
    );

    // Adding favorites mutates Home in place; it is not a screen transition.
    for (var item = 0; item < 5; item += 1) {
      await tester.tap(find.byKey(ValueKey<String>('icon_$item')));
      await tester.pumpAndSettle();
    }
    await recordGrounding(tester, 'HomeFavorited5');
    final homeFavorited = _readGrounding(dir, 'HomeFavorited5');
    expect(
      _selectors(homeFavorited),
      containsAll(<String>[
        'favorites_nav',
        for (var item = 0; item < 5; item += 1) ...<String>[
          'icon_$item',
          'text_$item',
        ],
      ]),
    );

    await tester.tap(find.byKey(const ValueKey<String>('favorites_nav')));
    await tester.pumpAndSettle();
    await recordGrounding(tester, 'FavoritesWith5');
    await recordTransition(
      fromScreen: 'HomeFavorited5',
      selector: 'favorites_nav',
      toScreen: 'FavoritesWith5',
    );

    final favoritesWith5 = _readGrounding(dir, 'FavoritesWith5');
    expect(
      _selectors(favoritesWith5),
      containsAll(<String>[
        for (var item = 0; item < 5; item += 1) ...<String>[
          'favorites_text_$item',
          'remove_icon_$item',
        ],
      ]),
    );

    // Removing favorites mutates Favorites in place; it is not navigation.
    for (var item = 0; item < 5; item += 1) {
      await tester.tap(find.byKey(ValueKey<String>('remove_icon_$item')));
      await tester.pumpAndSettle();
    }
    await recordGrounding(tester, 'FavoritesEmpty');
    expect(find.text('No favorites added.'), findsOneWidget);

    // Negative control: make the existing provider observably non-empty immediately
    // before reset. If the old provider survives, the reset assertions below fail.
    final oldFavorites = tester
        .element(find.text('No favorites added.'))
        .read<Favorites>();
    oldFavorites.add(42);
    await tester.pumpAndSettle();
    expect(oldFavorites.items, <int>[42]);
    expect(
      find.byKey(const ValueKey<String>('favorites_text_42')),
      findsOneWidget,
    );

    // Force a real unmount, then use a new root identity so Flutter cannot preserve
    // the old ChangeNotifierProvider or router. Reset is a bootstrap/state mutation,
    // not a recorded screen transition.
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await tester.pumpWidget(TestingApp(key: UniqueKey()));
    await tester.pumpAndSettle();
    final freshFavorites = tester
        .element(find.byKey(const ValueKey<String>('favorites_nav')))
        .read<Favorites>();
    expect(identical(freshFavorites, oldFavorites), isFalse);
    expect(oldFavorites.items, <int>[42]);
    expect(freshFavorites.items, isEmpty);
    expect(find.text('Item 0'), findsOneWidget);
    expect(find.byIcon(Icons.favorite), findsNothing);

    await recordGrounding(tester, 'HomeReset');
    final homeReset = _readGrounding(dir, 'HomeReset');
    expect(_selectors(homeReset), _selectors(homeEmpty));

    expect(
      _readGrounding(dir, 'HomeFavorited5')['transitions'],
      <Object?>[
        <String, Object?>{
          'selector': 'favorites_nav',
          'toScreen': 'FavoritesWith5',
          'actionType': 'tap',
        },
      ],
    );
    for (final state in <String>[
      'HomeEmpty',
      'FavoritesWith5',
      'FavoritesEmpty',
      'HomeReset',
    ]) {
      expect(_readGrounding(dir, state).containsKey('transitions'), isFalse);
    }
    semantics.dispose();
  });
}
