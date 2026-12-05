// Admin Attendance → Monthly: the view (with a fixed "today", Thursday 10
// December 2026) and its place in the Admin Attendance screen, where Daily
// stays the default and works as before.
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_storage_mocks/firebase_storage_mocks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:montessori_app/modules/admin/settings/data/academic_year_service.dart';
import 'package:montessori_app/modules/admin/settings/providers/academic_year_provider.dart';
import 'package:montessori_app/modules/admin/ui/admin_attendance_management_screen.dart';
import 'package:montessori_app/modules/attendance/data/attendance_service.dart';
import 'package:montessori_app/modules/attendance/data/monthly_attendance.dart';
import 'package:montessori_app/modules/attendance/providers/attendance_provider.dart';
import 'package:montessori_app/modules/attendance/ui/monthly_attendance_view.dart';
import 'package:montessori_app/modules/auth/data/user_service.dart';
import 'package:montessori_app/modules/auth/models/app_user.dart';
import 'package:montessori_app/modules/auth/providers/auth_provider.dart';
import 'package:montessori_app/modules/classes/data/class_service.dart';
import 'package:montessori_app/modules/classes/providers/class_provider.dart';
import 'package:montessori_app/modules/leave/services/leave_service.dart';
import 'package:montessori_app/modules/students/data/student_service.dart';
import 'package:montessori_app/modules/students/providers/student_provider.dart';

final _today = DateTime(2026, 12, 10);
DateTime _clock() => _today;

/// Approved student leave for the month, without the leave collection.
class _Leave extends LeaveService {
  _Leave(FirebaseFirestore db, [this.byDate = const {}, this.fail = false]) : super(firestore: db);
  final Map<String, Set<String>> byDate;
  final bool fail;
  @override
  Future<Map<String, Set<String>>> getStudentIdsOnApprovedLeaveForRange({required DateTime startDate, required DateTime endDate}) async {
    if (fail) throw StateError('leave unavailable');
    return byDate;
  }
}

/// Saving fails (a network or permission problem).
class _OfflineSave extends AttendanceService {
  _OfflineSave(FirebaseFirestore db) : super(firestore: db, storage: MockFirebaseStorage());
  @override
  Future<AdminAttendanceSaveOutcome> saveAdminAttendanceIfUnchanged({
    required String entityType, required String entityId, required String entityName, required String classId,
    required String expectedStatus, required String status, required DateTime selectedDate, required String markedBy,
  }) => Future.error(FirebaseException(plugin: 'cloud_firestore', code: 'unavailable'));
}

/// Loading the month fails.
class _OfflineLoad extends AttendanceService {
  _OfflineLoad(FirebaseFirestore db) : super(firestore: db, storage: MockFirebaseStorage());
  bool offline = true;
  @override
  Future<Map<String, Map<String, Map<String, dynamic>>>> getStudentAttendanceForMonth({required int year, required int month}) =>
      offline ? Future.error(FirebaseException(plugin: 'cloud_firestore', code: 'unavailable')) : super.getStudentAttendanceForMonth(year: year, month: month);
}

Future<FakeFirebaseFirestore> _school() async {
  final db = FakeFirebaseFirestore();
  await db.collection('classes').doc('c1').set({'name': 'Mont 1', 'isActive': true});
  await db.collection('classes').doc('c2').set({'name': 'Mont 2', 'isActive': true});
  for (final (id, name, adm, cls) in [('s1', 'Anu Raman', 'ADM-1', 'c1'), ('s2', 'Bala Kumar', 'ADM-2', 'c1'), ('s3', 'Chitra Devi', 'ADM-3', 'c2')]) {
    await db.collection('students').doc(id).set({'name': name, 'admissionNo': adm, 'classId': cls, 'isActive': true});
  }
  return db;
}

Future<void> _record(FakeFirebaseFirestore db, String studentId, String date, String status, {String markedBy = 'teacher-1'}) =>
    db.collection('attendance').doc('${date}_student_$studentId').set({
      'entityType': 'student', 'entityId': studentId, 'entityName': studentId, 'classId': 'c1', 'date': date, 'status': status, 'markedBy': markedBy,
    });

Future<Map<String, dynamic>?> _stored(FakeFirebaseFirestore db, String studentId, String date) async =>
    (await db.collection('attendance').doc('${date}_student_$studentId').get()).data();

List<Override> _overrides(FakeFirebaseFirestore db, {AttendanceService? attendance}) => [
      currentUserProvider.overrideWith((ref) => AppUser(id: 'admin-1', phone: '9000000000', role: 'admin', isActive: true)),
      academicYearServiceProvider.overrideWithValue(AcademicYearService(firestore: db)),
      classServiceProvider.overrideWithValue(ClassService(firestore: db)),
      studentServiceProvider.overrideWithValue(StudentService(firestore: db)),
      attendanceServiceProvider.overrideWithValue(attendance ?? AttendanceService(firestore: db, storage: MockFirebaseStorage())),
    ];

void _wide(WidgetTester tester, [Size size = const Size(1800, 2400)]) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

Finder _cell(String studentId, String date) => find.byKey(Key('monthly-cell-$studentId-$date'));

String _cellText(WidgetTester tester, String studentId, String date) =>
    tester.widget<Text>(find.descendant(of: _cell(studentId, date), matching: find.byType(Text))).data!;

String _total(WidgetTester tester, String key) => tester
    .widgetList<Text>(find.descendant(of: find.byKey(Key('monthly-total-$key')), matching: find.byType(Text)))
    .map((t) => t.data)
    .join(' ');

Future<void> _choose(WidgetTester tester, String studentId, String date, String status) async {
  await tester.ensureVisible(_cell(studentId, date));
  await tester.tap(_cell(studentId, date));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(Key('monthly-choice-$status')));
  await tester.pumpAndSettle();
}

/// The view alone, for students in [classIds] (all when empty).
Future<void> _pumpView(
  WidgetTester tester,
  FakeFirebaseFirestore db, {
  AttendanceService? attendance,
  LeaveService? leave,
  List<String> classIds = const ['c1'],
  ValueChanged<bool>? onDirty,
  AttendanceMonth? month,
}) async {
  _wide(tester);
  final students = (await db.collection('students').get()).docs.where((d) => classIds.isEmpty || classIds.contains(d.data()['classId'])).toList();
  await tester.pumpWidget(ProviderScope(
    overrides: _overrides(db, attendance: attendance),
    child: MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: MonthlyAttendanceView(
            // A fresh view each time (as the screen does for a new selection).
            key: UniqueKey(),
            students: students,
            classNameOf: (d) => d['classId'] == 'c1' ? 'Mont 1' : 'Mont 2',
            leaveService: leave ?? _Leave(db),
            onDirtyChanged: onDirty,
            clock: _clock,
            initialMonth: month,
          ),
        ),
      ),
    ),
  ));
  await tester.pumpAndSettle();
}

void main() {
  group('the monthly view', () {
    testWidgets('a month of students: names, admission numbers, day headers, P / A / L / – from the existing records', (tester) async {
      final db = await _school();
      await _record(db, 's1', '2026-12-01', 'present');
      await _record(db, 's1', '2026-12-02', 'absent');
      await db.collection('attendance').doc('2026-12-03_staff_u1').set({'entityType': 'staff', 'entityId': 'u1', 'date': '2026-12-03', 'status': 'present'});
      await _pumpView(tester, db, leave: _Leave(db, {'2026-12-03': {'s2'}}));

      expect(find.text('December 2026'), findsOneWidget);
      expect(find.text('Anu Raman'), findsWidgets);
      expect(find.text('ADM-1 • Mont 1'), findsOneWidget);
      expect(find.text('Chitra Devi'), findsNothing, reason: 'other class');
      expect(find.byKey(const Key('monthly-day-2026-12-31')), findsOneWidget);
      expect(find.descendant(of: find.byKey(const Key('monthly-day-2026-12-05')), matching: find.text('Sa')), findsOneWidget);
      expect(_cellText(tester, 's1', '2026-12-01'), 'P');
      expect(_cellText(tester, 's1', '2026-12-02'), 'A');
      expect(_cellText(tester, 's2', '2026-12-03'), 'L');
      expect(_cellText(tester, 's1', '2026-12-03'), '–', reason: 'unrecorded is not Absent');
      expect(tester.takeException(), isNull);
    });

    testWidgets('summary: totals, leave counted apart from Not Marked, percentage = present ÷ (present + absent)', (tester) async {
      final db = await _school();
      for (var d = 1; d <= 6; d++) {
        await _record(db, 's1', attendanceDateKey(DateTime(2026, 12, d)), 'present');
      }
      await _record(db, 's1', '2026-12-07', 'absent');
      await _pumpView(tester, db, leave: _Leave(db, {'2026-12-08': {'s1'}, '2026-12-09': {'s1'}}));
      // s1: 6 P, 1 A, 2 L, 1 NM (10th); s2: 10 NM. Up to today only.
      expect(_total(tester, 'students'), contains('2'));
      expect(_total(tester, 'present'), contains('6'));
      expect(_total(tester, 'absent'), contains('1'));
      expect(_total(tester, 'leave'), contains('2'));
      expect(_total(tester, 'not-marked'), contains('11'));
      expect(_total(tester, 'percentage'), contains('85.71%'));
      final s1 = find.byKey(const Key('monthly-summary-s1'));
      expect(find.descendant(of: s1, matching: find.text('On Leave 2')), findsOneWidget);
      expect(find.descendant(of: s1, matching: find.text('Not Marked 1')), findsOneWidget);
      expect(find.descendant(of: s1, matching: find.text('Attendance 85.71%')), findsOneWidget);
      expect(find.descendant(of: find.byKey(const Key('monthly-summary-s2')), matching: find.text('Attendance —')), findsOneWidget);
      expect(find.byKey(const Key('monthly-denominator-note')), findsOneWidget);
    });

    testWidgets('month and year navigation: previous loads that month; no months after the current one', (tester) async {
      final db = await _school();
      await _record(db, 's1', '2026-11-03', 'absent');
      await _record(db, 's1', '2025-11-04', 'present');
      await _pumpView(tester, db);
      final next = tester.widget<IconButton>(find.byKey(const Key('monthly-next')));
      expect(next.onPressed, isNull, reason: 'December 2026 is the current month');
      await tester.tap(find.byKey(const Key('monthly-prev')));
      await tester.pumpAndSettle();
      expect(find.text('November 2026'), findsOneWidget);
      expect(_cellText(tester, 's1', '2026-11-03'), 'A');
      expect(_cell('s1', '2026-11-30'), findsOneWidget);
      expect(_cell('s1', '2026-11-31'), findsNothing);
      await tester.tap(find.byKey(const Key('monthly-year')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('2025').last);
      await tester.pumpAndSettle();
      expect(find.text('November 2025'), findsOneWidget);
      expect(_cellText(tester, 's1', '2025-11-04'), 'P');
      expect(_cell('s1', '2025-11-04'), findsOneWidget);
      await tester.tap(find.byKey(const Key('monthly-next')));
      await tester.pumpAndSettle();
      expect(find.text('December 2025'), findsOneWidget);
    });

    testWidgets('Present, Absent and Clear: drafted and highlighted until saved; only the changed cells are written', (tester) async {
      final db = await _school();
      await _record(db, 's1', '2026-12-01', 'present');
      await _record(db, 's2', '2026-12-01', 'absent');
      final dirty = <bool>[];
      await _pumpView(tester, db, onDirty: dirty.add);

      await _choose(tester, 's1', '2026-12-02', MonthlyAttendanceStatus.present);
      await _choose(tester, 's2', '2026-12-02', MonthlyAttendanceStatus.absent);
      await _choose(tester, 's2', '2026-12-01', MonthlyAttendanceStatus.notMarked);
      expect(find.text('3 unsaved changes'), findsOneWidget);
      expect(find.byKey(const Key('monthly-unsaved-banner')), findsOneWidget);
      expect(_cellText(tester, 's2', '2026-12-01'), '–');
      expect(await _stored(db, 's2', '2026-12-01'), isNotNull, reason: 'nothing saved yet');
      expect(dirty, [true]);

      await tester.tap(find.byKey(const Key('monthly-save')));
      await tester.pumpAndSettle();
      expect(find.text('Monthly attendance saved.'), findsOneWidget);
      expect(find.text('3 changes saved.'), findsOneWidget);
      expect(find.text('No unsaved changes'), findsOneWidget);
      expect(dirty, [true, false]);
      expect((await _stored(db, 's1', '2026-12-02'))!['status'], 'present');
      expect((await _stored(db, 's1', '2026-12-02'))!['markedBy'], 'admin-1');
      expect((await _stored(db, 's2', '2026-12-02'))!['status'], 'absent');
      expect(await _stored(db, 's2', '2026-12-01'), isNull, reason: 'cleared as the daily screen clears');
      expect((await _stored(db, 's1', '2026-12-01'))!['markedBy'], 'teacher-1', reason: 'untouched cell, not rewritten');
    });

    testWidgets('updating a previously saved record', (tester) async {
      final db = await _school();
      await _record(db, 's1', '2026-12-04', 'absent');
      await _pumpView(tester, db);
      await _choose(tester, 's1', '2026-12-04', MonthlyAttendanceStatus.present);
      await tester.tap(find.byKey(const Key('monthly-save')));
      await tester.pumpAndSettle();
      expect((await _stored(db, 's1', '2026-12-04'))!['status'], 'present');
      expect((await db.collection('attendance').get()).docs, hasLength(1), reason: 'no duplicate record');
    });

    testWidgets('approved leave: shown as L; Absent can\'t be chosen; Present can', (tester) async {
      final db = await _school();
      await _pumpView(tester, db, leave: _Leave(db, {'2026-12-08': {'s1'}}));
      await tester.ensureVisible(_cell('s1', '2026-12-08'));
      await tester.tap(_cell('s1', '2026-12-08'));
      await tester.pumpAndSettle();
      expect(tester.widget<SimpleDialogOption>(find.byKey(const Key('monthly-choice-absent'))).onPressed, isNull);
      await tester.tap(find.byKey(const Key('monthly-choice-present')));
      await tester.pumpAndSettle();
      expect(_cellText(tester, 's1', '2026-12-08'), 'P');
    });

    testWidgets('future dates and dates before the academic year can\'t be edited', (tester) async {
      final db = await _school();
      await _pumpView(tester, db);
      await tester.ensureVisible(_cell('s1', '2026-12-11'));
      await tester.tap(_cell('s1', '2026-12-11'));
      await tester.pumpAndSettle();
      expect(find.byType(SimpleDialog), findsNothing);
      // The academic year starts on 1 June 2026 (the existing fallback).
      await _pumpView(tester, db, month: AttendanceMonth(2026, 5));
      await tester.ensureVisible(_cell('s1', '2026-05-20'));
      await tester.tap(_cell('s1', '2026-05-20'));
      await tester.pumpAndSettle();
      expect(find.byType(SimpleDialog), findsNothing);
    });

    testWidgets('a conflict never overwrites the other administrator: the change stays, highlighted, and saves after review', (tester) async {
      final db = await _school();
      await _pumpView(tester, db);
      await _choose(tester, 's1', '2026-12-03', MonthlyAttendanceStatus.absent);
      await _choose(tester, 's2', '2026-12-03', MonthlyAttendanceStatus.present);
      // Meanwhile another administrator marks s1 Present on the 3rd.
      await _record(db, 's1', '2026-12-03', 'present', markedBy: 'admin-2');
      await tester.tap(find.byKey(const Key('monthly-save')));
      await tester.pumpAndSettle();
      expect((await _stored(db, 's1', '2026-12-03'))!['markedBy'], 'admin-2', reason: 'not overwritten');
      expect((await _stored(db, 's1', '2026-12-03'))!['status'], 'present');
      expect((await _stored(db, 's2', '2026-12-03'))!['status'], 'present', reason: 'the other change saved');
      final message = tester.widget<Text>(find.descendant(of: find.byKey(const Key('monthly-save-message')), matching: find.byType(Text))).data!;
      expect(message, contains('1 change saved.'));
      expect(message, contains('another administrator'));
      expect(find.text('1 unsaved change'), findsOneWidget, reason: 'kept for correction');
      expect(_cellText(tester, 's1', '2026-12-03'), 'A');
      // After review, saving again applies it against the current value.
      await tester.tap(find.byKey(const Key('monthly-save')));
      await tester.pumpAndSettle();
      expect((await _stored(db, 's1', '2026-12-03'))!['status'], 'absent');
      expect(find.text('No unsaved changes'), findsOneWidget);
    });

    testWidgets('a failed save keeps every change and explains it', (tester) async {
      final db = await _school();
      await _pumpView(tester, db, attendance: _OfflineSave(db));
      await _choose(tester, 's1', '2026-12-02', MonthlyAttendanceStatus.present);
      await tester.tap(find.byKey(const Key('monthly-save')));
      await tester.pumpAndSettle();
      expect(find.textContaining("couldn't be saved"), findsOneWidget);
      expect(find.text('1 unsaved change'), findsOneWidget);
      expect(_cellText(tester, 's1', '2026-12-02'), 'P');
      expect(await _stored(db, 's1', '2026-12-02'), isNull);
    });

    testWidgets('unsaved changes: changing month asks first; Keep editing stays, Discard goes; Discard button asks too', (tester) async {
      final db = await _school();
      await _pumpView(tester, db);
      await _choose(tester, 's1', '2026-12-02', MonthlyAttendanceStatus.present);
      await tester.tap(find.byKey(const Key('monthly-prev')));
      await tester.pumpAndSettle();
      expect(find.text('Discard unsaved attendance changes?'), findsOneWidget);
      await tester.tap(find.byKey(const Key('monthly-keep-editing')));
      await tester.pumpAndSettle();
      expect(find.text('December 2026'), findsOneWidget);
      expect(find.text('1 unsaved change'), findsOneWidget);
      await tester.tap(find.byKey(const Key('monthly-discard')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('monthly-discard-confirm')));
      await tester.pumpAndSettle();
      expect(find.text('No unsaved changes'), findsOneWidget);
      await _choose(tester, 's1', '2026-12-02', MonthlyAttendanceStatus.present);
      await tester.tap(find.byKey(const Key('monthly-prev')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('monthly-discard-confirm')));
      await tester.pumpAndSettle();
      expect(find.text('November 2026'), findsOneWidget);
      expect(await _stored(db, 's1', '2026-12-02'), isNull);
    });

    testWidgets('Back with unsaved changes asks first', (tester) async {
      final db = await _school();
      _wide(tester);
      final students = (await db.collection('students').get()).docs;
      await tester.pumpWidget(ProviderScope(
        overrides: _overrides(db),
        child: MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => Navigator.of(context).push(MaterialPageRoute(
                  builder: (_) => Scaffold(
                    body: SingleChildScrollView(
                      child: MonthlyAttendanceView(students: students, classNameOf: (_) => '', leaveService: _Leave(db), clock: _clock),
                    ),
                  ),
                )),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await _choose(tester, 's1', '2026-12-02', MonthlyAttendanceStatus.present);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('Discard unsaved attendance changes?'), findsOneWidget);
      await tester.tap(find.byKey(const Key('monthly-discard-confirm')));
      await tester.pumpAndSettle();
      expect(find.text('open'), findsOneWidget);
    });

    testWidgets('loading failure: a message and Retry; leave failure only hides leave', (tester) async {
      final db = await _school();
      final attendance = _OfflineLoad(db);
      await _pumpView(tester, db, attendance: attendance);
      expect(find.byKey(const Key('monthly-load-error')), findsOneWidget);
      attendance.offline = false;
      await tester.tap(find.byKey(const Key('monthly-retry')));
      await tester.pumpAndSettle();
      expect(_cell('s1', '2026-12-01'), findsOneWidget);

      await _pumpView(tester, db, leave: _Leave(db, const {}, true));
      expect(find.textContaining('Approved leave could not be loaded'), findsOneWidget);
      expect(_cell('s1', '2026-12-01'), findsOneWidget);
    });

    testWidgets('an empty class shows an empty state', (tester) async {
      final db = await _school();
      await _pumpView(tester, db, classIds: ['nobody']);
      expect(find.byKey(const Key('monthly-empty')), findsOneWidget);
    });

    testWidgets('phone width: no overflow, the grid scrolls sideways', (tester) async {
      final db = await _school();
      await _pumpView(tester, db);
      _wide(tester, const Size(360, 1600));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.ensureVisible(_cell('s1', '2026-12-10'));
      await tester.tap(_cell('s1', '2026-12-10'));
      await tester.pumpAndSettle();
      expect(find.byType(SimpleDialog), findsOneWidget);
    });
  });

  group('the Admin Attendance screen', () {
    Future<void> pumpScreen(WidgetTester tester, FakeFirebaseFirestore db) async {
      _wide(tester);
      await tester.pumpWidget(ProviderScope(
        overrides: _overrides(db),
        child: MaterialApp(home: AdminAttendanceManagementScreen(userService: UserService(db), leaveService: _Leave(db))),
      ));
      await tester.pumpAndSettle();
    }

    testWidgets('Daily is the default and unchanged; Monthly is students only; Daily works after switching back', (tester) async {
      final db = await _school();
      await pumpScreen(tester, db);
      expect(find.text('Manage daily attendance for students and staff.'), findsOneWidget);
      expect(tester.widget<ChoiceChip>(find.byKey(const Key('attendance-view-daily'))).selected, isTrue);
      expect(find.text('Staff'), findsOneWidget);

      await tester.tap(find.byKey(const Key('attendance-view-monthly')));
      await tester.pumpAndSettle();
      expect(find.byType(MonthlyAttendanceView), findsOneWidget);
      expect(find.text('Staff'), findsNothing, reason: 'monthly is students only');
      expect(find.text('Manage daily attendance for students and staff.'), findsNothing);

      await tester.tap(find.byKey(const Key('attendance-view-daily')));
      await tester.pumpAndSettle();
      expect(find.byType(MonthlyAttendanceView), findsNothing);
      // The daily flow, as before: mark Present and Save writes today's record.
      final anuRow = find.ancestor(of: find.text('Anu Raman'), matching: find.byType(Container)).first;
      await tester.tap(find.descendant(of: anuRow, matching: find.text('Present')));
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Save').first);
      await tester.pumpAndSettle();
      final today = AttendanceService(firestore: db, storage: MockFirebaseStorage()).dateKeyFor(DateTime.now());
      final stored = await _stored(db, 's1', today);
      expect(stored!['status'], 'present');
      expect(stored['source'], 'admin');
    });

    testWidgets('the class/group filter is shared and filters monthly rows; with unsaved changes, changing it or the view asks first', (tester) async {
      final db = await _school();
      await pumpScreen(tester, db);
      await tester.tap(find.byKey(const Key('attendance-view-monthly')));
      await tester.pumpAndSettle();
      expect(find.text('Chitra Devi'), findsWidgets, reason: 'all classes');
      await tester.tap(find.widgetWithText(FilterChip, 'Mont 1'));
      await tester.pumpAndSettle();
      expect(find.text('Chitra Devi'), findsNothing);
      expect(find.text('Anu Raman'), findsWidgets);

      // An unsaved change in the current month (today's date is editable).
      final key = attendanceDateKey(DateTime.now());
      await tester.ensureVisible(_cell('s1', key));
      await tester.tap(_cell('s1', key));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('monthly-choice-present')));
      await tester.pumpAndSettle();

      await tester.tap(find.widgetWithText(FilterChip, 'Mont 2'));
      await tester.pumpAndSettle();
      expect(find.text('Discard unsaved attendance changes?'), findsOneWidget);
      await tester.tap(find.byKey(const Key('monthly-keep-editing')));
      await tester.pumpAndSettle();
      expect(tester.widget<FilterChip>(find.widgetWithText(FilterChip, 'Mont 2')).selected, isFalse);

      await tester.tap(find.byKey(const Key('attendance-view-daily')));
      await tester.pumpAndSettle();
      expect(find.text('Discard unsaved attendance changes?'), findsOneWidget);
      await tester.tap(find.byKey(const Key('monthly-discard-confirm')));
      await tester.pumpAndSettle();
      expect(find.text('Manage daily attendance for students and staff.'), findsOneWidget);
      expect(await _stored(db, 's1', key), isNull, reason: 'discarded, not saved');
    });
  });
}
