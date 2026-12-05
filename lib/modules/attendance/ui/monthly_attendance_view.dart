import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../../core/theme/app_colors.dart';
import '../../admin/settings/models/school_settings_model.dart' show kDefaultSchoolId;
import '../../admin/settings/providers/academic_year_provider.dart';
import '../../auth/providers/auth_provider.dart';
import '../../finance/widgets/finance_summary_card.dart';
import '../../leave/services/leave_service.dart';
import '../data/monthly_attendance.dart';
import '../providers/attendance_provider.dart';
import 'unsaved_changes_page_guard.dart';

/// Asks whether to discard Monthly attendance's unsaved changes; true to
/// discard. Shared by the view and the Admin Attendance screen (switching
/// view or class filter).
Future<bool> confirmDiscardMonthlyChanges(BuildContext context) async =>
    await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Discard unsaved attendance changes?'),
        content: const Text('Your monthly attendance changes have not been saved.'),
        actions: [
          TextButton(key: const Key('monthly-keep-editing'), onPressed: () => Navigator.pop(context, false), child: const Text('Keep editing')),
          FilledButton(key: const Key('monthly-discard-confirm'), onPressed: () => Navigator.pop(context, true), child: const Text('Discard')),
        ],
      ),
    ) ==
    true;

/// Monthly student attendance for the Admin Attendance screen: [students]
/// (already filtered by the screen's class/group chips) as rows, the
/// month's dates as columns. Reads and writes the existing daily attendance
/// records only; saves only the cells changed, each in a transaction that
/// never overwrites another administrator's change.
class MonthlyAttendanceView extends ConsumerStatefulWidget {
  const MonthlyAttendanceView({
    super.key,
    required this.students,
    required this.classNameOf,
    required this.leaveService,
    this.onDirtyChanged,
    this.clock = DateTime.now,
    this.initialMonth,
  });

  final List<QueryDocumentSnapshot<Map<String, dynamic>>> students;

  /// The class name shown under a student's name ('' or '-' for none).
  final String Function(Map<String, dynamic> studentData) classNameOf;

  final LeaveService leaveService;

  /// Told whenever unsaved changes appear or disappear.
  final ValueChanged<bool>? onDirtyChanged;

  /// "Today" (tests use a fixed date).
  final DateTime Function() clock;

  /// The month first shown; the current month when null.
  final AttendanceMonth? initialMonth;

  @override
  ConsumerState<MonthlyAttendanceView> createState() => _MonthlyAttendanceViewState();
}

class _MonthlyAttendanceViewState extends ConsumerState<MonthlyAttendanceView> {
  static const _rowHeight = 52.0;
  static const _cellWidth = 44.0;
  static const _saveBatch = 8;

  late AttendanceMonth _month = widget.initialMonth ?? AttendanceMonth.of(widget.clock());
  late final Map<String, Map<String, dynamic>> _studentData = {for (final s in widget.students) s.id: s.data()};
  late final List<String> _studentIds = [for (final s in widget.students) s.id];
  final _horizontal = ScrollController();

  MonthlyAttendanceSheet? _sheet;
  bool _loading = true;
  bool _saving = false;
  String? _loadError;
  String? _saveMessage;
  bool _saveMessageIsError = false;
  bool _leaveUnavailable = false;
  Set<String> _conflicts = {};
  Set<String> _failed = {};
  DateTime? _earliestEditable;
  bool _lastDirty = false;

  AttendanceMonth get _currentMonth => AttendanceMonth.of(widget.clock());

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    setUnsavedChangesPageGuard(false);
    _horizontal.dispose();
    super.dispose();
  }

  String _cellId(String studentId, String dateKey) => '$studentId|$dateKey';

  void _dirtyMaybeChanged() {
    final dirty = _sheet?.hasChanges ?? false;
    if (dirty == _lastDirty) return;
    _lastDirty = dirty;
    setUnsavedChangesPageGuard(dirty);
    widget.onDirtyChanged?.call(dirty);
  }

  Future<DateTime> _resolveEarliestEditable() async {
    if (_earliestEditable case final known?) return known;
    DateTime? start;
    try {
      start = (await ref.read(academicYearServiceProvider).getCurrentAcademicYear(schoolId: kDefaultSchoolId))?.startDate;
    } catch (_) {
      start = null;
    }
    // The same rule as the daily screen's date picker: the current
    // Academic Year's start, else its existing June-1 fallback.
    return _earliestEditable = start ?? ref.read(attendanceServiceProvider).getAcademicYearStart(widget.clock());
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _loadError = null;
      _saveMessage = null;
      _conflicts = {};
      _failed = {};
    });
    final month = _month;
    try {
      final records = await ref.read(attendanceServiceProvider).getStudentAttendanceForMonth(year: month.year, month: month.month);
      // Best-effort, as on the daily screen: leave that can't be read only
      // hides the On Leave indicator; attendance still loads.
      var leave = <String, Set<String>>{};
      var leaveUnavailable = false;
      try {
        leave = await widget.leaveService.getStudentIdsOnApprovedLeaveForRange(startDate: month.firstDay, endDate: month.lastDay);
      } catch (_) {
        leaveUnavailable = true;
      }
      final earliest = await _resolveEarliestEditable();
      if (!mounted || month != _month) return;
      setState(() {
        _sheet = MonthlyAttendanceSheet(
          month: month,
          studentIds: _studentIds,
          records: records,
          studentIdsOnLeaveByDate: leave,
          earliestEditableDate: earliest,
          today: widget.clock(),
        );
        _leaveUnavailable = leaveUnavailable;
        _loading = false;
      });
    } catch (_) {
      if (!mounted || month != _month) return;
      setState(() {
        _sheet = null;
        _loadError = "Attendance for ${month.label} couldn't be loaded. Check your connection and try again.";
        _loading = false;
      });
    }
    _dirtyMaybeChanged();
  }

  Future<void> _goToMonth(AttendanceMonth month) async {
    if (month == _month || month.isAfter(_currentMonth) || _saving) return;
    if (_sheet?.hasChanges ?? false) {
      if (!await confirmDiscardMonthlyChanges(context)) return;
      _sheet?.discardChanges();
      _dirtyMaybeChanged();
    }
    if (!mounted) return;
    setState(() => _month = month);
    await _load();
  }

  Future<void> _editCell(String studentId, DateTime date) async {
    final sheet = _sheet;
    if (sheet == null || _saving || !sheet.isEditable(date)) return;
    final key = attendanceDateKey(date);
    final name = _studentData[studentId]?['name']?.toString() ?? '';
    final onLeave = sheet.isOnApprovedLeave(studentId, key);
    final current = sheet.effectiveStatus(studentId, key);
    final choice = await showDialog<String>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text('${name.isEmpty ? 'Student' : name} · ${DateFormat('EEE d MMM yyyy').format(date)}'),
        children: [
          if (onLeave)
            const Padding(
              padding: EdgeInsets.fromLTRB(24, 0, 24, 8),
              child: Text('Approved leave on this date: it can be marked Present, but not Absent.', style: TextStyle(fontSize: 12, color: AppColors.textSecondary)),
            ),
          _choice(context, 'Present', MonthlyAttendanceStatus.present, current, enabled: true),
          _choice(context, 'Absent', MonthlyAttendanceStatus.absent, current, enabled: !onLeave),
          _choice(context, 'Clear (not marked)', MonthlyAttendanceStatus.notMarked, current, enabled: true),
        ],
      ),
    );
    if (choice == null || !mounted) return;
    setState(() {
      if (sheet.setStatus(studentId, date, choice)) {
        _conflicts.remove(_cellId(studentId, key));
        _failed.remove(_cellId(studentId, key));
      }
    });
    _dirtyMaybeChanged();
  }

  Widget _choice(BuildContext context, String label, String status, String current, {required bool enabled}) => SimpleDialogOption(
        key: Key('monthly-choice-$status'),
        onPressed: enabled ? () => Navigator.pop(context, status) : null,
        child: Row(
          children: [
            Icon(current == status ? Icons.radio_button_checked : Icons.radio_button_unchecked, size: 18, color: enabled ? AppColors.primary : Colors.grey),
            const SizedBox(width: 12),
            Flexible(child: Text(label, style: TextStyle(color: enabled ? null : Colors.grey))),
          ],
        ),
      );

  Future<void> _discard() async {
    if (!(_sheet?.hasChanges ?? false) || _saving) return;
    if (!await confirmDiscardMonthlyChanges(context)) return;
    setState(() {
      _sheet?.discardChanges();
      _conflicts = {};
      _failed = {};
      _saveMessage = null;
    });
    _dirtyMaybeChanged();
  }

  Future<void> _save() async {
    final sheet = _sheet;
    if (sheet == null || !sheet.hasChanges || _saving) return;
    final user = ref.read(currentUserProvider);
    if (user == null) {
      setState(() {
        _saveMessage = 'You are not signed in, so attendance could not be saved. Your changes are kept.';
        _saveMessageIsError = true;
      });
      return;
    }
    final service = ref.read(attendanceServiceProvider);
    final changes = sheet.changes;
    setState(() {
      _saving = true;
      _saveMessage = null;
    });
    var saved = 0;
    final conflicts = <String>{};
    final failed = <String>{};
    for (var i = 0; i < changes.length; i += _saveBatch) {
      final batch = changes.sublist(i, i + _saveBatch > changes.length ? changes.length : i + _saveBatch);
      await Future.wait(batch.map((change) async {
        final data = _studentData[change.studentId] ?? const <String, dynamic>{};
        final id = _cellId(change.studentId, change.dateKey);
        try {
          final outcome = await service.saveAdminAttendanceIfUnchanged(
            entityType: 'student',
            entityId: change.studentId,
            entityName: data['name']?.toString() ?? '',
            classId: data['classId']?.toString() ?? '',
            expectedStatus: change.from,
            status: change.to,
            selectedDate: DateTime.parse(change.dateKey),
            markedBy: user.id,
          );
          if (outcome.conflict) {
            sheet.markConflict(change, outcome.currentStatus!);
            if (sheet.isChanged(change.studentId, change.dateKey)) conflicts.add(id);
          } else {
            sheet.markSaved(change);
            saved++;
          }
        } catch (_) {
          failed.add(id);
        }
      }));
    }
    if (!mounted) return;
    final parts = <String>[
      if (saved > 0) '$saved ${saved == 1 ? 'change' : 'changes'} saved.',
      if (conflicts.isNotEmpty)
        '${conflicts.length} not saved because another administrator changed ${conflicts.length == 1 ? 'that day' : 'those days'} first — they are highlighted with the current value; review and save again.',
      if (failed.isNotEmpty) "${failed.length} couldn't be saved (connection or permission problem) and ${failed.length == 1 ? 'is' : 'are'} kept — try again.",
    ];
    setState(() {
      _saving = false;
      _conflicts = conflicts;
      _failed = failed;
      _saveMessageIsError = conflicts.isNotEmpty || failed.isNotEmpty;
      _saveMessage = parts.isEmpty ? 'Nothing needed saving.' : parts.join(' ');
    });
    _dirtyMaybeChanged();
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
      content: Text(_saveMessageIsError ? 'Some attendance changes were not saved — see the message above the grid.' : 'Monthly attendance saved.'),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final dirty = _sheet?.hasChanges ?? false;
    return PopScope(
      canPop: !dirty,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        final navigator = Navigator.of(context);
        if (await confirmDiscardMonthlyChanges(context)) {
          setState(() => _sheet?.discardChanges());
          _dirtyMaybeChanged();
          // Leave once this page has rebuilt without unsaved changes (and so
          // no longer blocks the pop).
          WidgetsBinding.instance.addPostFrameCallback((_) => navigator.maybePop());
        }
      },
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _monthControls(),
          const SizedBox(height: 16),
          if (_loading)
            const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator()))
          else if (_loadError != null)
            _LoadError(message: _loadError!, onRetry: _load)
          else if (_sheet != null) ..._content(_sheet!),
        ],
      ),
    );
  }

  Widget _monthControls() {
    final current = _currentMonth;
    final years = [for (var y = current.year - 5; y <= current.year; y++) y];
    if (!years.contains(_month.year)) years.insert(0, _month.year);
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        IconButton(key: const Key('monthly-prev'), tooltip: 'Previous month', onPressed: _saving ? null : () => _goToMonth(_month.previous), icon: const Icon(Icons.chevron_left)),
        DropdownButton<int>(
          key: const Key('monthly-month'),
          value: _month.month,
          onChanged: _saving ? null : (m) => m == null ? null : _goToMonth(AttendanceMonth(_month.year, m)),
          items: [
            for (var m = 1; m <= 12; m++)
              DropdownMenuItem(
                value: m,
                enabled: !AttendanceMonth(_month.year, m).isAfter(current),
                child: Text(DateFormat('MMMM').format(DateTime(2000, m))),
              ),
          ],
        ),
        DropdownButton<int>(
          key: const Key('monthly-year'),
          value: _month.year,
          onChanged: _saving
              ? null
              : (y) {
                  if (y == null) return;
                  final target = AttendanceMonth(y, _month.month);
                  _goToMonth(target.isAfter(current) ? current : target);
                },
          items: [for (final y in years) DropdownMenuItem(value: y, child: Text('$y'))],
        ),
        IconButton(
          key: const Key('monthly-next'),
          tooltip: 'Next month',
          onPressed: !_saving && !_month.next.isAfter(current) ? () => _goToMonth(_month.next) : null,
          icon: const Icon(Icons.chevron_right),
        ),
        Text(_month.label, key: const Key('monthly-label'), style: const TextStyle(fontWeight: FontWeight.w600, color: AppColors.textPrimary)),
      ],
    );
  }

  List<Widget> _content(MonthlyAttendanceSheet sheet) {
    final totals = sheet.totals;
    return [
      const Text('Monthly Summary', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: AppColors.textPrimary)),
      const SizedBox(height: 12),
      Wrap(
        spacing: 12,
        runSpacing: 12,
        children: [
          for (final (key, label, value, icon, color) in [
            ('students', 'Students', '${totals.students}', Icons.groups_outlined, AppColors.primary),
            ('present', 'Present', '${totals.present}', Icons.check_circle_outline, AppColors.secondary),
            ('absent', 'Absent', '${totals.absent}', Icons.cancel_outlined, const Color(0xFFD32F2F)),
            ('leave', 'On Leave', '${totals.onLeave}', Icons.beach_access_outlined, const Color(0xFF1565C0)),
            ('not-marked', 'Not Marked', '${totals.notMarked}', Icons.help_outline, const Color(0xFFB26A00)),
            ('percentage', 'Attendance', formatAttendancePercentage(totals.percentage), Icons.percent, AppColors.primary),
          ])
            SizedBox(key: Key('monthly-total-$key'), width: 170, child: FinanceSummaryCard(label: label, value: value, icon: icon, color: color)),
        ],
      ),
      const SizedBox(height: 8),
      const Text(
        'Attendance % = Present ÷ (Present + Absent). Approved leave and unmarked days are not counted in it. '
        'Not Marked counts days from the academic-year start up to today with no record. Weekends are shaded '
        'but counted as ordinary days: no school holiday calendar is applied.',
        key: Key('monthly-denominator-note'),
        style: TextStyle(fontSize: 12, color: AppColors.textSecondary),
      ),
      if (_leaveUnavailable) ...[
        const SizedBox(height: 8),
        const Text('Approved leave could not be loaded, so leave days are not shown this time.', style: TextStyle(fontSize: 12, color: Color(0xFFB26A00))),
      ],
      const SizedBox(height: 20),
      if (sheet.studentIds.isEmpty)
        const _EmptyStudents()
      else ...[
        _saveBar(sheet),
        const SizedBox(height: 12),
        _grid(sheet),
        const SizedBox(height: 20),
        const Text('Student Summary', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: AppColors.textPrimary)),
        const SizedBox(height: 8),
        for (final id in sheet.studentIds) _StudentSummaryRow(key: Key('monthly-summary-$id'), name: _studentData[id]?['name']?.toString() ?? '', summary: sheet.summaryFor(id)),
      ],
    ];
  }

  Widget _saveBar(MonthlyAttendanceSheet sheet) {
    final count = sheet.changeCount;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (_saveMessage != null)
          Container(
            key: const Key('monthly-save-message'),
            width: double.infinity,
            margin: const EdgeInsets.only(bottom: 10),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: (_saveMessageIsError ? const Color(0xFFD32F2F) : AppColors.secondary).withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Text(_saveMessage!, style: TextStyle(fontSize: 13, color: _saveMessageIsError ? const Color(0xFFB71C1C) : AppColors.textPrimary)),
          ),
        if (count > 0)
          const Padding(
            padding: EdgeInsets.only(bottom: 8),
            child: Text(
              'You have unsaved changes. Leaving through the menu discards them — save first.',
              key: Key('monthly-unsaved-banner'),
              style: TextStyle(fontSize: 12, color: Color(0xFFB26A00), fontWeight: FontWeight.w600),
            ),
          ),
        Wrap(
          spacing: 12,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(count == 0 ? 'No unsaved changes' : '$count unsaved ${count == 1 ? 'change' : 'changes'}', key: const Key('monthly-change-count')),
            OutlinedButton(key: const Key('monthly-discard'), onPressed: count == 0 || _saving ? null : _discard, child: const Text('Discard')),
            FilledButton.icon(
              key: const Key('monthly-save'),
              style: FilledButton.styleFrom(backgroundColor: AppColors.primary),
              onPressed: count == 0 || _saving ? null : _save,
              icon: _saving ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white)) : const Icon(Icons.save),
              label: Text(_saving ? 'Saving…' : 'Save changes'),
            ),
          ],
        ),
      ],
    );
  }

  Widget _grid(MonthlyAttendanceSheet sheet) {
    final days = sheet.month.days;
    final today = DateTime(widget.clock().year, widget.clock().month, widget.clock().day);
    return LayoutBuilder(builder: (context, constraints) {
      final nameWidth = constraints.maxWidth < 600 ? 132.0 : 210.0;
      return Container(
        decoration: BoxDecoration(color: AppColors.card, borderRadius: BorderRadius.circular(12), border: Border.all(color: Colors.black.withValues(alpha: 0.08))),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Student column: stays in place while the dates scroll.
            SizedBox(
              width: nameWidth,
              child: Column(
                children: [
                  _headerBox(const Text('Student', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 12)), width: nameWidth, alignment: Alignment.centerLeft),
                  for (final id in sheet.studentIds) _nameCell(id, nameWidth),
                ],
              ),
            ),
            Expanded(
              child: Scrollbar(
                controller: _horizontal,
                thumbVisibility: true,
                child: SingleChildScrollView(
                  controller: _horizontal,
                  scrollDirection: Axis.horizontal,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(children: [for (final d in days) _dayHeader(d, today)]),
                      for (final id in sheet.studentIds) Row(children: [for (final d in days) _cell(sheet, id, d)]),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      );
    });
  }

  Widget _headerBox(Widget child, {required double width, Alignment alignment = Alignment.center, Color? color}) => Container(
        width: width,
        height: _rowHeight,
        alignment: alignment,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        decoration: BoxDecoration(color: color, border: Border(bottom: BorderSide(color: Colors.black.withValues(alpha: 0.08)))),
        child: child,
      );

  Widget _nameCell(String id, double width) {
    final data = _studentData[id] ?? const <String, dynamic>{};
    final name = data['name']?.toString() ?? '';
    final className = widget.classNameOf(data);
    final subtitle = [data['admissionNo']?.toString() ?? '', className].where((v) => v.isNotEmpty && v != '-').join(' • ');
    return _headerBox(
      Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(name.isEmpty ? '-' : name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
          if (subtitle.isNotEmpty) Text(subtitle, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 11, color: AppColors.textSecondary)),
        ],
      ),
      width: width,
      alignment: Alignment.centerLeft,
    );
  }

  bool _isWeekend(DateTime d) => d.weekday == DateTime.saturday || d.weekday == DateTime.sunday;

  Widget _dayHeader(DateTime d, DateTime today) {
    final isToday = d == today;
    return _headerBox(
      Column(
        key: Key('monthly-day-${attendanceDateKey(d)}'),
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Text('${d.day}', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 12, color: isToday ? AppColors.primary : AppColors.textPrimary)),
          Text(DateFormat('EEE').format(d).substring(0, 2), style: const TextStyle(fontSize: 10, color: AppColors.textSecondary)),
        ],
      ),
      width: _cellWidth,
      color: _isWeekend(d) ? Colors.black.withValues(alpha: 0.04) : null,
    );
  }

  Widget _cell(MonthlyAttendanceSheet sheet, String studentId, DateTime d) {
    final key = attendanceDateKey(d);
    final status = sheet.displayStatus(studentId, key);
    final editable = sheet.isEditable(d);
    final changed = sheet.isChanged(studentId, key);
    final id = _cellId(studentId, key);
    final conflict = _conflicts.contains(id);
    final failed = _failed.contains(id);
    final (label, color) = switch (status) {
      MonthlyAttendanceStatus.present => ('P', AppColors.secondary),
      MonthlyAttendanceStatus.absent => ('A', const Color(0xFFD32F2F)),
      MonthlyAttendanceStatus.onLeave => ('L', const Color(0xFF1565C0)),
      _ => ('–', Colors.grey),
    };
    final borderColor = conflict || failed ? const Color(0xFFD32F2F) : changed ? const Color(0xFFB26A00) : null;
    final semantics = '${_studentData[studentId]?['name'] ?? ''} ${DateFormat('d MMM').format(d)}: ${switch (status) {
      MonthlyAttendanceStatus.present => 'present',
      MonthlyAttendanceStatus.absent => 'absent',
      MonthlyAttendanceStatus.onLeave => 'on leave',
      _ => 'not marked',
    }}${changed ? ', unsaved' : ''}${conflict ? ', changed by someone else' : ''}';
    return Semantics(
      label: semantics,
      button: editable,
      child: InkWell(
        key: Key('monthly-cell-$studentId-$key'),
        onTap: editable && !_saving ? () => _editCell(studentId, d) : null,
        child: Container(
          width: _cellWidth,
          height: _rowHeight,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: _isWeekend(d) ? Colors.black.withValues(alpha: 0.04) : null,
            border: Border(bottom: BorderSide(color: Colors.black.withValues(alpha: 0.06))),
          ),
          child: Container(
            width: 32,
            height: 32,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: status == MonthlyAttendanceStatus.notMarked ? null : color.withValues(alpha: editable ? 0.14 : 0.07),
              borderRadius: BorderRadius.circular(8),
              border: borderColor == null ? null : Border.all(color: borderColor, width: 2),
            ),
            child: Text(
              label,
              style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13, color: editable ? color : color.withValues(alpha: 0.5)),
            ),
          ),
        ),
      ),
    );
  }
}

class _StudentSummaryRow extends StatelessWidget {
  const _StudentSummaryRow({super.key, required this.name, required this.summary});

  final String name;
  final StudentMonthlySummary summary;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(color: AppColors.card, borderRadius: BorderRadius.circular(10), border: Border.all(color: Colors.black.withValues(alpha: 0.06))),
      child: Wrap(
        spacing: 16,
        runSpacing: 4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          SizedBox(width: 180, child: Text(name.isEmpty ? '-' : name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600))),
          Text('Present ${summary.present}'),
          Text('Absent ${summary.absent}'),
          Text('On Leave ${summary.onLeave}'),
          Text('Not Marked ${summary.notMarked}'),
          Text('Attendance ${formatAttendancePercentage(summary.percentage)}', style: const TextStyle(fontWeight: FontWeight.w600)),
        ],
      ),
    );
  }
}

class _LoadError extends StatelessWidget {
  const _LoadError({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) => Column(
        key: const Key('monthly-load-error'),
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(message, style: const TextStyle(color: Color(0xFFB71C1C))),
          const SizedBox(height: 8),
          OutlinedButton.icon(key: const Key('monthly-retry'), onPressed: onRetry, icon: const Icon(Icons.refresh), label: const Text('Retry')),
        ],
      );
}

class _EmptyStudents extends StatelessWidget {
  const _EmptyStudents();

  @override
  Widget build(BuildContext context) => Container(
        key: const Key('monthly-empty'),
        width: double.infinity,
        padding: const EdgeInsets.symmetric(vertical: 40, horizontal: 24),
        decoration: BoxDecoration(color: AppColors.card, borderRadius: BorderRadius.circular(16), border: Border.all(color: Colors.black.withValues(alpha: 0.06))),
        child: const Column(
          children: [
            Icon(Icons.groups_outlined, size: 36, color: AppColors.textSecondary),
            SizedBox(height: 12),
            Text('No students found', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 15)),
            SizedBox(height: 4),
            Text('No students match the selected class or filters.', style: TextStyle(fontSize: 13, color: AppColors.textSecondary)),
          ],
        ),
      );
}
