import 'package:flutter/material.dart';

/// Kept as a compatibility widget for existing screen constructors.
/// ORIXON branding and navigation controls are intentionally shown only
/// on the Home screen; Android system Back handles sub-screen navigation.
class OrixonLogoBackButton extends StatelessWidget {
  const OrixonLogoBackButton({
    super.key,
    required this.onPressed,
    this.size = 36,
  });

  final VoidCallback onPressed;
  final double size;

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}
