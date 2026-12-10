import 'fee_report.dart' show FeePaymentStatus;
import 'fee_structure_model.dart';
import 'student_fee_assignment_model.dart';

/// The Fees screen's two main tabs. An assignment belongs to exactly one,
/// by the rule the month sections already used: it is Monthly when it has
/// a fee month or its structure is a Monthly structure
/// (FeeMonth.isMonthlyStructure); otherwise it is a Term or One-time fee.
/// Nothing is stored: the category is derived from existing fields.
enum FeeCategory {
  termAndOneTime('Term & One-time Fees'),
  monthly('Monthly Fees');

  const FeeCategory(this.label);
  final String label;

  static FeeCategory of(StudentFeeAssignmentModel a, Set<String> monthlyStructureIds) =>
      a.feeMonth.isNotEmpty || monthlyStructureIds.contains(a.feeStructureId) ? monthly : termAndOneTime;
}

/// A structure's fee type, from its components' stored frequencies (the only
/// fee types the data holds: `monthly`, `term`, `oneTime`). Admission,
/// Annual or Registration are structure names, not types.
enum FeeType {
  monthly('Monthly'),
  term('Term'),
  oneTime('One-time'),
  mixed('Mixed'),

  /// No components, so no frequency to go by.
  none('No components');

  const FeeType(this.label);
  final String label;

  static FeeType ofStructure(FeeStructureModel s) {
    final frequencies = {for (final c in s.components) c.frequency};
    if (frequencies.isEmpty) return none;
    if (frequencies.length > 1) return mixed;
    return switch (frequencies.single) {
      'monthly' => monthly,
      'term' => term,
      'oneTime' => oneTime,
      // An unrecognised frequency is read as one-time, as
      // FeeComponentModel does for a missing one.
      _ => oneTime,
    };
  }

  /// structure id → its type, for every structure.
  static Map<String, FeeType> byStructure(Iterable<FeeStructureModel> structures) => {for (final s in structures) s.id: ofStructure(s)};
}

/// [a]'s payment status: the Reports' existing FeePaymentStatus rule
/// (paid when nothing is outstanding, partially paid when something was
/// collected, otherwise not paid — pending), from its stored amounts. A
/// cancelled assignment has none.
FeePaymentStatus? feeAssignmentPaymentStatus(StudentFeeAssignmentModel a) =>
    a.status.trim().toLowerCase() == 'cancelled' ? null : FeePaymentStatus.of(a.payableAmount, a.paidAmount, a.balanceAmount);
