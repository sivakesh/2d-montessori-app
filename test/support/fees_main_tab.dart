import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:montessori_app/modules/fees/models/fee_category.dart';

/// Opens one of the Fees screen's two main tabs (Monthly Fees is the
/// default). Tests whose records are Term or One-time fees open Term &
/// One-time Fees first, then exercise the screen exactly as before.
Future<void> openFeesMainTab(WidgetTester tester, FeeCategory tab) async {
  final button = find.byKey(Key(tab == FeeCategory.monthly ? 'fees-main-tab-monthly' : 'fees-main-tab-term'));
  await tester.ensureVisible(button);
  await tester.pumpAndSettle();
  await tester.tap(button);
  await tester.pumpAndSettle();
}
