import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:go_router/go_router.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/utils/toast_utils.dart';
import '../../../domain/models/support_ban.dart';
import '../../providers/support_provider.dart';

class CreateRequestScreen extends ConsumerStatefulWidget {
  const CreateRequestScreen({super.key});

  @override
  ConsumerState<CreateRequestScreen> createState() =>
      _CreateRequestScreenState();
}

class _CreateRequestScreenState extends ConsumerState<CreateRequestScreen> {
  final _messageController = TextEditingController();
  String _selectedCategory = 'add_movie_series';
  bool _isSubmitting = false;

  static const _categories = [
    (
      value: 'add_movie_series',
      label: 'Movie / Series',
      subtitle: 'Request new title',
      icon: Icons.movie_filter_rounded,
      color: AppColors.primaryOnGlass,
    ),
    (
      value: 'bug_report',
      label: 'Bug Report',
      subtitle: 'Playback or app issue',
      icon: Icons.bug_report_rounded,
      color: AppColors.error,
    ),
    (
      value: 'feature_request',
      label: 'Feature Idea',
      subtitle: 'Suggest improvement',
      icon: Icons.lightbulb_rounded,
      color: AppColors.warning,
    ),
    (
      value: 'other',
      label: 'Other Help',
      subtitle: 'General question',
      icon: Icons.chat_bubble_rounded,
      color: Color(0xFF38BDF8),
    ),
  ];

  @override
  void dispose() {
    _messageController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final ban = ref.read(currentUserBanProvider).valueOrNull;
    if (ban != null) {
      CustomToast.show(
        context,
        'You are blocked from creating support requests.',
        type: ToastType.error,
      );
      return;
    }

    final message = _messageController.text.trim();
    if (message.isEmpty) {
      CustomToast.show(
        context,
        'Please write a message first',
        type: ToastType.error,
      );
      return;
    }

    HapticFeedback.lightImpact();
    setState(() => _isSubmitting = true);

    final firstLine =
        message.contains('\n') ? message.split('\n').first : message;
    final subject =
        firstLine.length > 80 ? '${firstLine.substring(0, 80)}...' : firstLine;

    final service = ref.read(supportServiceProvider);
    final ticket = await service.createTicket(
      subject: subject,
      description: message,
      category: _selectedCategory,
    );

    if (!mounted) return;

    if (ticket != null) {
      CustomToast.show(context, 'Request sent!', type: ToastType.success);
      context.pushReplacement('/requests/chat/${ticket.id}');
    } else {
      setState(() => _isSubmitting = false);
      ref.read(banRefreshTickProvider.notifier).state++;
      CustomToast.show(
        context,
        'Could not submit request. Please try again.',
        type: ToastType.error,
      );
    }
  }

  void _navigateBack() {
    if (context.canPop()) {
      context.pop();
    } else {
      context.go('/requests');
    }
  }

  @override
  Widget build(BuildContext context) {
    final currentBan = ref.watch(currentUserBanProvider).valueOrNull;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        _navigateBack();
      },
      child: Scaffold(
        backgroundColor: AppColors.background,
        appBar: AppBar(
          backgroundColor: AppColors.surface,
          surfaceTintColor: Colors.transparent,
          elevation: 0,
          leading: IconButton(
            icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 19),
            onPressed: _navigateBack,
          ),
          title: Text(
            'New Support Request',
            style: GoogleFonts.plusJakartaSans(
              fontSize: 17.5,
              fontWeight: FontWeight.w800,
              letterSpacing: -0.3,
            ),
          ),
          bottom: const PreferredSize(
            preferredSize: Size.fromHeight(1),
            child: Divider(height: 1, thickness: 1, color: AppColors.divider),
          ),
        ),
        body: currentBan != null
            ? _buildBlockedState(currentBan)
            : SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(18, 18, 18, 36),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'WHAT DO YOU NEED HELP WITH?',
                      style: GoogleFonts.inter(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: AppColors.textMuted,
                        letterSpacing: 0.8,
                      ),
                    ),
                    const SizedBox(height: 10),
                    _buildCategoryGrid(),
                    const SizedBox(height: 24),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          'YOUR MESSAGE',
                          style: GoogleFonts.inter(
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                            color: AppColors.textMuted,
                            letterSpacing: 0.8,
                          ),
                        ),
                        ValueListenableBuilder<TextEditingValue>(
                          valueListenable: _messageController,
                          builder: (_, val, __) => Text(
                            '${val.text.trim().length} chars',
                            style: GoogleFonts.inter(
                              fontSize: 11,
                              color: AppColors.textHint,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    _buildMessageInput(),
                    const SizedBox(height: 24),
                    _buildSubmitButton(),
                  ],
                ),
              ),
      ),
    );
  }

  Widget _buildBlockedState(SupportBan ban) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Container(
          padding: const EdgeInsets.all(24),
          decoration: BoxDecoration(
            color: AppColors.surface,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: AppColors.glassBorderRed),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 64,
                height: 64,
                decoration: BoxDecoration(
                  color: AppColors.errorBg,
                  shape: BoxShape.circle,
                  border: Border.all(color: AppColors.glassBorderRed),
                ),
                child: const Icon(
                  Icons.block_rounded,
                  size: 32,
                  color: AppColors.primaryOnGlass,
                ),
              ),
              const SizedBox(height: 16),
              Text(
                'Support Access Restricted',
                style: GoogleFonts.plusJakartaSans(
                  fontSize: 18,
                  fontWeight: FontWeight.w800,
                  color: AppColors.textPrimary,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                ban.reason.isNotEmpty
                    ? 'You have been blocked from contacting support.\nReason: ${ban.reason}'
                    : 'You have been blocked from creating new support requests or sending messages.',
                textAlign: TextAlign.center,
                style: GoogleFonts.inter(
                  fontSize: 13.5,
                  color: AppColors.textSecondary,
                  height: 1.5,
                ),
              ),
              const SizedBox(height: 20),
              OutlinedButton(
                onPressed: _navigateBack,
                style: OutlinedButton.styleFrom(
                  foregroundColor: AppColors.textPrimary,
                  side: const BorderSide(color: AppColors.rimMedium),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 24,
                    vertical: 12,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                child: Text(
                  'Go Back',
                  style: GoogleFonts.inter(fontWeight: FontWeight.w600),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildCategoryGrid() {
    return GridView.builder(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 2,
        mainAxisSpacing: 10,
        crossAxisSpacing: 10,
        childAspectRatio: 2.05,
      ),
      itemCount: _categories.length,
      itemBuilder: (_, idx) {
        final cat = _categories[idx];
        final active = _selectedCategory == cat.value;
        return GestureDetector(
          onTap: () {
            HapticFeedback.selectionClick();
            setState(() => _selectedCategory = cat.value);
          },
          child: AnimatedContainer(
            duration: AppMotion.fast,
            curve: AppMotion.easeOut,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: active
                  ? cat.color.withValues(alpha: 0.12)
                  : AppColors.surfaceElevated,
              borderRadius: BorderRadius.circular(15),
              border: Border.all(
                color: active
                    ? cat.color.withValues(alpha: 0.6)
                    : AppColors.rimSubtle,
                width: active ? 1.4 : 1,
              ),
            ),
            child: Row(
              children: [
                Container(
                  width: 34,
                  height: 34,
                  decoration: BoxDecoration(
                    color: cat.color.withValues(alpha: active ? 0.2 : 0.12),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(cat.icon, size: 18, color: cat.color),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text(
                        cat.label,
                        style: GoogleFonts.plusJakartaSans(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          color: AppColors.textPrimary,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 1),
                      Text(
                        cat.subtitle,
                        style: GoogleFonts.inter(
                          fontSize: 10.5,
                          color: AppColors.textMuted,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  String _getHintForCategory(String category) {
    switch (category) {
      case 'add_movie_series':
        return 'Example: Please add "Interstellar (2014)" or "Breaking Bad Season 5"...';
      case 'bug_report':
        return 'Tell us what happened, which movie/screen, and any error shown...';
      case 'feature_request':
        return 'Share the feature or improvement you would love to see...';
      default:
        return 'Write your question or message for the DanieWatch team...';
    }
  }

  Widget _buildMessageInput() {
    return Container(
      decoration: BoxDecoration(
        color: AppColors.surfaceElevated,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.rimSubtle),
      ),
      child: TextField(
        controller: _messageController,
        maxLines: 6,
        minLines: 5,
        textCapitalization: TextCapitalization.sentences,
        style: GoogleFonts.inter(
          fontSize: 14.5,
          color: AppColors.textPrimary,
          height: 1.5,
        ),
        decoration: InputDecoration(
          hintText: _getHintForCategory(_selectedCategory),
          hintStyle: GoogleFonts.inter(
            fontSize: 13.5,
            color: AppColors.textHint,
            height: 1.45,
          ),
          border: InputBorder.none,
          enabledBorder: InputBorder.none,
          focusedBorder: InputBorder.none,
          filled: false,
          contentPadding: const EdgeInsets.all(16),
        ),
      ),
    );
  }

  Widget _buildSubmitButton() {
    return ValueListenableBuilder<TextEditingValue>(
      valueListenable: _messageController,
      builder: (_, value, __) {
        final canSubmit = value.text.trim().isNotEmpty && !_isSubmitting;
        return GestureDetector(
          onTap: canSubmit ? _submit : null,
          child: AnimatedContainer(
            duration: AppMotion.fast,
            width: double.infinity,
            padding: const EdgeInsets.symmetric(vertical: 15),
            decoration: BoxDecoration(
              gradient: canSubmit
                  ? const LinearGradient(
                      colors: [AppColors.primary, AppColors.primaryHover],
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                    )
                  : null,
              color: canSubmit ? null : AppColors.surfaceElevated,
              borderRadius: BorderRadius.circular(15),
              border: Border.all(
                color: canSubmit
                    ? AppColors.glassHighlightRed
                    : AppColors.rimSubtle,
              ),
              boxShadow: canSubmit
                  ? const [
                      BoxShadow(
                        color: AppColors.primaryGlow,
                        blurRadius: 16,
                        offset: Offset(0, 4),
                      ),
                    ]
                  : null,
            ),
            child: Center(
              child: _isSubmitting
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(
                        color: Colors.white,
                        strokeWidth: 2.2,
                      ),
                    )
                  : Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.send_rounded,
                          color: canSubmit ? Colors.white : AppColors.textHint,
                          size: 18,
                        ),
                        const SizedBox(width: 8),
                        Text(
                          'Start Conversation',
                          style: GoogleFonts.plusJakartaSans(
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                            color:
                                canSubmit ? Colors.white : AppColors.textHint,
                          ),
                        ),
                      ],
                    ),
            ),
          ),
        );
      },
    );
  }
}
