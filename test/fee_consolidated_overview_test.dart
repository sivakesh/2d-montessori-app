// Fees dashboard: the Consolidated Collection Overview above the two main
// tabs — Monthly, Term and One-time fees combined, from the same assignment
// sums the category overviews use (payableAmount / paidAmount /
// balanceAmount; payments are already in paidAmount, so receipts are never
// added again). It follows only Academic Year, Class and Student, never
// the tab, Fee Month, fee type or payment status, and always reconciles
// with the two tabs' figures.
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
import 'package:montessori_app/modules/fees/models/student_fee_assignment_model.dart';
import 'package:montessori_app/modules/fees/services/fee_service.dart';
import 'package:montessori_app/modules/fees/ui/admin_fees_screen.dart';
import 'package:montessori_app/modules/finance/services/finance_service.dart';

import 'support/buffered_transaction_firestore.dart';
import 'support/fees_main_tab.dart';

StudentFeeAssignmentModel _a(String id, {String structure = 'care', String month = '2026-06', String student = 'st', double payable = 1000, double paid = 0, String status = ''}) =>
    StudentFeeAssignmentModel.fromMap(id, {
      'feeStructureId': structure, 'feeMonth': month, 'studentId': student, 'payableAmount': payable, 'totalFee': payable, 'paidAmount': paid,
      'balanceAmount': payable - paid, 'status': status,
    });

void main() {
  group('the consolidated figures (FeeOverview over both categories)', () {
    const monthlyIds = {'care'};
    FeeOverview of(List<StudentFeeAssignmentModel> all, {FeeCategory? category, List<FeeReceiptModel> receipts = const []}) => FeeOverview.of(
        assignments: all, receipts: receipts, filter: FeeListFilter(monthlyStructureIds: monthlyIds, category: category), today: DateTime(2026, 6, 20));

    final all = [
      _a('m1', student: 'anu', payable: 3000, paid: 1000), // partial
      _a('m2', student: 'anu', month: '2026-07', payable: 3000), // Anu again: unpaid
      _a('m3', student: 'bala', payable: 3000, paid: 3000), // paid
      _a('t1', structure: 'term', month: '', student: 'dev', payable: 8000, paid: 2000), // Term, partial
      _a('o1', structure: 'once', month: '', student: 'dev', payable: 1500, paid: 1500), // One-time, paid
    ];

    test('expected, collected, outstanding and % include Monthly, Term and One-time fees and reconcile with the two tabs', () {
      final c = of(all), monthly = of(all, category: FeeCategory.monthly), term = of(all, category: FeeCategory.termAndOneTime);
      expect([c.totalExpected, c.totalCollected, c.outstanding], [18500, 7500, 11000]);
      expect(c.collectionPercent, closeTo(7500 / 18500 * 100, 1e-9));
      expect(c.totalExpected, monthly.totalExpected + term.totalExpected);
      expect(c.totalCollected, monthly.totalCollected + term.totalCollected);
      expect(c.outstanding, monthly.outstanding + term.outstanding);
      expect(c.totalCollected + c.outstanding, c.totalExpected);
    });

    test('distinct students with a balance: Anu once for two outstanding fees; Dev once; Bala paid', () {
      expect(of(all).studentsWithBalance, 2);
    });

    test('nothing expected: 0%, never a division by zero', () {
      expect(of(const []).collectionPercent, 0);
      expect(of([_a('z', payable: 0, paid: 0)]).collectionPercent, 0);
    });

    test('several payments on one fee are counted once (they are its paidAmount; receipts are not added)', () {
      final receipts = [
        FeeReceiptModel.fromMap('r1', {'assignmentId': 'm1', 'studentId': 'anu', 'amount': 600}),
        FeeReceiptModel.fromMap('r2', {'assignmentId': 'm1', 'studentId': 'anu', 'amount': 400}),
      ];
      expect(of(all, receipts: receipts).totalCollected, 7500);
    });

    test('cancelled: the existing rules — deleted assignments are never loaded; a stored "cancelled" status leaves the student count (as Overdue does) and the amounts follow the existing sums', () {
      final withCancelled = [...all, _a('x', student: 'esha', payable: 500, status: 'cancelled')];
      expect(of(withCancelled).studentsWithBalance, 2, reason: 'Esha’s only fee is cancelled');
      expect(of(withCancelled).totalExpected, 19000, reason: 'as getDashboardSummary and the category overview sum it');
    });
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
      final years = AcademicYearService(firestore: firestore);
      final oldYear = await years.createAcademicYear(schoolId: kDefaultSchoolId, requesterRole: 'admin', name: '2025-2026',
          startDate: DateTime(2025, 4, 1), endDate: DateTime(2026, 3, 31), createdBy: 'admin-1', setAsCurrent: false);
      final year = await years.createAcademicYear(schoolId: kDefaultSchoolId, requesterRole: 'admin', name: '2026-2027',
          startDate: DateTime(2026, 4, 1), endDate: DateTime(2027, 3, 31), createdBy: 'admin-1', setAsCurrent: true);
      await firestore.collection('classes').doc('c1').set({'name': 'Mont 1', 'isActive': true});
      await firestore.collection('classes').doc('c2').set({'name': 'Mont 2', 'isActive': true});
      for (final (id, name, cls) in [('s1', 'Anu', 'c1'), ('s2', 'Bala', 'c1'), ('s3', 'Chitra', 'c1'), ('s4', 'Dev', 'c1'), ('s5', 'Esha', 'c2')]) {
        await firestore.collection('students').doc(id).set({'name': name, 'admissionNo': 'ADM-$id', 'classId': cls, 'isActive': true});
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
      Future<String> assign(String student, String name, String structure, String structureName, double total,
              {String? month, String classId = 'c1', String className = 'Mont 1', String? yearId, String yearName = '2026-2027'}) async =>
          (await fees.assignFee({
            'studentId': student, 'studentName': name, 'admissionNo': 'ADM-$student', 'classId': classId, 'className': className, 'feeStructureId': structure,
            'feeStructureName': structureName, 'academicYearId': yearId ?? year, 'academicYear': yearName, 'totalFee': total, 'discountAmount': 0, 'payableAmount': total,
            'paidAmount': 0, 'balanceAmount': total, 'status': 'unpaid', 'feeMonth': ?month, 'dueDate': DateTime(2026, 6, 10),
          }))!;
      ids = {
        'anu-jun': await assign('s1', 'Anu', 'care', 'Day Care', 3000, month: '2026-06'),
        'bala-jun': await assign('s2', 'Bala', 'care', 'Day Care', 3000, month: '2026-06'),
        'anu-jul': await assign('s1', 'Anu', 'care', 'Day Care', 3000, month: '2026-07'),
        'chitra-may': await assign('s3', 'Chitra', 'care', 'Day Care', 3000, month: '2026-05'),
        'esha-jun': await assign('s5', 'Esha', 'care', 'Day Care', 2000, month: '2026-06', classId: 'c2', className: 'Mont 2'),
        'dev-term': await assign('s4', 'Dev', 'term', 'Term Fees', 8000),
        'dev-admission': await assign('s4', 'Dev', 'admission', 'Admission Fee', 1500),
        'dev-annual': await assign('s4', 'Dev', 'annual', 'Annual Fee', 2000),
        'dev-mixed': await assign('s4', 'Dev', 'mixed', 'Care Plus Kit', 1600),
        'dev-old': await assign('s4', 'Dev', 'term', 'Term Fees', 5000, yearId: oldYear, yearName: '2025-2026'),
      };
      ids['legacy'] = (await firestore.collection('student_fee_assignments').add({
        'studentId': 's3', 'studentName': 'Chitra', 'classId': 'c1', 'className': 'Mont 1', 'feeStructureId': 'care', 'feeStructureName': 'Day Care',
        'academicYearId': year, 'academicYear': '2026-2027', 'totalFee': 3000, 'payableAmount': 3000, 'paidAmount': 0, 'balanceAmount': 3000, 'status': 'unpaid',
      })).id;
      // Deleted (the app's way of cancelling an assignment): never counted.
      await firestore.collection('student_fee_assignments').add({
        'studentId': 's5', 'studentName': 'Esha', 'classId': 'c2', 'className': 'Mont 2', 'feeStructureId': 'term', 'feeStructureName': 'Term Fees',
        'academicYearId': year, 'academicYear': '2026-2027', 'totalFee': 9999, 'payableAmount': 9999, 'paidAmount': 0, 'balanceAmount': 9999, 'status': 'unpaid', 'isDeleted': true,
      });
      Future<void> collect(String id, double amount) => fees.collectFee(assignmentId: id, amount: amount, paymentDate: DateTime(2026, 6, 8), paymentMode: 'cash', referenceNo: '', remarks: '');
      await collect(ids['anu-jun']!, 1000); // two partial payments on one fee
      await collect(ids['anu-jun']!, 500);
      await collect(ids['bala-jun']!, 3000);
      await collect(ids['dev-admission']!, 1500);
      await collect(ids['dev-term']!, 2000);
      await collect(ids['dev-old']!, 5000);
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

    String value(WidgetTester tester, String k) => tester.widget<Text>(find.descendant(of: key(k), matching: find.byType(Text)).at(1)).data!;
    List<String> consolidated(WidgetTester tester) => [for (final k in ['expected', 'collected', 'outstanding', 'percent', 'students']) value(tester, 'fees-consolidated-$k')];
    List<String> category(WidgetTester tester) => [for (final k in ['expected', 'collected', 'outstanding', 'percent', 'students-balance']) value(tester, 'fees-overview-$k')];
    double rupees(String v) => double.parse(v.replaceAll(RegExp(r'[₹,]'), ''));

    Future<void> choose(WidgetTester tester, String filter, String label) async {
      await tap(tester, key('fees-filter-$filter'));
      await tap(tester, find.text(label).last);
    }

    // Current year: Monthly 3000+3000+3000+3000+2000+3000 (legacy) = 17000,
    // collected 1500+3000; Term & One-time 8000+1500+2000+1600 = 13100,
    // collected 2000+1500. Students with a balance: Anu, Chitra, Esha, Dev.
    const currentYear = ['₹30,100', '₹8,000', '₹22,100', '26.6%', '4'];

    testWidgets('always shown above the two tabs, both categories combined; switching tabs never changes it', (tester) async {
      await pumpFees(tester);
      expect(find.text('Consolidated Collection Overview'), findsOneWidget);
      expect(tester.getTopLeft(key('fees-consolidated')).dy, lessThan(tester.getTopLeft(key('fees-main-tab-monthly')).dy));
      expect(consolidated(tester), currentYear);
      expect(category(tester), ['₹17,000', '₹4,500', '₹12,500', '26.5%', '3'], reason: 'Monthly Fees only');
      await openFeesMainTab(tester, FeeCategory.termAndOneTime);
      expect(consolidated(tester), currentYear, reason: 'unchanged by the tab');
      expect(category(tester), ['₹13,100', '₹3,500', '₹9,600', '26.7%', '1'], reason: 'Term & One-time Fees only');
      await openFeesMainTab(tester, FeeCategory.monthly);
      expect(consolidated(tester), currentYear);
    });

    testWidgets('reconciles: the two tabs’ figures add up to the consolidated ones (no double counting)', (tester) async {
      await pumpFees(tester);
      final monthly = category(tester);
      await openFeesMainTab(tester, FeeCategory.termAndOneTime);
      final term = category(tester);
      final all = consolidated(tester);
      for (var i = 0; i < 3; i++) {
        expect(rupees(monthly[i]) + rupees(term[i]), rupees(all[i]), reason: ['expected', 'collected', 'outstanding'][i]);
      }
      expect(rupees(all[1]) + rupees(all[2]), rupees(all[0]), reason: 'collected + outstanding = expected');
    });

    testWidgets('Fee Month, fee type and payment status change only the tab’s figures, never the consolidated ones', (tester) async {
      await pumpFees(tester);
      await choose(tester, 'month', 'June 2026');
      expect(consolidated(tester), currentYear);
      expect(category(tester).first, '₹8,000', reason: 'June: Anu, Bala, Esha');
      await tap(tester, key('fees-payment-status-paid'));
      expect(consolidated(tester), currentYear);
      await openFeesMainTab(tester, FeeCategory.termAndOneTime);
      await tap(tester, key('fees-type-term'));
      expect(consolidated(tester), currentYear);
    });

    testWidgets('Academic Year, Class and Student filters apply to the consolidated figures', (tester) async {
      await pumpFees(tester);
      await choose(tester, 'year', 'All Academic Years');
      expect(consolidated(tester), ['₹35,100', '₹13,000', '₹22,100', '37.0%', '4'], reason: 'Dev’s paid Term fee from last year');
      await choose(tester, 'year', '2025-2026');
      expect(consolidated(tester), ['₹5,000', '₹5,000', '₹0', '100.0%', '0']);
      await choose(tester, 'year', '2026-2027 (current)');
      await choose(tester, 'class', 'Mont 2');
      expect(consolidated(tester), ['₹2,000', '₹0', '₹2,000', '0.0%', '1'], reason: 'Esha');
      await choose(tester, 'class', 'All Classes');
      await tap(tester, key('fees-filter-student'));
      await tap(tester, key('fees-student-option-s1'));
      expect(consolidated(tester), ['₹6,000', '₹1,500', '₹4,500', '25.0%', '1'], reason: 'Anu: two outstanding fees, one student; two payments on June counted once');
      await openFeesMainTab(tester, FeeCategory.termAndOneTime);
      expect(consolidated(tester), ['₹6,000', '₹1,500', '₹4,500', '25.0%', '1'], reason: 'Anu has no Term fee, the consolidated figure stays');
      await tap(tester, key('fees-filter-reset'));
      expect(consolidated(tester), currentYear);
    });

    testWidgets('a deleted assignment is never counted; recording a payment updates the consolidated figures once', (tester) async {
      await pumpFees(tester);
      expect(consolidated(tester).first, '₹30,100', reason: 'the deleted ₹9,999 fee is not there');
      await tap(tester, key('collection-collect-${ids['chitra-may']}'));
      await tester.enterText(find.widgetWithText(TextField, 'Amount'), '1000');
      await tester.tap(find.widgetWithText(FilledButton, 'Save'));
      for (var i = 0; i < 100 && find.byType(Dialog).evaluate().isNotEmpty; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
        await tester.pump();
      }
      for (var i = 0; i < 20; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump();
      }
      await tester.pumpAndSettle();
      expect(consolidated(tester), ['₹30,100', '₹9,000', '₹21,100', '29.9%', '4']);
    });

    for (final (size, columns) in const [(Size(1800, 2400), 5), (Size(1100, 2400), 3), (Size(700, 2600), 2), (Size(360, 3000), 1)]) {
      testWidgets('${size.width.toInt()}px: responsive cards, no overflow', (tester) async {
        await pumpFees(tester, size: size);
        expect(tester.takeException(), isNull);
        final grid = tester.widget<GridView>(find.descendant(of: key('fees-consolidated'), matching: find.byType(GridView)));
        expect((grid.gridDelegate as SliverGridDelegateWithFixedCrossAxisCount).crossAxisCount, columns);
        for (final k in ['expected', 'collected', 'outstanding', 'percent', 'students']) {
          expect(tester.getRect(key('fees-consolidated-$k')).right, lessThanOrEqualTo(size.width), reason: k);
        }
      });
    }
  });
}
