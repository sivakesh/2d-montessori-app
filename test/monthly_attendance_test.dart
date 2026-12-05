// Monthly student attendance — the pure month logic (MonthlyAttendanceSheet)
// and the two AttendanceService additions (month read, transactional save).
// The daily attendance records stay the source of truth: same collection,
// same `{yyyy-MM-dd}_student_{id}` ids, same fields as the daily screen.
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_storage_mocks/firebase_storage_mocks.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:montessori_app/modules/attendance/data/attendance_service.dart';
import 'package:montessori_app/modules/attendance/data/monthly_attendance.dart';

const _p = MonthlyAttendanceStatus.present;
const _a = MonthlyAttendanceStatus.absent;
const _nm = MonthlyAttendanceStatus.notMarked;
const _l = MonthlyAttendanceStatus.onLeave;

Map<String, dynamic> _rec(String status) => {'status': status};

MonthlyAttendanceSheet _sheet({
  AttendanceMonth? month,
  List<String> students = const ['s1', 's2'],
  Map<String, Map<String, Map<String, dynamic>>> records = const {},
  Map<String, Set<String>> leave = const {},
  DateTime? earliest,
  DateTime? today,
}) =>
    MonthlyAttendanceSheet(
      month: month ?? AttendanceMonth(2026, 12),
      studentIds: students,
      records: records,
      studentIdsOnLeaveByDate: leave,
      earliestEditableDate: earliest ?? DateTime(2026, 6, 1),
      today: today ?? DateTime(2026, 12, 10),
    );

AttendanceService _service(FakeFirebaseFirestore db) => AttendanceService(firestore: db, storage: MockFirebaseStorage());

void main() {
  group('AttendanceMonth', () {
    test('days, previous/next across years, leap February, label', () {
      final dec = AttendanceMonth(2026, 12);
      expect(dec.dayCount, 31);
      expect(dec.days.first, DateTime(2026, 12, 1));
      expect(dec.days.last, DateTime(2026, 12, 31));
      expect(dec.next, AttendanceMonth(2027, 1));
      expect(AttendanceMonth(2027, 1).previous, dec);
      expect(AttendanceMonth(2028, 2).dayCount, 29);
      expect(AttendanceMonth(2027, 2).dayCount, 28);
      expect(dec.next.isAfter(dec), isTrue);
      expect(dec.isAfter(dec), isFalse);
      expect(dec.label, 'December 2026');
      expect(AttendanceMonth.of(DateTime(2026, 12, 10, 15)), dec);
    });

    test('date keys match the attendance records\' yyyy-MM-dd', () {
      expect(attendanceDateKey(DateTime(2026, 3, 7)), '2026-03-07');
    });
  });

  group('reading stored records', () {
    test('present/absent kept; empty, unknown or missing status is not marked (never Absent)', () {
      expect(MonthlyAttendanceStatus.fromRecord(_rec('present')), _p);
      expect(MonthlyAttendanceStatus.fromRecord(_rec(' ABSENT ')), _a);
      expect(MonthlyAttendanceStatus.fromRecord(_rec('')), _nm);
      expect(MonthlyAttendanceStatus.fromRecord(_rec('late')), _nm);
      expect(MonthlyAttendanceStatus.fromRecord({'photoUrl': 'x'}), _nm);
      expect(MonthlyAttendanceStatus.fromRecord(null), _nm);
    });
  });

  group('MonthlyAttendanceSheet: display and editing', () {
    test('saved records show; unmarked approved-leave dates show L; an explicit record on a leave date is shown as it is', () {
      final s = _sheet(
        records: {
          's1': {'2026-12-01': _rec('present'), '2026-12-02': _rec('absent'), '2026-12-03': _rec('present')},
        },
        leave: {
          '2026-12-03': {'s1'},
          '2026-12-04': {'s1'},
        },
      );
      expect(s.displayStatus('s1', '2026-12-01'), _p);
      expect(s.displayStatus('s1', '2026-12-02'), _a);
      expect(s.displayStatus('s1', '2026-12-03'), _p, reason: 'attended despite leave');
      expect(s.displayStatus('s1', '2026-12-04'), _l);
      expect(s.displayStatus('s1', '2026-12-05'), _nm);
      expect(s.displayStatus('s2', '2026-12-04'), _nm, reason: 'leave is per student');
    });

    test('only dates from the academic-year start up to today are editable', () {
      final s = _sheet(earliest: DateTime(2026, 12, 3), today: DateTime(2026, 12, 10));
      expect(s.isEditable(DateTime(2026, 12, 2)), isFalse);
      expect(s.isEditable(DateTime(2026, 12, 3)), isTrue);
      expect(s.isEditable(DateTime(2026, 12, 10, 23, 59)), isTrue);
      expect(s.isEditable(DateTime(2026, 12, 11)), isFalse);
      expect(s.setStatus('s1', DateTime(2026, 12, 11), _p), isFalse);
      expect(s.setStatus('s1', DateTime(2026, 12, 2), _p), isFalse);
      expect(s.hasChanges, isFalse);
    });

    test('Present, Absent and Clear are drafted; Absent is refused on an approved-leave date; unknown students refused', () {
      final s = _sheet(records: {'s2': {'2026-12-01': _rec('absent')}}, leave: {'2026-12-02': {'s1'}});
      expect(s.setStatus('s1', DateTime(2026, 12, 1), _p), isTrue);
      expect(s.setStatus('s1', DateTime(2026, 12, 2), _a), isFalse, reason: 'approved leave');
      expect(s.setStatus('s1', DateTime(2026, 12, 2), _p), isTrue, reason: 'Present is allowed on leave');
      expect(s.setStatus('s2', DateTime(2026, 12, 1), _nm), isTrue, reason: 'clear a saved record');
      expect(s.setStatus('nobody', DateTime(2026, 12, 1), _p), isFalse);
      expect(s.setStatus('s1', DateTime(2026, 12, 3), _l), isFalse, reason: 'leave is never written');
      expect(s.changeCount, 3);
      expect(s.displayStatus('s2', '2026-12-01'), _nm);
      expect(s.isChanged('s2', '2026-12-01'), isTrue);
    });

    test('choosing the saved value again removes the change', () {
      final s = _sheet(records: {'s1': {'2026-12-01': _rec('present')}});
      s.setStatus('s1', DateTime(2026, 12, 1), _a);
      expect(s.changeCount, 1);
      s.setStatus('s1', DateTime(2026, 12, 1), _p);
      expect(s.hasChanges, isFalse);
    });

    test('changes list exactly the modified cells, with what was loaded and what replaces it', () {
      final s = _sheet(records: {'s1': {'2026-12-02': _rec('absent')}});
      s.setStatus('s2', DateTime(2026, 12, 5), _a);
      s.setStatus('s1', DateTime(2026, 12, 2), _p);
      s.setStatus('s1', DateTime(2026, 12, 1), _p);
      expect([for (final c in s.changes) '${c.studentId} ${c.dateKey} ${c.from}->${c.to}'], [
        's1 2026-12-01 not_marked->present',
        's1 2026-12-02 absent->present',
        's2 2026-12-05 not_marked->absent',
      ]);
    });

    test('a saved change becomes the saved value; a conflict keeps the draft against the other administrator\'s value', () {
      final s = _sheet();
      s.setStatus('s1', DateTime(2026, 12, 1), _p);
      s.setStatus('s1', DateTime(2026, 12, 2), _p);
      s.setStatus('s2', DateTime(2026, 12, 1), _a);
      final [c1, c2, c3] = s.changes;
      s.markSaved(c1);
      expect(s.savedStatus('s1', '2026-12-01'), _p);
      expect(s.isChanged('s1', '2026-12-01'), isFalse);
      s.markConflict(c2, _a);
      expect(s.savedStatus('s1', '2026-12-02'), _a, reason: 'what is stored now');
      expect(s.effectiveStatus('s1', '2026-12-02'), _p, reason: 'the draft is kept for review');
      expect(s.changes.where((c) => c.dateKey == '2026-12-02').single.from, _a, reason: 'next save expects the current value');
      s.markConflict(c3, _a);
      expect(s.isChanged('s2', '2026-12-01'), isFalse, reason: 'already what was wanted');
      s.discardChanges();
      expect(s.hasChanges, isFalse);
    });
  });

  group('MonthlyAttendanceSheet: summary', () {
    test('the approved example: 15 present, 2 absent, 3 on leave, 5 not marked → 88.24%', () {
      final records = <String, Map<String, dynamic>>{};
      for (var d = 1; d <= 15; d++) {
        records[attendanceDateKey(DateTime(2026, 12, d))] = _rec('present');
      }
      records['2026-12-16'] = _rec('absent');
      records['2026-12-17'] = _rec('absent');
      final s = _sheet(
        students: ['s1'],
        records: {'s1': records},
        leave: {for (final d in [18, 19, 20]) attendanceDateKey(DateTime(2026, 12, d)): {'s1'}},
        today: DateTime(2026, 12, 25),
      );
      final summary = s.summaryFor('s1');
      expect(summary.present, 15);
      expect(summary.absent, 2);
      expect(summary.onLeave, 3);
      expect(summary.notMarked, 5, reason: 'days 21–25; leave days are not Not Marked');
      expect(formatAttendancePercentage(summary.percentage), '88.24%');
      expect(summary.percentage, closeTo(15 / 17 * 100, 1e-9));
    });

    test('future dates are not counted; Not Marked starts at the academic-year start; a record before it still counts', () {
      final s = _sheet(
        month: AttendanceMonth(2026, 6),
        students: ['s1'],
        records: {'s1': {'2026-06-05': _rec('present')}},
        earliest: DateTime(2026, 6, 10),
        today: DateTime(2026, 6, 20),
      );
      final summary = s.summaryFor('s1');
      expect(summary.present, 1);
      expect(summary.notMarked, 11, reason: 'June 10–20 only');
    });

    test('drafts count in the summary before saving', () {
      final s = _sheet(students: ['s1'], today: DateTime(2026, 12, 2));
      s.setStatus('s1', DateTime(2026, 12, 1), _p);
      s.setStatus('s1', DateTime(2026, 12, 2), _a);
      expect(formatAttendancePercentage(s.summaryFor('s1').percentage), '50.00%');
    });

    test('totals across the class; nothing marked gives no percentage', () {
      final s = _sheet(
        records: {
          's1': {'2026-12-01': _rec('present'), '2026-12-02': _rec('present')},
          's2': {'2026-12-01': _rec('absent')},
        },
        leave: {'2026-12-03': {'s2'}},
        today: DateTime(2026, 12, 3),
      );
      final t = s.totals;
      expect(t.students, 2);
      expect(t.present, 2);
      expect(t.absent, 1);
      expect(t.onLeave, 1);
      expect(t.notMarked, 2, reason: 's1 on the 3rd, s2 on the 2nd');
      expect(formatAttendancePercentage(t.percentage), '66.67%');
      expect(formatAttendancePercentage(_sheet(students: ['s1']).summaryFor('s1').percentage), '—');
      expect(_sheet(students: const []).totals.students, 0);
    });
  });

  group('AttendanceService.getStudentAttendanceForMonth', () {
    test('only the month\'s student records, grouped by student and date; nothing written', () async {
      final db = FakeFirebaseFirestore();
      Future<void> put(String id, Map<String, dynamic> data) => db.collection('attendance').doc(id).set(data);
      await put('2026-11-30_student_s1', {'entityType': 'student', 'entityId': 's1', 'date': '2026-11-30', 'status': 'present'});
      await put('2026-12-01_student_s1', {'entityType': 'student', 'entityId': 's1', 'date': '2026-12-01', 'status': 'present'});
      await put('2026-12-31_student_s2', {'entityType': 'student', 'entityId': 's2', 'date': '2026-12-31', 'status': 'absent'});
      await put('2027-01-01_student_s1', {'entityType': 'student', 'entityId': 's1', 'date': '2027-01-01', 'status': 'present'});
      await put('2026-12-05_staff_u1', {'entityType': 'staff', 'entityId': 'u1', 'date': '2026-12-05', 'status': 'present'});
      final month = await _service(db).getStudentAttendanceForMonth(year: 2026, month: 12);
      expect(month.keys.toSet(), {'s1', 's2'});
      expect(month['s1']!.keys, ['2026-12-01']);
      expect(month['s2']!['2026-12-31']!['status'], 'absent');
      expect((await db.collection('attendance').get()).docs, hasLength(5));
    });
  });

  group('AttendanceService.saveAdminAttendanceIfUnchanged', () {
    late FakeFirebaseFirestore db;
    late AttendanceService service;

    Future<AdminAttendanceSaveOutcome> save(String expected, String status, {String id = 's1', DateTime? date}) => service.saveAdminAttendanceIfUnchanged(
          entityType: 'student',
          entityId: id,
          entityName: 'Anu',
          classId: 'c1',
          expectedStatus: expected,
          status: status,
          selectedDate: date ?? DateTime(2026, 12, 2),
          markedBy: 'admin-1',
        );

    DocumentReference<Map<String, dynamic>> doc([String id = '2026-12-02_student_s1']) => db.collection('attendance').doc(id);

    setUp(() {
      db = FakeFirebaseFirestore();
      service = _service(db);
    });

    test('creates the record under the existing id with exactly the daily screen\'s fields', () async {
      expect((await save(_nm, _p)).conflict, isFalse);
      final monthly = (await doc().get()).data()!;
      await service.saveAdminAttendance(
        entityType: 'student', entityId: 's9', entityName: 'Anu', classId: 'c1', status: 'present', selectedDate: DateTime(2026, 12, 2), markedBy: 'admin-1');
      final daily = (await doc('2026-12-02_student_s9').get()).data()!;
      expect(monthly.keys.toSet(), daily.keys.toSet());
      expect(monthly['status'], 'present');
      expect(monthly['source'], 'admin');
      expect(monthly['markedByRole'], 'admin');
      expect(monthly['isBackdated'], isTrue);
      expect(monthly['date'], '2026-12-02');
      expect(monthly['dateKey'], '20261202');
      expect(monthly['classId'], 'c1');
    });

    test('updates a saved record; clearing deletes it; never two records for one student and date', () async {
      await save(_nm, _p);
      expect((await save(_p, _a)).conflict, isFalse);
      expect((await doc().get()).data()!['status'], 'absent');
      expect((await db.collection('attendance').get()).docs, hasLength(1));
      expect((await save(_a, _nm)).conflict, isFalse);
      expect((await doc().get()).exists, isFalse);
      expect((await save(_nm, _nm)).conflict, isFalse, reason: 'clearing nothing is a no-op');
    });

    test('a record changed by someone else is never overwritten: conflict with its current status', () async {
      await doc().set({'entityType': 'student', 'entityId': 's1', 'date': '2026-12-02', 'status': 'present', 'markedBy': 'teacher-7'});
      final outcome = await save(_nm, _a);
      expect(outcome.conflict, isTrue);
      expect(outcome.currentStatus, _p);
      final stored = (await doc().get()).data()!;
      expect(stored['status'], 'present');
      expect(stored['markedBy'], 'teacher-7');
      final clear = await save(_a, _nm);
      expect(clear.conflict, isTrue, reason: 'a clear checks too');
      expect((await doc().get()).exists, isTrue);
    });

    test('a record removed by someone else conflicts as not marked', () async {
      final outcome = await save(_p, _a);
      expect(outcome.conflict, isTrue);
      expect(outcome.currentStatus, _nm);
      expect((await doc().get()).exists, isFalse);
    });

    test('only present, absent or not_marked can be written', () {
      expect(() => save(_nm, _l), throwsArgumentError);
      expect(() => save('late', _p), throwsArgumentError);
    });
  });

  group('compatibility with the daily screen and parent views', () {
    test('a daily record is read by the month; a monthly record is read by the daily screen and the parent history', () async {
      final db = FakeFirebaseFirestore();
      final service = _service(db);
      await service.saveAdminAttendance(
        entityType: 'student', entityId: 's1', entityName: 'Anu', classId: 'c1', status: 'absent', selectedDate: DateTime(2026, 12, 1), markedBy: 'admin-1');
      final month = await service.getStudentAttendanceForMonth(year: 2026, month: 12);
      expect(MonthlyAttendanceStatus.fromRecord(month['s1']!['2026-12-01']), _a);

      await service.saveAdminAttendanceIfUnchanged(
        entityType: 'student', entityId: 's1', entityName: 'Anu', classId: 'c1', expectedStatus: _nm, status: _p, selectedDate: DateTime(2026, 12, 2), markedBy: 'admin-1');
      final daily = await service.getAttendanceByDate(date: DateTime(2026, 12, 2));
      expect(daily['student_s1']!['status'], 'present');
      final parent = await service.getAttendanceForEntity(entityType: 'student', entityId: 's1', date: DateTime(2026, 12, 2));
      expect(parent!['status'], 'present');
    });

    test('isolation: the service reads and writes only its own project\'s database', () async {
      final schoolA = FakeFirebaseFirestore();
      final schoolB = FakeFirebaseFirestore();
      await _service(schoolA).saveAdminAttendanceIfUnchanged(
        entityType: 'student', entityId: 's1', entityName: 'Anu', classId: 'c1', expectedStatus: _nm, status: _p, selectedDate: DateTime(2026, 12, 2), markedBy: 'admin-1');
      expect((await schoolB.collection('attendance').get()).docs, isEmpty);
      expect(await _service(schoolB).getStudentAttendanceForMonth(year: 2026, month: 12), isEmpty);
      expect(await _service(schoolA).getStudentAttendanceForMonth(year: 2026, month: 12), hasLength(1));
    });
  });
}
