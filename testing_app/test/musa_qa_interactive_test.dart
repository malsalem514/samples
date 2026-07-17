// Copyright 2026 The Flutter team. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'support/musa_qa_interactive_testing_app.dart';

void main() {
  final planPath = Platform.environment['MUSA_QA_INTERACTIVE_PLAN'];
  final resultPath = Platform.environment['MUSA_QA_INTERACTIVE_RESULT'];
  final isUnconfigured = planPath == null && resultPath == null;

  testWidgets(
    'runs one bound Musa QA interactive replay',
    runTestingAppInteractiveFromEnvironment,
    skip: isUnconfigured,
  );
}
