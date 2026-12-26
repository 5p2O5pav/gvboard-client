import 'package:gvboard/views/dashboard/dedicated_dashboard.dart';
import 'package:material_ui/material_ui.dart';

class DashboardView extends StatelessWidget {
  const DashboardView({super.key, this.platform});

  /// Kept for callers/tests; the dedicated dashboard is the only layout.
  final Object? platform;

  @override
  Widget build(BuildContext context) => const DedicatedDashboardView();
}
