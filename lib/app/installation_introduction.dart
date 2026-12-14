import 'package:flutter/widgets.dart';
import 'app_services.dart';

/// Startup mounts the product immediately; supervision setup lives on Discover.
final class InstallationIntroduction extends StatelessWidget {
  const InstallationIntroduction({
    super.key,
    required this.services,
    required this.child,
  });

  final AppServices services;
  final Widget child;

  @override
  Widget build(BuildContext context) => child;
}
