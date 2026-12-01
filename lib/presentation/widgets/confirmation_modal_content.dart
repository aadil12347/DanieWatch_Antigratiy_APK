import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:daniewatch_app/core/theme/app_theme.dart';
import 'liquid_tap_effect.dart';

class ConfirmationModalContent extends StatefulWidget {
  final String title;
  final String message;
  final String confirmLabel;
  final bool showDeviceDeleteToggle;
  final void Function(bool alsoDeleteFile) onConfirm;
  final VoidCallback onCancel;

  const ConfirmationModalContent({
    super.key,
    required this.title,
    required this.message,
    required this.confirmLabel,
    required this.showDeviceDeleteToggle,
    required this.onConfirm,
    required this.onCancel,
  });

  @override
  State<ConfirmationModalContent> createState() =>
      _ConfirmationModalContentState();
}

class _ConfirmationModalContentState extends State<ConfirmationModalContent> {
  bool _alsoDeleteFile = false; // OFF by default as requested

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(22),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  color: AppColors.warning.withValues(alpha: 0.14),
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: AppColors.warning.withValues(alpha: 0.30),
                  ),
                ),
                child: const Icon(
                  Icons.warning_amber_rounded,
                  color: AppColors.warning,
                  size: 20,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  widget.title,
                  style: GoogleFonts.plusJakartaSans(
                    color: AppColors.textPrimary,
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -0.3,
                  ),
                ),
              ),
              GestureDetector(
                onTap: widget.onCancel,
                behavior: HitTestBehavior.opaque,
                child: Container(
                  width: 32,
                  height: 32,
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.06),
                    shape: BoxShape.circle,
                    border: Border.all(color: AppColors.rimSubtle),
                  ),
                  child: const Icon(
                    Icons.close_rounded,
                    color: AppColors.textSecondary,
                    size: 17,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Text(
            widget.message,
            style: GoogleFonts.inter(
              color: AppColors.textSecondary,
              fontSize: 14,
              height: 1.5,
            ),
          ),
          if (widget.showDeviceDeleteToggle) ...[
            const SizedBox(height: 16),
            GestureDetector(
              onTap: () => setState(() => _alsoDeleteFile = !_alsoDeleteFile),
              behavior: HitTestBehavior.opaque,
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                decoration: BoxDecoration(
                  color: AppColors.surfaceElevated,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: _alsoDeleteFile
                        ? AppColors.primaryOnGlass.withValues(alpha: 0.45)
                        : AppColors.rimSubtle,
                  ),
                ),
                child: Row(
                  children: [
                    SizedBox(
                      width: 22,
                      height: 22,
                      child: Checkbox(
                        value: _alsoDeleteFile,
                        onChanged: (v) =>
                            setState(() => _alsoDeleteFile = v ?? false),
                        activeColor: AppColors.primary,
                        checkColor: Colors.white,
                        side: const BorderSide(
                          color: AppColors.rimMedium,
                          width: 1.5,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(5),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        'Also delete file from device storage',
                        style: GoogleFonts.inter(
                          color: AppColors.textPrimary,
                          fontSize: 13,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
          const SizedBox(height: 22),
          Row(
            children: [
              Expanded(
                child: LiquidTapEffect(
                  onTap: widget.onCancel,
                  child: Container(
                    height: 46,
                    decoration: BoxDecoration(
                      color: AppColors.surfaceElevated,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: AppColors.rimSubtle),
                    ),
                    alignment: Alignment.center,
                    child: Text(
                      'Cancel',
                      style: GoogleFonts.inter(
                        color: AppColors.textSecondary,
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: LiquidTapEffect(
                  onTap: () => widget.onConfirm(_alsoDeleteFile),
                  child: Container(
                    height: 46,
                    decoration: BoxDecoration(
                      color: AppColors.primary,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: Colors.white.withValues(alpha: 0.20),
                      ),
                    ),
                    alignment: Alignment.center,
                    child: Text(
                      widget.confirmLabel,
                      style: GoogleFonts.plusJakartaSans(
                        color: Colors.white,
                        fontSize: 14.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
