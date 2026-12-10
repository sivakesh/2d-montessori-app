// Fees dashboard: two main tabs — Term & One-time Fees and Monthly Fees
// (the default). Categories are derived from the existing records (nothing
// stored or migrated); Monthly keeps its month grouping (current month
// first, then the others newest first, then Month not recorded); Term &
// One-time Fees filter by type (Term, One-time, Mixed) and search by
// structure name; both filter by payment status; Outstanding and the number
// of students with a balance are separate; receipts with no linked
// assignment are listed as Unlinked Receipts, in no category.
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:firebase_storage_mocks/firebase_storage_mocks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:montessori_app/modules/admin/settings/data/academic_year_service.dart';
import 'package:montessori_app/modules/admin/settings/models/school_settings_model.dart';
import 'package:montessori_app/modules/admin/settings/providers/academic_year_provider.dart';
import 'package:montessori_app/modules/fees/models/fee_category.dart';
import 'package:montessori_app/modules/fees/models/fee_component_model.dart';
import 'package:montessori_app/modules/fees/models/fee_list_filter.dart';
import 'package:montessori_app/modules/fees/models/fee_overview.dart';
import 'package:montessori_app/modules/fees/models/fee_receipt_model.dart';
import 'package:montessori_app/modules/fees/models/fee_report.dart' show FeePaymentStatus;
import 'package:montessori_app/modules/fees/models/fee_structure_model.dart';
import 'package:montessori_app/modules/fees/models/student_fee_assignment_model.dart';
import 'package:montessori_app/modules/fees/services/fee_service.dart';
import 'package:montessori_app/modules/fees/ui/admin_fees_screen.dart';
import 'package:montessori_app/modules/finance/services/finance_service.dart';

import 'support/buffered_transaction_firestore.dart';
import 'support/fees_main_tab.dart';

StudentFeeAssignmentModel _a(String id, {String structure = 's', String month = '', String student = 'st', double payable = 1000, double paid = 0, double? balance, String status = ''}) =>
    StudentFeeAssignmentModel.fromMap(id, {
      'feeStructureId': structure, 'feeMonth': month, 'studentId': student, 'payableAmount': payable, 'totalFee': payable, 'paidAmount': paid,
      'balanceAmount': balance ?? payable - paid, 'status': status,
    });

FeeStructureModel _s(String id, List<String> frequencies) => FeeStructureModel.fromMap(id, {
      'name': id, 'components': [for (final f in frequencies) FeeComponentModel(name: f, amount: 100, frequency: f, isOptional: false).toMap()],
    });

FeeReceiptModel _r(String id, String assignmentId, double amount, {DateTime? on, String student = 'st'}) =>
    FeeReceiptModel.fromMap(id, {'assignmentId': assignmentId, 'studentId': student, 'amount': amount, 'paymentDate': on});

void main() {
  group('categories, fee types and payment status (derived, nothing stored)', () {
    test('Monthly: a fee month, or a Monthly structure (an older one with no month); everything else is Term & One-time', () {
      const monthly = {'care'};
      expect(FeeCategory.of(_a('1', structure: 'care', month: '2026-06'), monthly), FeeCategory.monthly);
      expect(FeeCategory.of(_a('2', structure: 'care'), monthly), FeeCategory.monthly, reason: 'Month not recorded');
      expect(FeeCategory.of(_a('3', structure: 'other', month: '2026-06'), monthly), FeeCategory.monthly, reason: 'a recorded month');
      expect(FeeCategory.of(_a('4', structure: 'term'), monthly), FeeCategory.termAndOneTime);
      expect(FeeCategory.of(_a('5', structure: 'mixed'), monthly), FeeCategory.termAndOneTime, reason: 'mixed structures are not monthly (as before)');
      expect(FeeCategory.of(_a('6', structure: 'deleted'), monthly), FeeCategory.termAndOneTime, reason: 'a structure not known to be Monthly');
    });

    test('fee type from the stored component frequencies; Admission/Annual/Registration are names, not types', () {
      expect(FeeType.ofStructure(_s('a', ['monthly'])), FeeType.monthly);
      expect(FeeType.ofStructure(_s('b', ['term', 'term'])), FeeType.term);
      expect(FeeType.ofStructure(_s('Admission Fee', ['oneTime'])), FeeType.oneTime);
      expect(FeeType.ofStructure(_s('d', ['monthly', 'oneTime'])), FeeType.mixed);
      expect(FeeType.ofStructure(_s('e', ['term', 'oneTime'])), FeeType.mixed);
      expect(FeeType.ofStructure(_s('f', [])), FeeType.none);
      expect(FeeType.ofStructure(_s('g', ['legacyValue'])), FeeType.oneTime, reason: 'read as one-time, as FeeComponentModel does');
    });

    test('payment status: the Reports rule, in paise; cancelled has none', () {
      expect(feeAssignmentPaymentStatus(_a('p', paid: 1000)), FeePaymentStatus.paid);
      expect(feeAssignmentPaymentStatus(_a('q', paid: 400)), FeePaymentStatus.partial);
      expect(feeAssignmentPaymentStatus(_a('r')), FeePaymentStatus.unpaid);
      expect(feeAssignmentPaymentStatus(_a('s', paid: 999.996, balance: 0.004)), FeePaymentStatus.paid, reason: 'less than a paisa outstanding');
      expect(feeAssignmentPaymentStatus(_a('t', payable: 0, balance: 0)), FeePaymentStatus.paid, reason: 'discounted to nothing');
      expect(feeAssignmentPaymentStatus(_a('u', status: 'cancelled')), isNull);
    });
  });

  group('FeeListFilter scope', () {
    final assignments = [
      _a('m1', structure: 'care', month: '2026-06', paid: 1000),
      _a('m2', structure: 'care', month: '2026-07', paid: 300),
      _a('t1', structure: 'term'),
      _a('o1', structure: 'once', paid: 500),
      _a('x1', structure: 'mixed', paid: 100),
    ];
    final types = FeeType.byStructure([_s('care', ['monthly']), _s('term', ['term']), _s('once', ['oneTime']), _s('mixed', ['monthly', 'oneTime'])]);
    List<String> ids(FeeListFilter f) => [for (final a in assignments) if (f.matchesAssignment(a)) a.id];

    test('unset, every existing use behaves exactly as before', () {
      expect(ids(const FeeListFilter(monthlyStructureIds: {'care'})), ['m1', 'm2', 't1', 'o1', 'x1']);
      expect(ids(const FeeListFilter(feeMonth: '2026-06', monthlyStructureIds: {'care'})), ['m1', 't1', 'o1', 'x1'], reason: 'the old month rule');
    });

    test('category, fee type and payment status narrow the same assignments', () {
      FeeListFilter f({FeeCategory? c, FeeType? t, FeePaymentStatus? p, String? month}) =>
          FeeListFilter(monthlyStructureIds: const {'care'}, structureFeeTypes: types, category: c, feeType: t, paymentStatus: p, feeMonth: month);
      expect(ids(f(c: FeeCategory.monthly)), ['m1', 'm2']);
      expect(ids(f(c: FeeCategory.monthly, month: '2026-06')), ['m1']);
      expect(ids(f(c: FeeCategory.termAndOneTime)), ['t1', 'o1', 'x1']);
      expect(ids(f(c: FeeCategory.termAndOneTime, t: FeeType.term)), ['t1']);
      expect(ids(f(c: FeeCategory.termAndOneTime, t: FeeType.oneTime)), ['o1']);
      expect(ids(f(c: FeeCategory.termAndOneTime, t: FeeType.mixed)), ['x1']);
      expect(ids(f(c: FeeCategory.termAndOneTime, p: FeePaymentStatus.unpaid)), ['t1']);
      expect(ids(f(c: FeeCategory.termAndOneTime, p: FeePaymentStatus.partial)), ['o1', 'x1'], reason: '500 of 1000, and 100 of 1000');
      expect(ids(f(c: FeeCategory.monthly, p: FeePaymentStatus.paid)), ['m1']);
    });

    test('receipts follow their assignment; an unlinked receipt is in no category or status', () {
      final f = FeeListFilter(monthlyStructureIds: const {'care'}, category: FeeCategory.monthly);
      expect(f.matchesReceipt(_r('r1', 'm1', 100), assignments.first), isTrue);
      expect(f.matchesReceipt(_r('r2', 't1', 100), assignments[2]), isFalse);
      expect(f.matchesReceipt(_r('r3', 'gone', 100), null), isFalse);
      expect(const FeeListFilter(paymentStatus: FeePaymentStatus.paid).matchesReceipt(_r('r3', 'gone', 100), null), isFalse);
      expect(const FeeListFilter().matchesReceipt(_r('r3', 'gone', 100), null), isTrue, reason: 'unchanged without a scope');
    });
  });

  group('FeeOverview per tab', () {
    final today = DateTime(2026, 6, 20);
    final assignments = [
      _a('m1', structure: 'care', month: '2026-06', student: 'anu', payable: 3000, paid: 1000), // partial, two payments below
      _a('m2', structure: 'care', month: '2026-07', student: 'anu', payable: 3000),
      _a('m3', structure: 'care', month: '2026-06', student: 'bala', payable: 3000, paid: 3000),
      _a('t1', structure: 'term', student: 'dev', payable: 8000, paid: 2000),
      _a('t2', structure: 'term', student: 'dev', payable: 500, status: 'cancelled'),
    ];
    final receipts = [
      _r('r1', 'm1', 600, on: today, student: 'anu'),
      _r('r2', 'm1', 400, on: DateTime(2026, 6, 1), student: 'anu'),
      _r('r3', 'm3', 3000, on: today, student: 'bala'),
      _r('r4', 't1', 2000, on: today, student: 'dev'),
      _r('r5', 'gone', 50, on: today, student: 'anu'),
    ];
    FeeOverview of(FeeCategory? c) => FeeOverview.of(
        assignments: assignments, receipts: receipts, filter: FeeListFilter(monthlyStructureIds: const {'care'}, category: c), today: today);

    test('each tab its own totals; together the whole, every payment counted once (partial payments included)', () {
      final monthly = of(FeeCategory.monthly), term = of(FeeCategory.termAndOneTime), all = of(null);
      expect([monthly.totalExpected, monthly.totalCollected, monthly.outstanding], [9000, 4000, 5000]);
      expect([term.totalExpected, term.totalCollected, term.outstanding], [8500, 2000, 6500]);
      expect(monthly.totalExpected + term.totalExpected, all.totalExpected);
      expect(monthly.totalCollected + term.totalCollected, all.totalCollected);
      expect(monthly.outstanding + term.outstanding, all.outstanding);
    });

    test('Students with a Balance: distinct students unpaid or partly paid, cancelled excluded; separate from Outstanding', () {
      expect(of(FeeCategory.monthly).studentsWithBalance, 1, reason: 'Anu twice (June partial, July unpaid); Bala paid');
      expect(of(FeeCategory.termAndOneTime).studentsWithBalance, 1, reason: 'Dev (the cancelled fee is not counted)');
      expect(of(null).studentsWithBalance, 2);
      expect(of(FeeCategory.monthly).outstanding, 5000);
    });

    test('Today’s Collection is all money received today, in either tab (unlinked receipts included)', () {
      expect(of(FeeCategory.monthly).todayCollection, 5650);
      expect(of(FeeCategory.termAndOneTime).todayCollection, 5650);
      expect(of(null).todayCollection, 5650);
    });
  });

  test('isolation: each school’s project holds only its own fees', () async {
    final schoolA = FakeFirebaseFirestore(), schoolB = FakeFirebaseFirestore();
    FeeService fees(FakeFirebaseFirestore db) => FeeService(firestore: db, auth: MockFirebaseAuth(), storage: MockFirebaseStorage());
    await schoolA.collection('student_fee_assignments').doc('a').set({'studentId': 's1', 'feeStructureId': 'care', 'feeMonth': '2026-06', 'payableAmount': 100, 'balanceAmount': 100});
    expect((await fees(schoolA).getAssignments()).map((a) => a.id), ['a']);
    expect(await fees(schoolB).getAssignments(), isEmpty);
  });

  group('the Fees screen', () {
    late BufferedTransactionFirestore firestore;
    late FeeService fees;
    late Map<String, String> ids;

    setUp(() async {
      firestore = BufferedTransactionFirestore();
      final auth = MockFirebaseAuth();
      final finance = FinanceService(firestore: firestore, auth: auth);
      await finance.ensureDefaults();
      fees = FeeService(firestore: firestore, auth: auth, storage: MockFirebaseStorage(), financeService: finance);
      final year = await AcademicYearService(firestore: firestore).createAcademicYear(schoolId: kDefaultSchoolId, requesterRole: 'admin', name: '2026-2027',
          startDate: DateTime(2026, 4, 1), endDate: DateTime(2027, 3, 31), createdBy: 'admin-1', setAsCurrent: true);
      await firestore.collection('classes').doc('c1').set({'name': 'Mont 1', 'isActive': true});
      for (final (id, name) in [('s1', 'Anu'), ('s2', 'Bala'), ('s3', 'Chitra'), ('s4', 'Dev')]) {
        await firestore.collection('students').doc(id).set({'name': name, 'admissionNo': 'ADM-$id', 'classId': 'c1', 'isActive': true});
      }
      Future<void> structure(String id, String name, List<String> frequencies) => firestore.collection('fee_structures').doc(id).set({
            'name': name, 'description': '', 'totalAmount': 1000, 'academicYear': '2026-2027', 'academicYearId': year, 'isActive': true, 'createdBy': 't', 'createdAt': DateTime(2026, 1, 1),
            'components': [for (final f in frequencies) FeeComponentModel(name: '$name $f', amount: 1000, frequency: f, termName: f == 'term' ? 'Term 1' : null, isOptional: false).toMap()],
          });
      await structure('care', 'Day Care', ['monthly']);
      await structure('term', 'Term Fees', ['term']);
      await structure('admission', 'Admission Fee', ['oneTime']);
      await structure('annual', 'Annual Fee', ['term']);
      await structure('mixed', 'Care Plus Kit', ['monthly', 'oneTime']);
      Future<String> assign(String student, String name, String structure, String structureName, double total, {String? month}) async => (await fees.assignFee({
            'studentId': student, 'studentName': name, 'admissionNo': 'ADM-$student', 'classId': 'c1', 'className': 'Mont 1', 'feeStructureId': structure,
            'feeStructureName': structureName, 'academicYearId': year, 'academicYear': '2026-2027', 'totalFee': total, 'discountAmount': 0, 'payableAmount': total,
            'paidAmount': 0, 'balanceAmount': total, 'status': 'unpaid', 'feeMonth': ?month, 'dueDate': DateTime(2026, 6, 10),
          }))!;
      ids = {
        'anu-jun': await assign('s1', 'Anu', 'care', 'Day Care', 3000, month: '2026-06'),
        'bala-jun': await assign('s2', 'Bala', 'care', 'Day Care', 3000, month: '2026-06'),
        'anu-jul': await assign('s1', 'Anu', 'care', 'Day Care', 3000, month: '2026-07'),
        'chitra-may': await assign('s3', 'Chitra', 'care', 'Day Care', 3000, month: '2026-05'),
        'dev-term': await assign('s4', 'Dev', 'term', 'Term Fees', 8000),
        'dev-admission': await assign('s4', 'Dev', 'admission', 'Admission Fee', 1500),
        'dev-annual': await assign('s4', 'Dev', 'annual', 'Annual Fee', 2000),
        'dev-mixed': await assign('s4', 'Dev', 'mixed', 'Care Plus Kit', 1600),
      };
      // An older Monthly assignment with no month recorded.
      ids['legacy'] = (await firestore.collection('student_fee_assignments').add({
        'studentId': 's3', 'studentName': 'Chitra', 'classId': 'c1', 'className': 'Mont 1', 'feeStructureId': 'care', 'feeStructureName': 'Day Care',
        'academicYearId': year, 'academicYear': '2026-2027', 'totalFee': 3000, 'payableAmount': 3000, 'paidAmount': 0, 'balanceAmount': 3000, 'status': 'unpaid',
      })).id;
      Future<void> collect(String id, double amount) => fees.collectFee(assignmentId: id, amount: amount, paymentDate: DateTime(2026, 6, 8), paymentMode: 'cash', referenceNo: '', remarks: '');
      await collect(ids['anu-jun']!, 1000); // two partial payments
      await collect(ids['anu-jun']!, 500);
      await collect(ids['bala-jun']!, 3000);
      await collect(ids['dev-admission']!, 1500);
      await collect(ids['dev-term']!, 2000);
      // A receipt whose assignment is gone.
      await firestore.collection('fee_receipts').add({'receiptNo': 'ORPHAN-1', 'studentId': 's1', 'studentName': 'Anu', 'feeStructureName': 'Day Care', 'amount': 99, 'paymentMode': 'cash'});
    });

    Finder key(String k) => find.byKey(Key(k));

    Future<void> pumpFees(WidgetTester tester, {Size size = const Size(1400, 3400)}) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(ProviderScope(
        overrides: [academicYearServiceProvider.overrideWithValue(AcademicYearService(firestore: firestore))],
        child: MaterialApp(home: AdminFeesScreen(service: fees, clock: () => DateTime(2026, 6, 20))),
      ));
      await tester.pumpAndSettle();
    }

    Future<void> tap(WidgetTester tester, Finder f) async {
      await tester.ensureVisible(f);
      await tester.pumpAndSettle();
      await tester.tap(f);
      await tester.pumpAndSettle();
    }

    Future<void> secondary(WidgetTester tester, String name) => tap(tester, find.descendant(of: key('fees-secondary-tabs'), matching: find.widgetWithText(ChoiceChip, name)));

    List<String> headings(WidgetTester tester, String list) {
      final found = find.byWidgetPredicate((w) => w.key is ValueKey<String> && (w.key! as ValueKey<String>).value.startsWith('fees-$list-section-') && !(w.key! as ValueKey<String>).value.contains('-empty-'));
      final els = found.evaluate().toList()..sort((a, b) => tester.getTopLeft(find.byWidget(a.widget)).dy.compareTo(tester.getTopLeft(find.byWidget(b.widget)).dy));
      return [for (final e in els) tester.widget<Text>(find.descendant(of: find.byWidget(e.widget), matching: find.byType(Text))).data!];
    }

    bool listed(String id) => key('collection-view-details-$id').evaluate().isNotEmpty;
    String card(WidgetTester tester, String k) => tester.widget<Text>(find.descendant(of: key('fees-overview-$k'), matching: find.byType(Text)).at(1)).data!;
    bool tabSelected(WidgetTester tester, String k) => tester.widget<Semantics>(find.descendant(of: key(k), matching: find.byType(Semantics)).first).properties.selected!;

    testWidgets('Monthly Fees opens first: current month, the other months newest first, then Month not recorded', (tester) async {
      await pumpFees(tester);
      expect(tabSelected(tester, 'fees-main-tab-monthly'), isTrue);
      expect(tabSelected(tester, 'fees-main-tab-term'), isFalse);
      expect(headings(tester, 'collections'), ['June 2026 – Current Month', 'July 2026', 'May 2026', 'Month not recorded']);
      for (final id in ['anu-jun', 'bala-jun', 'anu-jul', 'chitra-may', 'legacy']) {
        expect(listed(ids[id]!), isTrue, reason: id);
      }
      for (final id in ['dev-term', 'dev-admission', 'dev-annual', 'dev-mixed']) {
        expect(listed(ids[id]!), isFalse, reason: id);
      }
      expect(key('fees-filter-month'), findsOneWidget, reason: 'Fee Month filter on Monthly Fees');
      expect(key('fees-type-all'), findsNothing, reason: 'fee type is Term & One-time only');
    });

    testWidgets('Term & One-time Fees: every term and one-time fee; type filter All, Term, One-time, Mixed; search by structure name', (tester) async {
      await pumpFees(tester);
      await openFeesMainTab(tester, FeeCategory.termAndOneTime);
      expect(headings(tester, 'collections'), ['Term and One-time Fees']);
      expect(key('fees-filter-month'), findsNothing, reason: 'no fee month here');
      expect(key('fees-type-note'), findsOneWidget);
      List<String> shown() => [for (final id in ['dev-term', 'dev-admission', 'dev-annual', 'dev-mixed', 'anu-jun']) if (listed(ids[id]!)) id];
      expect(shown(), ['dev-term', 'dev-admission', 'dev-annual', 'dev-mixed']);
      await tap(tester, key('fees-type-term'));
      expect(shown(), ['dev-term', 'dev-annual'], reason: 'Annual Fee is a term structure');
      await tap(tester, key('fees-type-oneTime'));
      expect(shown(), ['dev-admission']);
      await tap(tester, key('fees-type-mixed'));
      expect(shown(), ['dev-mixed']);
      await tap(tester, key('fees-type-all'));
      await tester.enterText(key('fees-collections-search'), 'admission');
      await tester.pumpAndSettle();
      expect(shown(), ['dev-admission'], reason: 'Admission is a structure name');
      await tester.enterText(key('fees-collections-search'), 'annual');
      await tester.pumpAndSettle();
      expect(shown(), ['dev-annual']);
    });

    testWidgets('payment status filter on both tabs: Paid, Partially paid, Pending', (tester) async {
      await pumpFees(tester);
      List<String> shown(List<String> of) => [for (final id in of) if (listed(ids[id]!)) id];
      const monthlyIds = ['anu-jun', 'bala-jun', 'anu-jul', 'chitra-may', 'legacy'];
      await tap(tester, key('fees-payment-status-paid'));
      expect(shown(monthlyIds), ['bala-jun']);
      await tap(tester, key('fees-payment-status-partial'));
      expect(shown(monthlyIds), ['anu-jun'], reason: 'two partial payments, one assignment');
      await tap(tester, key('fees-payment-status-unpaid'));
      expect(shown(monthlyIds), ['anu-jul', 'chitra-may', 'legacy']);
      await openFeesMainTab(tester, FeeCategory.termAndOneTime);
      expect(shown(['dev-term', 'dev-admission', 'dev-annual', 'dev-mixed']), ['dev-annual', 'dev-mixed'], reason: 'the status filter carries across tabs');
      await tap(tester, key('fees-payment-status-all'));
      expect(shown(['dev-term', 'dev-admission', 'dev-annual', 'dev-mixed']), ['dev-term', 'dev-admission', 'dev-annual', 'dev-mixed']);
    });

    testWidgets('overview per tab: Outstanding and Students with a Balance are separate; together the whole', (tester) async {
      await pumpFees(tester);
      // Monthly: 4 × 3000 + legacy 3000; collected 1500 + 3000.
      expect([card(tester, 'expected'), card(tester, 'collected'), card(tester, 'outstanding')], ['₹15,000', '₹4,500', '₹10,500']);
      expect(card(tester, 'students-balance'), '2', reason: 'Anu (partial and unpaid) and Chitra; Bala paid');
      await openFeesMainTab(tester, FeeCategory.termAndOneTime);
      // Term & One-time: 8000 + 1500 + 2000 + 1600; collected 2000 + 1500.
      expect([card(tester, 'expected'), card(tester, 'collected'), card(tester, 'outstanding')], ['₹13,100', '₹3,500', '₹9,600']);
      expect(card(tester, 'students-balance'), '1', reason: 'Dev');
    });

    testWidgets('Receipts: each tab its own; unlinked receipts in their own section, in no category', (tester) async {
      await pumpFees(tester);
      await secondary(tester, 'Receipts');
      // All academic years, so a receipt with no assignment can be listed.
      await tap(tester, key('fees-filter-year'));
      await tap(tester, find.text('All Academic Years').last);
      const unlinked = 'Unlinked Receipts (not in any fee category)';
      expect(headings(tester, 'receipts'), ['June 2026 – Current Month', unlinked]);
      expect(find.text('ORPHAN-1'), findsOneWidget);
      expect(find.textContaining('Admission Fee'), findsNothing);
      await openFeesMainTab(tester, FeeCategory.termAndOneTime);
      expect(headings(tester, 'receipts'), ['Term and One-time Fees', unlinked]);
      expect(find.textContaining('Admission Fee • 1500'), findsOneWidget);
      expect(find.text('ORPHAN-1'), findsOneWidget);
      // A payment status filter: unlinked receipts have none, so they step aside (and say so).
      await tap(tester, key('fees-payment-status-paid'));
      expect(find.text('ORPHAN-1'), findsNothing);
      expect(key('fees-receipts-unlinked'), findsOneWidget);
    });

    testWidgets('filters carry across the tabs; structures show their type', (tester) async {
      await pumpFees(tester);
      await tap(tester, key('fees-filter-student'));
      await tap(tester, key('fees-student-option-s4'));
      expect(listed(ids['anu-jun']!), isFalse);
      await openFeesMainTab(tester, FeeCategory.termAndOneTime);
      expect(listed(ids['dev-term']!), isTrue);
      expect(find.descendant(of: key('fees-filter-student'), matching: find.text('Dev (ADM-s4)')), findsOneWidget);
      await secondary(tester, 'Structures');
      expect(find.descendant(of: key('fees-structure-type-care'), matching: find.text('Monthly')), findsOneWidget);
      expect(find.descendant(of: key('fees-structure-type-term'), matching: find.text('Term')), findsOneWidget);
      expect(find.descendant(of: key('fees-structure-type-admission'), matching: find.text('One-time')), findsOneWidget);
      expect(find.descendant(of: key('fees-structure-type-mixed'), matching: find.text('Mixed')), findsOneWidget);
    });

    for (final size in const [Size(1400, 1600), Size(800, 1800), Size(360, 1400)]) {
      testWidgets('${size.width.toInt()}px: the main tabs and filters fit', (tester) async {
        await pumpFees(tester, size: size);
        expect(tester.takeException(), isNull);
        for (final k in ['fees-main-tab-term', 'fees-main-tab-monthly', 'fees-payment-status-unpaid']) {
          expect(tester.getRect(key(k)).right, lessThanOrEqualTo(size.width), reason: k);
        }
        if (size.width < 420) {
          expect(tester.getRect(key('fees-main-tab-term')).bottom, lessThanOrEqualTo(tester.getRect(key('fees-main-tab-monthly')).top), reason: 'stacked on a phone');
        }
        await openFeesMainTab(tester, FeeCategory.termAndOneTime);
        expect(tester.takeException(), isNull);
        expect(tester.getRect(key('fees-type-mixed')).right, lessThanOrEqualTo(size.width));
      });
    }
  });
}
