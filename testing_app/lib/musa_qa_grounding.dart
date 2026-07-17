// MusaOS QA — GUI grounding crawl harness (convention file, v1).
//
// The Dart half of the Software-Understanding PR-2 code↔UI grounding channel
// (kickoff notes/kickoff-2026-06-08-software-understanding-pr2-ui-grounding.md).
// It is the SEMANTICS sibling of `musa_qa_observation.dart` (the characterization
// harness): same proven "Dart OBSERVES via headless `flutter test`, TS MAPS
// post-run" channel, different signal — this file extracts the SEMANTICS TREE
// (`SemanticsProperties.identifier` per node = the native, reliable code↔UI link),
// NOT a widget-tree digest. Target apps COPY this single file into their lib/
// (convention, not a framework: zero deps beyond flutter_test + dart:io/convert).
//
// CONTRACT (consumed by the TS mapper `ui-grounding-mapper.ts:groundUiFromCrawl`
//           + `groundScreenTransitionsFromCrawl`):
//  - One JSON file per crawled SCREEN under
//    `$MUSA_QA_GROUNDING_DIR` (env) or `<package root>/.musa-qa/grounding/`.
//  - Shape: {
//      schema_version: '1',
//      screen:  logical screen / route label (unique per crawl run),
//      elements: [ {
//        identifier: SemanticsProperties.identifier   // the code↔UI LINK key
//        label:      visible semantics label,
//        role:       'button' | 'field' | 'text' | 'image' | 'other',
//        bbox:       [x, y, width, height]  // global logical px, best-effort
//      } ],
//      transitions: [ {                  // B2 (optional): OUTGOING edges from `screen`
//        selector:   identifier interacted with (must be a grounded element),
//        toScreen:   logical label of the screen the app navigated TO,
//        actionType: 'tap' | 'input' | 'other'   // default 'tap'
//      } ],
//      walls: [ {                        // Precondition-Aware Crawl PR-1 (optional):
//        selector:   identifier interacted with (must be a grounded element),
//        kind:       'snackbar_warning' | 'route_redirect' | 'overlay_block'
//      } ]
//    }
//  - TWO selector sources are emitted, merged into one `elements[]`:
//    (1) SEMANTICS — a node carrying a non-empty `SemanticsProperties.identifier`
//        (no `source` field; the mapper defaults an identifier-bearing element to
//        `semantics`). The reliable native code↔UI link.
//    (2) KEY (Tier 1) — an interactive/display widget bearing a `ValueKey<String>`,
//        read in-process from the WIDGET tree (the test-mode asymmetry: under
//        `flutter test` the full widget tree is available, not just the release-build
//        semantics tree, so a keyed app is crawlable with ZERO hand-annotation). A key
//        element carries `identifier: <key value>` + `source: 'key'` so the mapper
//        routes it to the `key` source (Patrol-runnable, NOT Maestro). A key value and
//        a semantics identifier are content-identical strings — the explicit `source`
//        is the discriminator. Dedup is by selector-string: a widget that ALSO has a
//        semantics identifier of the same string is left to the semantics walk
//        (semantics-wins — the stronger code↔UI link).
//    This file never emits vision elements — the vision/OmniParser fallback is a
//    SEPARATE future signal (PR-3 producer), not this channel.
//  - PRECONDITION WALLS (Precondition-Aware Crawl PR-1): a crawl that hits a
//    blocker instead of reaching a new screen records it with [recordWall] —
//    "interacting with {selector} on {fromScreen} hit a wall of {kind}" (a
//    snackbar warning, a route redirect, or a blocking overlay) rather than a
//    navigation. The edge is appended to {fromScreen}'s grounding JSON as a
//    `walls[]` entry (sister shape to `transitions[]`), consumed by the TS
//    `groundWallsFromCrawl`. Same explicit-from-screen contract as
//    [recordTransition]: the selector must already be grounded on {fromScreen}.
//  - B2 SCREEN TRANSITIONS (the UI Transition Graph): a crawl that DRIVES the app
//    records each observed navigation with [recordTransition] — `interacting with
//    {selector} on {fromScreen} drove the app to {toScreen}`. The edge is appended to
//    {fromScreen}'s already-written grounding JSON. The from-screen is passed
//    EXPLICITLY (no hidden current-screen state), so recording ORDER does not matter
//    and there is no cross-test global to leak: record the from-screen's grounding
//    (so its JSON + grounded elements exist), then at any point call
//    [recordTransition] naming that from-screen. The TS
//    `groundScreenTransitionsFromCrawl` flattens these into directed
//    (fromScreen, selector, toScreen) edges so the choreography validator becomes
//    SOUND (rejects an assert on a screen the plan's interacts cannot reach). GENERIC
//    by construction: the recorder records WHATEVER the test drove — it has ZERO
//    knowledge of any app's screens/widgets/navigation, so it works for ANY Flutter
//    app that copies this convention file (a hardcoded nav script lives in the app's
//    own integration test, never here). The {selector} MUST be a grounded element on
//    {fromScreen} (it was tapped there) — a selector not in {fromScreen}'s recorded
//    elements fails loudly, so a typo cannot inject a false reachability edge.
//
// WHY SEMANTICS, NOT THE WIDGET TREE: `SemanticsProperties.identifier` is set in
// widget code (`Semantics(identifier: 'redeem_button', child: ...)`) and surfaces as
// an accessibility node — it is the reliable native bridge from a code symbol to a
// runtime element. Headless `flutter test` exposes it via `tester.ensureSemantics()`
// + the pipeline owner's semantics tree; no Patrol/emulator dependency for the seam.
//
// DETERMINISM: elements are emitted in semantics-tree traversal order; the TS mapper
// re-sorts deterministically by (screen, selector, source), so emission order here is
// not load-bearing for the final fact ordering.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

const String musaQaGroundingSchemaVersion = '1';

/// Screen labels already recorded this process — a duplicate would silently
/// overwrite a grounding file, so it fails loudly instead (sister to the
/// observation harness's duplicate-label guard).
final Set<String> _recordedScreens = <String>{};

/// SANITIZED filenames already written this process. Distinct screen labels can
/// collide AFTER sanitization (e.g. 'a b' vs 'a_b' → `a_b.json`) — that would
/// silently overwrite a grounding file + shrink the map, so it also fails loudly.
final Set<String> _recordedFileNames = <String>{};

String _sanitizeLabel(String label) =>
    label.replaceAll(RegExp(r'[^A-Za-z0-9._-]+'), '_');

Directory groundingDir() {
  final override = Platform.environment['MUSA_QA_GROUNDING_DIR'];
  if (override != null && override.trim().isNotEmpty) {
    return Directory(override);
  }
  return Directory('${Directory.current.path}/.musa-qa/grounding');
}

/// Map semantics flags to a neutral interaction role for {@link UIGroundingFact.role}.
String _roleFor(SemanticsData data) {
  if (data.hasFlag(SemanticsFlag.isButton)) return 'button';
  if (data.hasFlag(SemanticsFlag.isTextField)) return 'field';
  if (data.hasFlag(SemanticsFlag.isImage)) return 'image';
  if (data.label.isNotEmpty || data.hasFlag(SemanticsFlag.isHeader)) return 'text';
  return 'other';
}

/// Map a keyed widget's runtime type to the SAME neutral role vocabulary as the
/// semantics walk (best-effort metadata; the role is optional on a grounding fact).
/// Generic by construction — matches on the widget-type NAME, never any app-specific
/// widget. A `ListTile` / custom tappable is 'other' (its role is ambiguous without
/// semantics); that is acceptable — the selector is what's load-bearing.
String _keyRoleFor(Widget widget) {
  final String typeName = widget.runtimeType.toString();
  if (typeName.contains('Button')) return 'button';
  if (typeName.contains('TextField') || typeName.contains('TextFormField')) return 'field';
  if (typeName == 'Text' || typeName == 'RichText' || typeName == 'SelectableText') return 'text';
  if (typeName == 'Image') return 'image';
  return 'other';
}

/// Best-effort global bbox for a keyed element from its render box. Returns null on
/// any non-finite rect, an unattached/unsized render object, or a render-tree quirk
/// that throws — the bbox is optional, so a key element is still emitted with just its
/// selector. NEVER throws (sister to the semantics walk's [_globalBbox] null-on-quirk).
List<num>? _widgetBbox(Element element) {
  try {
    final RenderObject? ro = element.renderObject;
    if (ro is! RenderBox || !ro.attached || !ro.hasSize) return null;
    final Offset topLeft = ro.localToGlobal(Offset.zero);
    final Size size = ro.size;
    final List<num> rect = <num>[topLeft.dx, topLeft.dy, size.width, size.height];
    if (rect.any((num n) => !n.isFinite)) return null;
    return rect;
  } catch (_) {
    return null;
  }
}

/// Walk the WIDGET tree (Tier-1 key-derivation) and append a key-derived element per
/// interactive/display widget bearing a `ValueKey<String>` whose value is not already
/// emitted by the semantics walk. Emits `{identifier: <key value>, source: 'key',
/// role, bbox?}` so the TS mapper routes it to the `key` source. [emittedSelectors]
/// holds the selector-strings the semantics walk already wrote (semantics-wins dedup)
/// and is extended in place so a key value is never double-counted within this screen.
/// GENERIC: derives from WHATEVER `ValueKey<String>`s the app has; zero app knowledge.
void _walkKeys(
  WidgetTester tester,
  Set<String> emittedSelectors,
  List<Map<String, Object?>> out,
) {
  // skipOffstage:true (the finder default, pinned explicitly) EXCLUDES offstage
  // subtrees — a covered route kept by Navigator (maintainState), an inactive
  // IndexedStack/TabBarView body, etc. `tester.allElements` would include those, so a
  // key from a PREVIOUS screen could leak into the screen being recorded now, breaking
  // the per-screen grounding contract + downstream reachability. This matches the
  // semantics tree's natural onstage scoping (the semantics walk never sees offstage
  // nodes). Onstage-only key emission is proven by the offstage-exclusion regression
  // in grounding_key_test.dart.
  final Iterable<Element> keyedElements = tester.elementList(
    find.byElementPredicate((Element e) => e.widget.key is ValueKey, skipOffstage: true),
  );
  for (final Element element in keyedElements) {
    final Key? key = element.widget.key;
    // Only stable String-valued ValueKeys yield a reliable selector. GlobalKey /
    // ObjectKey / numeric or positional ValueKeys are skipped (a positional key is
    // not a stable re-find locator) — they fall through to a future tier, never a
    // flaky selector.
    if (key is! ValueKey) continue;
    final Object? value = key.value;
    if (value is! String || value.trim().isEmpty) continue;
    // semantics-wins dedup: if the same string was already emitted (semantics walk
    // OR an earlier keyed widget), skip — never double-count one selector.
    if (!emittedSelectors.add(value)) continue;
    final List<num>? bbox = _widgetBbox(element);
    out.add(<String, Object?>{
      'identifier': value,
      'source': 'key',
      'role': _keyRoleFor(element.widget),
      if (bbox != null) 'bbox': bbox,
    });
  }
}

/// Accumulate a node's global rect from the inherited (root→parent) transform and
/// the node's own transform. Best-effort: returns null when no finite rect resolves.
List<num>? _globalBbox(SemanticsNode node, Matrix4 inherited) {
  final Matrix4 nodeTransform = node.transform ?? Matrix4.identity();
  final Matrix4 global = inherited.clone()..multiply(nodeTransform);
  final Rect localRect = node.rect;
  final Rect r = MatrixUtils.transformRect(global, localRect);
  if (!r.isFinite) return null;
  return <num>[r.left, r.top, r.width, r.height];
}

/// Walk the semantics subtree rooted at [node], appending one element per node that
/// carries a non-empty `identifier` (the code↔UI link). Threads the accumulated
/// transform so each element's bbox is in global logical px.
void _walk(
  SemanticsNode node,
  Matrix4 inherited,
  List<Map<String, Object?>> out,
) {
  final SemanticsData data = node.getSemanticsData();
  final Matrix4 nodeTransform = node.transform ?? Matrix4.identity();
  final Matrix4 childInherited = inherited.clone()..multiply(nodeTransform);

  final String identifier = data.identifier;
  if (identifier.isNotEmpty) {
    final List<num>? bbox = _globalBbox(node, inherited);
    out.add(<String, Object?>{
      'identifier': identifier,
      if (data.label.isNotEmpty) 'label': data.label,
      'role': _roleFor(data),
      if (bbox != null) 'bbox': bbox,
    });
  }

  node.visitChildren((SemanticsNode child) {
    _walk(child, childInherited, out);
    return true;
  });
}

/// Records one screen's grounding crawl for [screenLabel] from the current pumped
/// semantics tree. Call after `tester.ensureSemantics()` + the screen has settled.
///
/// Returns the number of identifier-bearing elements written (0 is valid — a screen
/// with no annotated widgets contributes no grounding facts; the mapper is empty-safe).
Future<int> recordGrounding(
  WidgetTester tester,
  String screenLabel,
) async {
  // codex-0 P2: a blank/whitespace screen label is silently DISCARDED by the TS
  // mapper (`groundUiFromCrawl` trims + skips empty screens), so writing one here
  // produces a "successful" crawl file the consumer throws away — producer and
  // consumer disagree on the same contract field. Fail loudly at the producer.
  if (screenLabel.trim().isEmpty) {
    fail('musa_qa_grounding: blank/whitespace screen label — screen labels must be '
        'non-empty (the TS mapper trims + discards them, so this would silently '
        'produce an unconsumed grounding file).');
  }
  if (!_recordedScreens.add(screenLabel)) {
    fail('musa_qa_grounding: duplicate screen "$screenLabel" — screen labels must '
        'be unique per crawl run (they anchor every grounding fact).');
  }
  final fileName = _sanitizeLabel(screenLabel);
  if (!_recordedFileNames.add(fileName)) {
    fail('musa_qa_grounding: screen "$screenLabel" sanitizes to "$fileName.json" '
        'which a DIFFERENT screen already wrote this run — rename one so grounding '
        'files cannot silently overwrite.');
  }

  final SemanticsOwner? owner =
      tester.binding.pipelineOwner.semanticsOwner;
  if (owner == null) {
    fail('musa_qa_grounding: semantics not enabled — call '
        'tester.ensureSemantics() before recordGrounding("$screenLabel").');
  }
  final SemanticsNode? root = owner.rootSemanticsNode;

  final List<Map<String, Object?>> elements = <Map<String, Object?>>[];
  if (root != null) {
    _walk(root, Matrix4.identity(), elements);
  }
  // Tier-1 key-derivation: merge key-derived elements from the WIDGET tree (semantics
  // walk runs FIRST so its identifiers win the dedup — semantics is the stronger
  // code↔UI link). A keyed app with ZERO semantics still contributes grounding here.
  final Set<String> emittedSelectors = <String>{
    for (final Map<String, Object?> e in elements)
      if (e['identifier'] is String) e['identifier']! as String,
  };
  _walkKeys(tester, emittedSelectors, elements);

  final dir = groundingDir();
  dir.createSync(recursive: true);
  final file = File('${dir.path}/$fileName.json');
  file.writeAsStringSync(
    const JsonEncoder.withIndent('  ').convert(<String, Object?>{
      'schema_version': musaQaGroundingSchemaVersion,
      'screen': screenLabel,
      'elements': elements,
    }),
  );
  return elements.length;
}

/// The closed set of neutral interaction kinds the TS mapper accepts
/// (`UICrawlTransition.actionType`). A value outside this set would be silently
/// coerced to `tap` by the consumer's runtime-narrowing, so the producer rejects
/// it loudly instead (producer↔consumer contract agreement, sister to the blank
/// screen-label guard in [recordGrounding]).
const Set<String> _transitionActionTypes = <String>{'tap', 'input', 'other'};

/// Records that interacting with [selector] on [fromScreen] drove the app to
/// [toScreen] — one directed edge of the UI Transition Graph (B2). The edge is
/// appended to [fromScreen]'s already-written grounding JSON; the TS
/// `groundScreenTransitionsFromCrawl` flattens every screen's `transitions[]` into
/// `(fromScreen, selector, toScreen)` edges so the choreography validator can reject
/// an assert on a screen the plan's interacts cannot reach.
///
/// The FROM screen is EXPLICIT (not an implicit "current screen") — so recording
/// order is irrelevant and no cross-test global can leak a stale origin. The only
/// requirement is that [fromScreen] was already recorded via [recordGrounding] (its
/// JSON + grounded elements must exist). Typical flow:
/// ```dart
/// await recordGrounding(tester, 'ItemListScreen');     // record the from-screen
/// await tester.tap(find.bySemanticsIdentifier('redeem_button'));
/// await tester.pumpAndSettle();
/// await recordTransition(
///     fromScreen: 'ItemListScreen', selector: 'redeem_button', toScreen: 'TenderScreen');
/// await recordGrounding(tester, 'TenderScreen');        // record the destination
/// ```
///
/// GENERIC: the recorder has ZERO knowledge of any app's screens or navigation — it
/// records WHATEVER the test drove. Identical edges are deduped (a re-visited screen
/// re-recording the same transition does not double-emit). Fails loudly on a contract
/// violation (blank fromScreen/selector/toScreen, unknown actionType, a from-screen
/// whose grounding file is missing, OR a selector that is not a grounded element on
/// [fromScreen] — a typo that would otherwise inject a FALSE reachability edge under
/// the SOUND validator) rather than writing a record the TS mapper would mis-trust.
Future<void> recordTransition({
  required String fromScreen,
  required String selector,
  required String toScreen,
  String actionType = 'tap',
}) async {
  if (fromScreen.trim().isEmpty || selector.trim().isEmpty || toScreen.trim().isEmpty) {
    fail('musa_qa_grounding: recordTransition needs a non-empty fromScreen, selector '
        'AND toScreen (the TS mapper trims + discards empty edges, so this would '
        'silently produce an unconsumed transition). got fromScreen="$fromScreen" '
        'selector="$selector" toScreen="$toScreen".');
  }
  if (!_transitionActionTypes.contains(actionType)) {
    fail('musa_qa_grounding: recordTransition actionType "$actionType" is not one of '
        '${_transitionActionTypes.toList()} — the TS mapper would coerce it to "tap"; '
        'pass a supported kind explicitly.');
  }

  final dir = groundingDir();
  final fileName = _sanitizeLabel(fromScreen);
  final file = File('${dir.path}/$fileName.json');
  if (!file.existsSync()) {
    fail('musa_qa_grounding: recordTransition FROM "$fromScreen" but its grounding file '
        '"$fileName.json" does not exist — record the from-screen with recordGrounding '
        'before recording its outgoing transitions.');
  }

  final decoded = jsonDecode(file.readAsStringSync());
  if (decoded is! Map<String, Object?>) {
    fail('musa_qa_grounding: grounding file "$fileName.json" is not a JSON object.');
  }
  // The selector must be a grounded element on the from-screen (you tapped it there).
  // A selector absent from the from-screen's elements is a typo / ungrounded control
  // that would inject a FALSE reachability edge under the SOUND validator — fail loud.
  final elementsRaw = decoded['elements'];
  final bool grounded = elementsRaw is List &&
      elementsRaw.any((e) => e is Map && e['identifier'] == selector);
  if (!grounded) {
    fail('musa_qa_grounding: recordTransition selector "$selector" is not a grounded '
        'element on "$fromScreen" — the transition selector must be one of the screen\'s '
        'recorded identifiers (it was tapped there); a non-grounded selector would inject '
        'a false reachability edge. Record the element first or fix the selector.');
  }
  final raw = decoded['transitions'];
  final List<Object?> transitions =
      raw is List ? List<Object?>.from(raw) : <Object?>[];

  // Dedup fully-identical edges (a re-visited screen re-recording the same transition).
  final bool dup = transitions.any((t) =>
      t is Map &&
      t['selector'] == selector &&
      t['toScreen'] == toScreen &&
      (t['actionType'] ?? 'tap') == actionType);
  if (!dup) {
    transitions.add(<String, Object?>{
      'selector': selector,
      'toScreen': toScreen,
      'actionType': actionType,
    });
  }
  decoded['transitions'] = transitions;
  file.writeAsStringSync(
    const JsonEncoder.withIndent('  ').convert(decoded),
  );
}

/// The closed set of neutral wall kinds the TS mapper accepts
/// (`UICrawlWall.kind`). A value outside this set would be silently dropped by
/// the consumer's runtime-narrowing, so the producer rejects it loudly instead
/// (producer↔consumer contract agreement, sister to [_transitionActionTypes]).
const Set<String> _wallKinds = <String>{
  'snackbar_warning',
  'route_redirect',
  'overlay_block',
};

/// Records that interacting with [selector] on [fromScreen] hit a PRECONDITION
/// WALL — a blocking snackbar/warning, a redirect, or a blocking overlay —
/// instead of driving the app to a new screen (Precondition-Aware Crawl PR-1,
/// the deterministic "the crawl hit a wall" signal). The wall is appended to
/// [fromScreen]'s already-written grounding JSON as a `walls[]` entry (sister
/// shape to [recordTransition]'s `transitions[]`), flattened by the TS
/// `groundWallsFromCrawl`.
///
/// Same explicit-from-screen contract as [recordTransition]: [fromScreen] must
/// already be recorded via [recordGrounding], and [selector] must be one of its
/// grounded elements (it was tapped there) — a typo'd selector would otherwise
/// inject a false wall fact, so this fails loud on a contract violation (blank
/// fromScreen/selector, unknown kind, missing from-screen file, or an
/// ungrounded selector) rather than writing a record the TS mapper would
/// mis-trust. Identical (selector, kind) walls are deduped.
Future<void> recordWall({
  required String fromScreen,
  required String selector,
  String kind = 'snackbar_warning',
}) async {
  if (fromScreen.trim().isEmpty || selector.trim().isEmpty) {
    fail('musa_qa_grounding: recordWall needs a non-empty fromScreen AND selector '
        '(the TS mapper trims + discards empty walls, so this would silently '
        'produce an unconsumed wall). got fromScreen="$fromScreen" selector="$selector".');
  }
  if (!_wallKinds.contains(kind)) {
    fail('musa_qa_grounding: recordWall kind "$kind" is not one of '
        '${_wallKinds.toList()} — the TS mapper would drop it; pass a supported '
        'kind explicitly.');
  }

  final dir = groundingDir();
  final fileName = _sanitizeLabel(fromScreen);
  final file = File('${dir.path}/$fileName.json');
  if (!file.existsSync()) {
    fail('musa_qa_grounding: recordWall FROM "$fromScreen" but its grounding file '
        '"$fileName.json" does not exist — record the from-screen with recordGrounding '
        'before recording its walls.');
  }

  final decoded = jsonDecode(file.readAsStringSync());
  if (decoded is! Map<String, Object?>) {
    fail('musa_qa_grounding: grounding file "$fileName.json" is not a JSON object.');
  }
  // The selector must be a grounded element on the from-screen (you tapped it there).
  // A selector absent from the from-screen's elements is a typo / ungrounded control
  // that would inject a FALSE wall fact — fail loud (sister to recordTransition).
  final elementsRaw = decoded['elements'];
  final bool grounded = elementsRaw is List &&
      elementsRaw.any((e) => e is Map && e['identifier'] == selector);
  if (!grounded) {
    fail('musa_qa_grounding: recordWall selector "$selector" is not a grounded '
        'element on "$fromScreen" — the wall selector must be one of the screen\'s '
        'recorded identifiers (it was tapped there); a non-grounded selector would '
        'inject a false wall fact. Record the element first or fix the selector.');
  }
  final raw = decoded['walls'];
  final List<Object?> walls = raw is List ? List<Object?>.from(raw) : <Object?>[];

  // Dedup fully-identical walls (a re-visited screen re-recording the same wall).
  final bool dup =
      walls.any((w) => w is Map && w['selector'] == selector && w['kind'] == kind);
  if (!dup) {
    walls.add(<String, Object?>{'selector': selector, 'kind': kind});
  }
  decoded['walls'] = walls;
  file.writeAsStringSync(
    const JsonEncoder.withIndent('  ').convert(decoded),
  );
}
