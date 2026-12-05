import 'package:intl/intl.dart';

/// Monthly student attendance: the pure logic behind the Admin Attendance
/// screen's Monthly view (no Firestore, no widgets), so every rule is unit
/// tested directly.
///
/// The source of truth is the existing daily attendance records
/// (`attendance/{yyyy-MM-dd}_student_{studentId}`): this file only reads
/// what was loaded for a month, keeps the administrator's unsaved changes,
/// and works out what to show, what may be edited, what changed and the
/// summary.
///
/// Statuses:
/// - `present` / `absent`: a saved (or drafted) record.
/// - `not_marked`: no record (never written as Absent).
/// - `on_leave`: display only — no record on a date the student has an
///   Approved leave for. Counted on its own: never as Not Marked and never
///   in the percentage's denominator.
class MonthlyAttendanceStatus {
  MonthlyAttendanceStatus._();

  static const present = 'present';
  static const absent = 'absent';
  static const notMarked = 'not_marked';
  static const onLeave = 'on_leave';

  /// A stored record's status as this view understands it: `present`,
  /// `absent`, or `not_marked` for anything else (no record, an empty or
  /// unknown status) — the same reading the daily screen gives.
  static String fromRecord(Map<String, dynamic>? record) {
    final value = (record?['status']?.toString() ?? '').trim().toLowerCase();
    return value == present || value == absent ? value : notMarked;
  }
}

/// One calendar month.
class AttendanceMonth {
  AttendanceMonth(int year, int month)
      : year = DateTime(year, month).year,
        month = DateTime(year, month).month;

  AttendanceMonth.of(DateTime date) : this(date.year, date.month);

  final int year;
  final int month;

  DateTime get firstDay => DateTime(year, month, 1);
  DateTime get lastDay => DateTime(year, month + 1, 0);
  int get dayCount => lastDay.day;

  List<DateTime> get days => [for (var d = 1; d <= dayCount; d++) DateTime(year, month, d)];

  AttendanceMonth get previous => AttendanceMonth(year, month - 1);
  AttendanceMonth get next => AttendanceMonth(year, month + 1);

  bool isAfter(AttendanceMonth other) => year > other.year || (year == other.year && month > other.month);

  String get label => DateFormat('MMMM yyyy').format(firstDay);

  @override
  bool operator ==(Object other) => other is AttendanceMonth && other.year == year && other.month == month;

  @override
  int get hashCode => Object.hash(year, month);

  @override
  String toString() => 'AttendanceMonth($year-$month)';
}

/// The `yyyy-MM-dd` key attendance records use (AttendanceService.dateKeyFor).
String attendanceDateKey(DateTime date) => DateFormat('yyyy-MM-dd').format(date);

DateTime _day(DateTime d) => DateTime(d.year, d.month, d.day);

/// One unsaved change: [studentId]'s status on [dateKey] goes from [from]
/// (what was loaded) to [to].
class MonthlyAttendanceChange {
  const MonthlyAttendanceChange({required this.studentId, required this.dateKey, required this.from, required this.to});

  final String studentId;
  final String dateKey;

  /// `present`, `absent` or `not_marked`.
  final String from;

  /// `present`, `absent` or `not_marked` (clear).
  final String to;

  @override
  String toString() => 'Change($studentId $dateKey $from→$to)';
}

/// One student's month in numbers.
class StudentMonthlySummary {
  const StudentMonthlySummary({required this.present, required this.absent, required this.onLeave, required this.notMarked});

  final int present;
  final int absent;
  final int onLeave;
  final int notMarked;

  int get markedDays => present + absent;

  /// Present ÷ (Present + Absent) × 100, or null when nothing is marked.
  /// Leave and unmarked days are not in the denominator.
  double? get percentage => markedDays == 0 ? null : present * 100 / markedDays;
}

/// The selected class/group's month in numbers.
class MonthlyAttendanceTotals {
  const MonthlyAttendanceTotals({required this.students, required this.present, required this.absent, required this.onLeave, required this.notMarked});

  final int students;
  final int present;
  final int absent;
  final int onLeave;
  final int notMarked;

  double? get percentage => present + absent == 0 ? null : present * 100 / (present + absent);
}

/// `88.24%`, or `—` when there is nothing to divide by.
String formatAttendancePercentage(double? value) => value == null ? '—' : '${value.toStringAsFixed(2)}%';

/// A month of student attendance with the administrator's unsaved changes.
class MonthlyAttendanceSheet {
  MonthlyAttendanceSheet({
    required this.month,
    required List<String> studentIds,
    required Map<String, Map<String, Map<String, dynamic>>> records,
    required Map<String, Set<String>> studentIdsOnLeaveByDate,
    required DateTime earliestEditableDate,
    required DateTime today,
  })  : studentIds = List.unmodifiable(studentIds),
        _leave = {for (final e in studentIdsOnLeaveByDate.entries) e.key: Set.of(e.value)},
        earliestEditableDate = _day(earliestEditableDate),
        today = _day(today) {
    for (final student in records.entries) {
      for (final day in student.value.entries) {
        final status = MonthlyAttendanceStatus.fromRecord(day.value);
        if (status != MonthlyAttendanceStatus.notMarked) (_saved[student.key] ??= {})[day.key] = status;
      }
    }
  }

  final AttendanceMonth month;
  final List<String> studentIds;

  /// The first date that may be edited (the academic year's start, as on
  /// the daily screen); earlier dates are read-only.
  final DateTime earliestEditableDate;

  /// Dates after this are read-only (no future attendance, as on the daily
  /// screen) and not counted.
  final DateTime today;

  /// studentId → dateKey → `present`/`absent`, as loaded (or as last saved).
  final Map<String, Map<String, String>> _saved = {};
  final Map<String, Set<String>> _leave;

  /// studentId → dateKey → drafted status.
  final Map<String, Map<String, String>> _drafts = {};

  String savedStatus(String studentId, String dateKey) => _saved[studentId]?[dateKey] ?? MonthlyAttendanceStatus.notMarked;

  bool isOnApprovedLeave(String studentId, String dateKey) => _leave[dateKey]?.contains(studentId) ?? false;

  bool isChanged(String studentId, String dateKey) => _drafts[studentId]?.containsKey(dateKey) ?? false;

  /// The draft if there is one, else the saved status.
  String effectiveStatus(String studentId, String dateKey) => _drafts[studentId]?[dateKey] ?? savedStatus(studentId, dateKey);

  /// What the cell shows: an unmarked date covered by an Approved leave is
  /// `on_leave`; an explicit record is always shown as it is.
  String displayStatus(String studentId, String dateKey) {
    final status = effectiveStatus(studentId, dateKey);
    return status == MonthlyAttendanceStatus.notMarked && isOnApprovedLeave(studentId, dateKey) ? MonthlyAttendanceStatus.onLeave : status;
  }

  /// Whether [date] may be edited: within the academic year and not in the
  /// future.
  bool isEditable(DateTime date) {
    final d = _day(date);
    return !d.isBefore(earliestEditableDate) && !d.isAfter(today);
  }

  /// Whether [date] counts in the summary at all (not in the future).
  bool isCounted(DateTime date) => !_day(date).isAfter(today);

  /// Whether Absent may be chosen: never on a date the student has an
  /// Approved leave for (as on the daily screen).
  bool canMarkAbsent(String studentId, String dateKey) => !isOnApprovedLeave(studentId, dateKey);

  /// Drafts [status] for [studentId] on [date]. Returns false (and changes
  /// nothing) for a read-only date, an unknown student, or Absent on an
  /// approved-leave date. Choosing the saved status again removes the draft.
  bool setStatus(String studentId, DateTime date, String status) {
    const allowed = {MonthlyAttendanceStatus.present, MonthlyAttendanceStatus.absent, MonthlyAttendanceStatus.notMarked};
    if (!allowed.contains(status) || !studentIds.contains(studentId) || !isEditable(date)) return false;
    final key = attendanceDateKey(date);
    if (status == MonthlyAttendanceStatus.absent && !canMarkAbsent(studentId, key)) return false;
    if (status == savedStatus(studentId, key)) {
      _drafts[studentId]?.remove(key);
      if (_drafts[studentId]?.isEmpty ?? false) _drafts.remove(studentId);
    } else {
      (_drafts[studentId] ??= {})[key] = status;
    }
    return true;
  }

  /// Every unsaved change, in student then date order.
  List<MonthlyAttendanceChange> get changes => [
        for (final id in studentIds)
          if (_drafts[id] case final drafts?)
            for (final key in (drafts.keys.toList()..sort()))
              MonthlyAttendanceChange(studentId: id, dateKey: key, from: savedStatus(id, key), to: drafts[key]!),
      ];

  bool get hasChanges => _drafts.values.any((d) => d.isNotEmpty);

  int get changeCount => _drafts.values.fold(0, (n, d) => n + d.length);

  void discardChanges() => _drafts.clear();

  /// After a successful save of [change]: it becomes the saved status.
  void markSaved(MonthlyAttendanceChange change) {
    _setSaved(change.studentId, change.dateKey, change.to);
    _drafts[change.studentId]?.remove(change.dateKey);
    if (_drafts[change.studentId]?.isEmpty ?? false) _drafts.remove(change.studentId);
  }

  /// After a conflict (someone else changed the record to [currentStatus]):
  /// the saved status becomes theirs, and the draft is kept for the
  /// administrator to review — unless it already matches.
  void markConflict(MonthlyAttendanceChange change, String currentStatus) {
    _setSaved(change.studentId, change.dateKey, currentStatus);
    if (currentStatus == change.to) {
      _drafts[change.studentId]?.remove(change.dateKey);
      if (_drafts[change.studentId]?.isEmpty ?? false) _drafts.remove(change.studentId);
    }
  }

  void _setSaved(String studentId, String dateKey, String status) {
    if (status == MonthlyAttendanceStatus.notMarked) {
      _saved[studentId]?.remove(dateKey);
    } else {
      (_saved[studentId] ??= {})[dateKey] = status;
    }
  }

  /// [studentId]'s month: every counted (not future) date is Present,
  /// Absent, On Leave or — only within the editable range, i.e. from the
  /// academic year's start — Not Marked.
  StudentMonthlySummary summaryFor(String studentId) {
    var present = 0, absent = 0, onLeave = 0, notMarked = 0;
    for (final date in month.days) {
      if (!isCounted(date)) continue;
      switch (displayStatus(studentId, attendanceDateKey(date))) {
        case MonthlyAttendanceStatus.present:
          present++;
        case MonthlyAttendanceStatus.absent:
          absent++;
        case MonthlyAttendanceStatus.onLeave:
          onLeave++;
        default:
          if (isEditable(date)) notMarked++;
      }
    }
    return StudentMonthlySummary(present: present, absent: absent, onLeave: onLeave, notMarked: notMarked);
  }

  MonthlyAttendanceTotals get totals {
    var present = 0, absent = 0, onLeave = 0, notMarked = 0;
    for (final id in studentIds) {
      final s = summaryFor(id);
      present += s.present;
      absent += s.absent;
      onLeave += s.onLeave;
      notMarked += s.notMarked;
    }
    return MonthlyAttendanceTotals(students: studentIds.length, present: present, absent: absent, onLeave: onLeave, notMarked: notMarked);
  }
}
