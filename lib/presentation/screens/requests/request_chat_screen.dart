import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:go_router/go_router.dart';
import 'package:cached_network_image/cached_network_image.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/utils/toast_utils.dart';
import '../../../domain/models/support_ban.dart';
import '../../../domain/models/support_message.dart';
import '../../../domain/models/support_ticket.dart';
import '../../providers/support_provider.dart';
import '../../providers/admin_provider.dart';

class RequestChatScreen extends ConsumerStatefulWidget {
  final String ticketId;
  const RequestChatScreen({super.key, required this.ticketId});

  @override
  ConsumerState<RequestChatScreen> createState() => _RequestChatScreenState();
}

class _RequestChatScreenState extends ConsumerState<RequestChatScreen> {
  final _messageController = TextEditingController();
  final _scrollController = ScrollController();
  final _focusNode = FocusNode();

  bool _isSending = false;
  bool _isBanActionBusy = false;
  bool _showQuickReplies = false;
  bool _showScrollToBottom = false;
  int _lastMessageCount = 0;
  bool _hasMarkedInitialRead = false;

  static const _quickReplies = [
    'Added! Please check now 🎬',
    'We are looking into this right now.',
    'Fixed! Please refresh or restart the app.',
    'Could you share a bit more detail?',
    'Thank you for letting us know!',
  ];

  static const _banReasonPresets = [
    'Spam / flooding',
    'Abusive language',
    'Repeated invalid requests',
    'Policy violation',
  ];

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    Future.delayed(const Duration(milliseconds: 450), () {
      if (mounted) {
        _markAsRead();
        _hasMarkedInitialRead = true;
      }
    });
  }

  @override
  void dispose() {
    _scrollController.removeListener(_onScroll);
    _messageController.dispose();
    _scrollController.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scrollController.hasClients) return;
    final max = _scrollController.position.maxScrollExtent;
    final current = _scrollController.offset;
    final shouldShow = (max - current) > 180;
    if (shouldShow != _showScrollToBottom) {
      setState(() => _showScrollToBottom = shouldShow);
    }
  }

  Future<void> _markAsRead() async {
    final isAdmin = await ref.read(isAdminProvider.future);
    if (!mounted) return;
    await ref.read(supportServiceProvider).markTicketRead(
          widget.ticketId,
          isAdmin: isAdmin,
        );
    if (!mounted) return;
    await ref.read(supportServiceProvider).markMessagesRead(
          widget.ticketId,
          isAdmin: isAdmin,
        );
  }

  Future<void> _sendMessage() async {
    final text = _messageController.text.trim();
    if (text.isEmpty || _isSending) return;

    final isAdmin = await ref.read(isAdminProvider.future);
    if (!mounted) return;

    if (!isAdmin && ref.read(currentUserBanProvider).valueOrNull != null) {
      CustomToast.show(
        context,
        'You are blocked from sending support messages.',
        type: ToastType.error,
      );
      return;
    }

    HapticFeedback.selectionClick();
    setState(() => _isSending = true);

    final result = await ref.read(supportServiceProvider).sendMessageDetailed(
          ticketId: widget.ticketId,
          body: text,
          isAdmin: isAdmin,
        );

    if (!mounted) return;
    setState(() => _isSending = false);

    if (result.success) {
      _messageController.clear();
      if (_showQuickReplies) {
        setState(() => _showQuickReplies = false);
      }
      _scrollToBottom();
    } else {
      if (result.isBlocked) {
        ref.read(banRefreshTickProvider.notifier).state++;
      }
      CustomToast.show(
        context,
        result.errorMessage ?? 'Failed to send message. Please try again.',
        type: ToastType.error,
      );
    }
  }

  void _scrollToBottom({bool immediate = false}) {
    Future.delayed(Duration(milliseconds: immediate ? 40 : 160), () {
      if (_scrollController.hasClients) {
        _scrollController.animateTo(
          _scrollController.position.maxScrollExtent + 120,
          duration: const Duration(milliseconds: 280),
          curve: AppMotion.easeOut,
        );
      }
    });
  }

  void _navigateBack(bool isAdmin) {
    if (context.canPop()) {
      context.pop();
    } else {
      context.go(isAdmin ? '/support-inbox' : '/requests');
    }
  }

  Future<void> _showBlockUserDialog(SupportTicket ticket) async {
    final reasonController = TextEditingController();
    final targetName = ticket.username != null && ticket.username!.isNotEmpty
        ? '@${ticket.username}'
        : (ticket.userEmail ?? 'this user');

    final confirmed = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.of(ctx).viewInsets.bottom),
        child: Container(
          decoration: const BoxDecoration(
            color: AppColors.surface,
            borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
            border: Border(
              top: BorderSide(color: AppColors.rimMedium, width: 1),
            ),
          ),
          padding: EdgeInsets.fromLTRB(
            20,
            12,
            20,
            MediaQuery.of(ctx).padding.bottom + 20,
          ),
          child: StatefulBuilder(
            builder: (ctx, setModalState) => Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Center(
                  child: Container(
                    width: 36,
                    height: 4,
                    decoration: BoxDecoration(
                      color: AppColors.rimBright,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                const SizedBox(height: 18),
                Row(
                  children: [
                    Container(
                      width: 42,
                      height: 42,
                      decoration: BoxDecoration(
                        color: AppColors.errorBg,
                        borderRadius: BorderRadius.circular(13),
                        border: Border.all(color: AppColors.glassBorderRed),
                      ),
                      child: const Icon(
                        Icons.block_rounded,
                        color: AppColors.primaryOnGlass,
                        size: 22,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Block $targetName?',
                            style: GoogleFonts.plusJakartaSans(
                              fontSize: 17,
                              fontWeight: FontWeight.w700,
                              color: AppColors.textPrimary,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          const SizedBox(height: 2),
                          Text(
                            'They will not be able to send messages or create new requests until unblocked.',
                            style: GoogleFonts.inter(
                              fontSize: 12.5,
                              color: AppColors.textSecondary,
                              height: 1.35,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 18),
                Text(
                  'REASON (OPTIONAL)',
                  style: GoogleFonts.inter(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: AppColors.textMuted,
                    letterSpacing: 0.7,
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: _banReasonPresets.map((preset) {
                    final active = reasonController.text.trim() == preset;
                    return GestureDetector(
                      onTap: () {
                        setModalState(() {
                          reasonController.text = active ? '' : preset;
                        });
                      },
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 11,
                          vertical: 7,
                        ),
                        decoration: BoxDecoration(
                          color: active
                              ? AppColors.primary.withValues(alpha: 0.18)
                              : AppColors.surfaceElevated,
                          borderRadius: BorderRadius.circular(20),
                          border: Border.all(
                            color: active
                                ? AppColors.primary.withValues(alpha: 0.55)
                                : AppColors.rimSubtle,
                          ),
                        ),
                        child: Text(
                          preset,
                          style: GoogleFonts.inter(
                            fontSize: 12,
                            fontWeight:
                                active ? FontWeight.w600 : FontWeight.w500,
                            color: active
                                ? AppColors.primaryOnGlass
                                : AppColors.textSecondary,
                          ),
                        ),
                      ),
                    );
                  }).toList(),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: reasonController,
                  onChanged: (_) => setModalState(() {}),
                  style: GoogleFonts.inter(
                    fontSize: 14,
                    color: AppColors.textPrimary,
                  ),
                  decoration: InputDecoration(
                    hintText: 'Add a short reason shown to the user...',
                    hintStyle: GoogleFonts.inter(
                      fontSize: 13.5,
                      color: AppColors.textHint,
                    ),
                    filled: true,
                    fillColor: AppColors.input,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 12,
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: const BorderSide(color: AppColors.rimSubtle),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: const BorderSide(color: AppColors.rimSubtle),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: const BorderSide(
                        color: AppColors.primary,
                        width: 1.4,
                      ),
                    ),
                  ),
                  maxLines: 2,
                  minLines: 1,
                ),
                const SizedBox(height: 18),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () => Navigator.pop(ctx, false),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: AppColors.textSecondary,
                          side: const BorderSide(color: AppColors.rimMedium),
                          padding: const EdgeInsets.symmetric(vertical: 14),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                        ),
                        child: Text(
                          'Cancel',
                          style: GoogleFonts.inter(fontWeight: FontWeight.w600),
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      flex: 2,
                      child: ElevatedButton.icon(
                        onPressed: () => Navigator.pop(ctx, true),
                        icon: const Icon(Icons.block_rounded, size: 18),
                        label: const Text('Block User'),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: AppColors.primary,
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(vertical: 14),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );

    final reason = reasonController.text.trim();
    reasonController.dispose();

    if (confirmed != true || !mounted) return;

    setState(() => _isBanActionBusy = true);
    final res = await ref.read(supportServiceProvider).banUser(
          userId: ticket.userId,
          reason: reason,
          ticketId: ticket.id,
          username: ticket.username,
          email: ticket.userEmail,
          avatarUrl: ticket.userAvatarUrl,
        );
    if (!mounted) return;
    setState(() => _isBanActionBusy = false);

    if (res.success) {
      ref.read(banRefreshTickProvider.notifier).state++;
      CustomToast.show(
        context,
        '$targetName has been blocked from support chat',
        type: ToastType.success,
      );
    } else {
      CustomToast.show(
        context,
        res.errorMessage ?? 'Could not block user.',
        type: ToastType.error,
      );
    }
  }

  Future<void> _confirmUnblockUser(SupportTicket ticket) async {
    final targetName = ticket.username != null && ticket.username!.isNotEmpty
        ? '@${ticket.username}'
        : (ticket.userEmail ?? 'this user');

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.surfaceElevated,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: const BorderSide(color: AppColors.rimMedium),
        ),
        title: Row(
          children: [
            Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                color: AppColors.success.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(10),
              ),
              child: const Icon(
                Icons.lock_open_rounded,
                color: AppColors.success,
                size: 19,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                'Unblock $targetName?',
                style: GoogleFonts.plusJakartaSans(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  color: AppColors.textPrimary,
                ),
              ),
            ),
          ],
        ),
        content: Text(
          'They will immediately be able to send messages and create new support requests again.',
          style: GoogleFonts.inter(
            fontSize: 13.5,
            color: AppColors.textSecondary,
            height: 1.45,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(
              'Cancel',
              style: GoogleFonts.inter(color: AppColors.textSecondary),
            ),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.success,
              foregroundColor: const Color(0xFF061B12),
              minimumSize: const Size(0, 40),
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
            child: Text(
              'Unblock',
              style: GoogleFonts.inter(fontWeight: FontWeight.w700),
            ),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;

    setState(() => _isBanActionBusy = true);
    final res = await ref.read(supportServiceProvider).unbanUser(
          userId: ticket.userId,
          ticketId: ticket.id,
        );
    if (!mounted) return;
    setState(() => _isBanActionBusy = false);

    if (res.success) {
      ref.read(banRefreshTickProvider.notifier).state++;
      CustomToast.show(
        context,
        '$targetName has been unblocked',
        type: ToastType.success,
      );
    } else {
      CustomToast.show(
        context,
        res.errorMessage ?? 'Could not unblock user.',
        type: ToastType.error,
      );
    }
  }

  Future<void> _confirmDeleteTicket(SupportTicket ticket, bool isAdmin) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.surfaceElevated,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: const BorderSide(color: AppColors.rimMedium),
        ),
        title: Text(
          'Delete this conversation?',
          style: GoogleFonts.plusJakartaSans(
            fontSize: 16,
            fontWeight: FontWeight.w700,
            color: AppColors.textPrimary,
          ),
        ),
        content: Text(
          'This permanently deletes this ticket and all of its messages for everyone.',
          style: GoogleFonts.inter(
            fontSize: 13.5,
            color: AppColors.textSecondary,
            height: 1.45,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(
              'Cancel',
              style: GoogleFonts.inter(color: AppColors.textSecondary),
            ),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.primary,
              foregroundColor: Colors.white,
              minimumSize: const Size(0, 40),
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
            child: Text(
              'Delete',
              style: GoogleFonts.inter(fontWeight: FontWeight.w700),
            ),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;
    final ok =
        await ref.read(supportServiceProvider).deleteTickets([ticket.id]);
    if (!mounted) return;
    if (ok) {
      CustomToast.show(context, 'Conversation deleted', type: ToastType.info);
      _navigateBack(isAdmin);
    } else {
      CustomToast.show(
        context,
        'Failed to delete conversation',
        type: ToastType.error,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final messagesAsync = ref.watch(ticketMessagesProvider(widget.ticketId));
    final isAdmin = ref.watch(isAdminProvider).valueOrNull ?? false;

    final SupportTicket? ticket;
    if (isAdmin) {
      ticket = ref.watch(allTicketsProvider).whenOrNull(
        data: (tickets) {
          for (final t in tickets) {
            if (t.id == widget.ticketId) return t;
          }
          return null;
        },
      );
    } else {
      ticket = ref.watch(userTicketsProvider).whenOrNull(
        data: (tickets) {
          for (final t in tickets) {
            if (t.id == widget.ticketId) return t;
          }
          return null;
        },
      );
    }

    final SupportBan? ownerBan = isAdmin && ticket != null
        ? ref.watch(ticketOwnerBanProvider(ticket.userId))
        : null;
    final SupportBan? currentUserBan =
        isAdmin ? null : ref.watch(currentUserBanProvider).valueOrNull;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        _navigateBack(isAdmin);
      },
      child: Scaffold(
        backgroundColor: AppColors.background,
        appBar: _buildAppBar(ticket, isAdmin, ownerBan),
        body: Column(
          children: [
            // Admin moderation banner when ticket owner is blocked
            if (isAdmin && ticket != null && ownerBan != null)
              _buildAdminBlockedBanner(ticket, ownerBan),

            // Closed ticket banner
            if (ticket != null && ticket.isClosed)
              _buildClosedStatusBanner(ticket, isAdmin),

            // Message feed + floating jump-to-bottom button
            Expanded(
              child: Stack(
                children: [
                  messagesAsync.when(
                    loading: () => const Center(
                      child: CircularProgressIndicator(
                        color: AppColors.primary,
                        strokeWidth: 2.5,
                      ),
                    ),
                    error: (e, _) => Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(
                              Icons.wifi_off_rounded,
                              color: AppColors.textMuted,
                              size: 32,
                            ),
                            const SizedBox(height: 10),
                            Text(
                              'Could not load messages',
                              style: GoogleFonts.plusJakartaSans(
                                fontSize: 15,
                                fontWeight: FontWeight.w600,
                                color: AppColors.textPrimary,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              '$e',
                              textAlign: TextAlign.center,
                              style: GoogleFonts.inter(
                                fontSize: 12,
                                color: AppColors.textMuted,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    data: (messages) {
                      if (messages.length != _lastMessageCount) {
                        _lastMessageCount = messages.length;
                        WidgetsBinding.instance.addPostFrameCallback((_) {
                          _scrollToBottom();
                          if (_hasMarkedInitialRead) _markAsRead();
                        });
                      }
                      return _buildMessageList(messages, isAdmin, ticket);
                    },
                  ),
                  if (_showScrollToBottom)
                    Positioned(
                      right: 16,
                      bottom: 14,
                      child: GestureDetector(
                        onTap: () => _scrollToBottom(immediate: true),
                        child: Container(
                          width: 38,
                          height: 38,
                          decoration: BoxDecoration(
                            color: AppColors.surfaceElevated,
                            shape: BoxShape.circle,
                            border: Border.all(color: AppColors.rimMedium),
                            boxShadow: const [
                              BoxShadow(
                                color: Color(0x66000000),
                                blurRadius: 10,
                                offset: Offset(0, 4),
                              ),
                            ],
                          ),
                          child: const Icon(
                            Icons.keyboard_arrow_down_rounded,
                            color: AppColors.textPrimary,
                            size: 22,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),

            // Composer / Locked bar
            _buildInputArea(
              ticket: ticket,
              isAdmin: isAdmin,
              currentUserBan: currentUserBan,
            ),
          ],
        ),
      ),
    );
  }

  PreferredSizeWidget _buildAppBar(
    SupportTicket? ticket,
    bool isAdmin,
    SupportBan? ownerBan,
  ) {
    final isBlocked = ownerBan != null;

    return AppBar(
      backgroundColor: AppColors.surface,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      titleSpacing: 0,
      leadingWidth: 48,
      leading: IconButton(
        icon: const Icon(
          Icons.arrow_back_ios_new_rounded,
          size: 19,
          color: AppColors.textPrimary,
        ),
        onPressed: () => _navigateBack(isAdmin),
      ),
      title: Row(
        children: [
          _buildHeaderAvatar(ticket, isAdmin, isBlocked),
          const SizedBox(width: 11),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  ticket?.subject ?? 'Support Chat',
                  style: GoogleFonts.plusJakartaSans(
                    fontSize: 15.5,
                    fontWeight: FontWeight.w700,
                    color: AppColors.textPrimary,
                    letterSpacing: -0.2,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                if (ticket != null) ...[
                  const SizedBox(height: 3),
                  Row(
                    children: [
                      if (isAdmin && ticket.username != null) ...[
                        Flexible(
                          child: Text(
                            '@${ticket.username}',
                            style: GoogleFonts.inter(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w500,
                              color: AppColors.textSecondary,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        const SizedBox(width: 6),
                      ] else ...[
                        Icon(
                          ticket.categoryIcon,
                          size: 11.5,
                          color: ticket.categoryColor,
                        ),
                        const SizedBox(width: 4),
                        Flexible(
                          child: Text(
                            ticket.categoryLabel,
                            style: GoogleFonts.inter(
                              fontSize: 11,
                              color: AppColors.textSecondary,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        const SizedBox(width: 6),
                      ],
                      if (ticket.showStatusBadge)
                        _MiniPill(
                          label: ticket.statusLabel,
                          color: ticket.statusColor,
                        ),
                      if (isAdmin && isBlocked) ...[
                        const SizedBox(width: 5),
                        const _MiniPill(
                          label: 'Blocked',
                          color: AppColors.primaryOnGlass,
                        ),
                      ],
                    ],
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
      actions: isAdmin && ticket != null
          ? [
              // Quick one-tap Block / Unblock toggle button
              Padding(
                padding: const EdgeInsets.only(right: 2),
                child: IconButton(
                  tooltip: isBlocked ? 'Unblock user' : 'Block user',
                  onPressed: _isBanActionBusy
                      ? null
                      : () => isBlocked
                          ? _confirmUnblockUser(ticket)
                          : _showBlockUserDialog(ticket),
                  icon: Container(
                    width: 34,
                    height: 34,
                    decoration: BoxDecoration(
                      color: isBlocked
                          ? AppColors.errorBg
                          : AppColors.surfaceElevated,
                      borderRadius: BorderRadius.circular(11),
                      border: Border.all(
                        color: isBlocked
                            ? AppColors.glassBorderRed
                            : AppColors.rimSubtle,
                      ),
                    ),
                    child: _isBanActionBusy
                        ? const Padding(
                            padding: EdgeInsets.all(8),
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: AppColors.primaryOnGlass,
                            ),
                          )
                        : Icon(
                            isBlocked
                                ? Icons.lock_open_rounded
                                : Icons.block_rounded,
                            size: 17,
                            color: isBlocked
                                ? AppColors.primaryOnGlass
                                : AppColors.textSecondary,
                          ),
                  ),
                ),
              ),
              _buildAdminOverflowMenu(ticket, isBlocked),
              const SizedBox(width: 4),
            ]
          : const [SizedBox(width: 12)],
      bottom: const PreferredSize(
        preferredSize: Size.fromHeight(1),
        child: Divider(height: 1, thickness: 1, color: AppColors.divider),
      ),
    );
  }

  Widget _buildHeaderAvatar(
    SupportTicket? ticket,
    bool isAdmin,
    bool isBlocked,
  ) {
    if (!isAdmin) {
      return Container(
        width: 36,
        height: 36,
        decoration: BoxDecoration(
          gradient: const LinearGradient(
            colors: [AppColors.primary, AppColors.primaryHover],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: AppColors.glassHighlightRed),
        ),
        child: const Icon(
          Icons.support_agent_rounded,
          color: Colors.white,
          size: 19,
        ),
      );
    }

    final avatarUrl = ticket?.userAvatarUrl;
    final initial = (ticket?.username?.isNotEmpty == true)
        ? ticket!.username![0].toUpperCase()
        : 'U';

    return Stack(
      clipBehavior: Clip.none,
      children: [
        Container(
          width: 36,
          height: 36,
          decoration: BoxDecoration(
            color: AppColors.surfaceElevated,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: isBlocked ? AppColors.glassBorderRed : AppColors.rimMedium,
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: avatarUrl != null && avatarUrl.isNotEmpty
              ? CachedNetworkImage(
                  imageUrl: avatarUrl,
                  fit: BoxFit.cover,
                  errorWidget: (_, __, ___) => Center(
                    child: Text(
                      initial,
                      style: GoogleFonts.plusJakartaSans(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color: AppColors.textPrimary,
                      ),
                    ),
                  ),
                )
              : Center(
                  child: Text(
                    initial,
                    style: GoogleFonts.plusJakartaSans(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      color: AppColors.textPrimary,
                    ),
                  ),
                ),
        ),
        if (isBlocked)
          Positioned(
            right: -3,
            bottom: -3,
            child: Container(
              width: 15,
              height: 15,
              decoration: BoxDecoration(
                color: AppColors.primary,
                shape: BoxShape.circle,
                border: Border.all(color: AppColors.surface, width: 1.5),
              ),
              child: const Icon(
                Icons.block_rounded,
                size: 9,
                color: Colors.white,
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildAdminOverflowMenu(SupportTicket ticket, bool isBlocked) {
    return PopupMenuButton<String>(
      icon: Container(
        width: 34,
        height: 34,
        decoration: BoxDecoration(
          color: AppColors.surfaceElevated,
          borderRadius: BorderRadius.circular(11),
          border: Border.all(color: AppColors.rimSubtle),
        ),
        child: const Icon(
          Icons.more_horiz_rounded,
          color: AppColors.textSecondary,
          size: 19,
        ),
      ),
      color: AppColors.surfaceElevated,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: AppColors.rimMedium),
      ),
      onSelected: (action) async {
        switch (action) {
          case 'status_new':
          case 'status_pending':
          case 'status_completed':
          case 'status_rejected':
            final status = action.replaceFirst('status_', '');
            await ref.read(supportServiceProvider).updateTicketStatus(
                  widget.ticketId,
                  status,
                );
            break;
          case 'toggle_ban':
            if (isBlocked) {
              await _confirmUnblockUser(ticket);
            } else {
              await _showBlockUserDialog(ticket);
            }
            break;
          case 'delete':
            await _confirmDeleteTicket(ticket, true);
            break;
        }
      },
      itemBuilder: (context) => [
        _statusMenuItem(
          'status_new',
          'Mark as New',
          const Color(0xFF38BDF8),
          ticket.status == 'new',
        ),
        _statusMenuItem(
          'status_pending',
          'Mark as Pending',
          AppColors.warning,
          ticket.status == 'pending',
        ),
        _statusMenuItem(
          'status_completed',
          'Mark as Completed',
          AppColors.success,
          ticket.status == 'completed',
        ),
        _statusMenuItem(
          'status_rejected',
          'Mark as Rejected',
          AppColors.error,
          ticket.status == 'rejected',
        ),
        const PopupMenuDivider(height: 10),
        PopupMenuItem<String>(
          value: 'toggle_ban',
          child: Row(
            children: [
              Icon(
                isBlocked ? Icons.lock_open_rounded : Icons.block_rounded,
                size: 17,
                color: isBlocked ? AppColors.success : AppColors.primaryOnGlass,
              ),
              const SizedBox(width: 10),
              Text(
                isBlocked ? 'Unblock User' : 'Block User',
                style: GoogleFonts.inter(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                  color:
                      isBlocked ? AppColors.success : AppColors.primaryOnGlass,
                ),
              ),
            ],
          ),
        ),
        PopupMenuItem<String>(
          value: 'delete',
          child: Row(
            children: [
              const Icon(
                Icons.delete_outline_rounded,
                size: 17,
                color: AppColors.error,
              ),
              const SizedBox(width: 10),
              Text(
                'Delete Ticket',
                style: GoogleFonts.inter(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w500,
                  color: AppColors.error,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  PopupMenuItem<String> _statusMenuItem(
    String value,
    String label,
    Color color,
    bool isActive,
  ) {
    return PopupMenuItem<String>(
      value: value,
      child: Row(
        children: [
          Container(
            width: 9,
            height: 9,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              label,
              style: GoogleFonts.inter(
                fontSize: 13.5,
                fontWeight: isActive ? FontWeight.w700 : FontWeight.w500,
                color: isActive ? color : AppColors.textPrimary,
              ),
            ),
          ),
          if (isActive) Icon(Icons.check_rounded, size: 16, color: color),
        ],
      ),
    );
  }

  Widget _buildAdminBlockedBanner(SupportTicket ticket, SupportBan ban) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      decoration: const BoxDecoration(
        color: AppColors.errorBg,
        border: Border(
          bottom: BorderSide(color: AppColors.glassBorderRed, width: 1),
        ),
      ),
      child: Row(
        children: [
          const Icon(
            Icons.gpp_bad_rounded,
            size: 18,
            color: AppColors.primaryOnGlass,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'User is blocked from messaging',
                  style: GoogleFonts.inter(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: AppColors.textPrimary,
                  ),
                ),
                if (ban.reason.isNotEmpty)
                  Text(
                    'Reason: ${ban.reason}',
                    style: GoogleFonts.inter(
                      fontSize: 11.5,
                      color: AppColors.textSecondary,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          GestureDetector(
            onTap: _isBanActionBusy ? null : () => _confirmUnblockUser(ticket),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              decoration: BoxDecoration(
                color: AppColors.success.withValues(alpha: 0.16),
                borderRadius: BorderRadius.circular(20),
                border: Border.all(
                  color: AppColors.success.withValues(alpha: 0.45),
                ),
              ),
              child: Text(
                'Unblock',
                style: GoogleFonts.inter(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: AppColors.success,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildClosedStatusBanner(SupportTicket ticket, bool isAdmin) {
    final isCompleted = ticket.status == 'completed';
    final color = isCompleted ? AppColors.success : AppColors.error;
    final icon =
        isCompleted ? Icons.check_circle_rounded : Icons.cancel_rounded;
    final text = isCompleted
        ? 'Request marked as Completed'
        : 'Request marked as Rejected';

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        border: Border(
          bottom: BorderSide(color: color.withValues(alpha: 0.22)),
        ),
      ),
      child: Row(
        children: [
          Icon(icon, size: 16, color: color),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: GoogleFonts.inter(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: color,
              ),
            ),
          ),
          if (isAdmin)
            GestureDetector(
              onTap: () => ref
                  .read(supportServiceProvider)
                  .updateTicketStatus(ticket.id, 'pending'),
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: AppColors.surfaceElevated,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: AppColors.rimMedium),
                ),
                child: Text(
                  'Reopen',
                  style: GoogleFonts.inter(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: AppColors.textPrimary,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  bool _isSystemMessage(SupportMessage message) {
    return message.body.startsWith('\u{1F4CB}') ||
        message.body.startsWith('\u{1F6AB}') ||
        message.body.startsWith('\u{2705}');
  }

  bool _isGroupedWith(SupportMessage a, SupportMessage b) {
    if (_isSystemMessage(a) || _isSystemMessage(b)) return false;
    if (a.isAdmin != b.isAdmin) return false;
    if (_isDifferentDay(a.createdAt, b.createdAt)) return false;
    return b.createdAt.difference(a.createdAt).abs().inMinutes <= 5;
  }

  Widget _buildMessageList(
    List<SupportMessage> messages,
    bool isAdmin,
    SupportTicket? ticket,
  ) {
    final bool duplicateDescription = ticket != null &&
        messages.isNotEmpty &&
        messages.first.body.trim() == ticket.description.trim();

    return ListView.builder(
      controller: _scrollController,
      padding: const EdgeInsets.fromLTRB(14, 14, 14, 16),
      itemCount: messages.length + (ticket != null ? 1 : 0),
      itemBuilder: (context, index) {
        if (ticket != null && index == 0) {
          return _buildTicketContextCard(
            ticket,
            showDescription: !duplicateDescription,
          );
        }

        final msgIndex = ticket != null ? index - 1 : index;
        final message = messages[msgIndex];
        final prev = msgIndex > 0 ? messages[msgIndex - 1] : null;
        final next =
            msgIndex < messages.length - 1 ? messages[msgIndex + 1] : null;

        final showDate =
            prev == null || _isDifferentDay(prev.createdAt, message.createdAt);
        final isMyMessage = isAdmin ? message.isAdmin : !message.isAdmin;

        final isFirstInGroup = prev == null || !_isGroupedWith(prev, message);
        final isLastInGroup = next == null || !_isGroupedWith(message, next);

        final senderLabel = !isMyMessage && isFirstInGroup
            ? (message.isAdmin
                ? 'DanieWatch Support'
                : (ticket?.username != null ? '@${ticket!.username}' : 'User'))
            : null;

        return Column(
          children: [
            if (showDate) _buildDateSeparator(message.createdAt),
            _ChatBubble(
              message: message,
              isMyMessage: isMyMessage,
              isAdminMessage: message.isAdmin,
              isFirstInGroup: isFirstInGroup,
              isLastInGroup: isLastInGroup,
              senderLabel: senderLabel,
              userAvatarUrl: ticket?.userAvatarUrl,
              userInitial: (ticket?.username?.isNotEmpty == true)
                  ? ticket!.username![0].toUpperCase()
                  : 'U',
              onCopy: () {
                Clipboard.setData(ClipboardData(text: message.body));
                HapticFeedback.lightImpact();
                CustomToast.show(context, 'Message copied');
              },
            ),
          ],
        );
      },
    );
  }

  bool _isDifferentDay(DateTime a, DateTime b) {
    final la = a.toLocal();
    final lb = b.toLocal();
    return la.year != lb.year || la.month != lb.month || la.day != lb.day;
  }

  Widget _buildDateSeparator(DateTime date) {
    final local = date.toLocal();
    final now = DateTime.now();
    final yesterday = now.subtract(const Duration(days: 1));
    String label;
    if (local.year == now.year &&
        local.month == now.month &&
        local.day == now.day) {
      label = 'Today';
    } else if (local.year == yesterday.year &&
        local.month == yesterday.month &&
        local.day == yesterday.day) {
      label = 'Yesterday';
    } else {
      const months = [
        'Jan',
        'Feb',
        'Mar',
        'Apr',
        'May',
        'Jun',
        'Jul',
        'Aug',
        'Sep',
        'Oct',
        'Nov',
        'Dec',
      ];
      label = '${months[local.month - 1]} ${local.day}, ${local.year}';
    }

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 14),
      child: Center(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
          decoration: BoxDecoration(
            color: AppColors.surfaceElevated,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: AppColors.rimSubtle),
          ),
          child: Text(
            label,
            style: GoogleFonts.inter(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: AppColors.textMuted,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildTicketContextCard(
    SupportTicket ticket, {
    required bool showDescription,
  }) {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.rimSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: ticket.categoryColor.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      ticket.categoryIcon,
                      size: 13,
                      color: ticket.categoryColor,
                    ),
                    const SizedBox(width: 5),
                    Text(
                      ticket.categoryLabel,
                      style: GoogleFonts.inter(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: ticket.categoryColor,
                      ),
                    ),
                  ],
                ),
              ),
              const Spacer(),
              Text(
                _formatDate(ticket.createdAt.toLocal()),
                style: GoogleFonts.inter(
                  fontSize: 11,
                  color: AppColors.textMuted,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            ticket.subject,
            style: GoogleFonts.plusJakartaSans(
              fontSize: 15,
              fontWeight: FontWeight.w700,
              color: AppColors.textPrimary,
              letterSpacing: -0.2,
            ),
          ),
          if (showDescription && ticket.description.trim().isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              ticket.description,
              style: GoogleFonts.inter(
                fontSize: 13,
                color: AppColors.textSecondary,
                height: 1.45,
              ),
            ),
          ],
        ],
      ),
    );
  }

  String _formatDate(DateTime date) {
    const months = [
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec',
    ];
    return '${months[date.month - 1]} ${date.day}, ${date.year}';
  }

  Widget _buildInputArea({
    required SupportTicket? ticket,
    required bool isAdmin,
    required SupportBan? currentUserBan,
  }) {
    final bottomPadding = MediaQuery.of(context).padding.bottom;

    // 1. Blocked non-admin user: hard locked composer
    if (!isAdmin && currentUserBan != null) {
      return Container(
        width: double.infinity,
        padding: EdgeInsets.fromLTRB(16, 12, 16, bottomPadding + 14),
        decoration: const BoxDecoration(
          color: AppColors.surface,
          border: Border(
            top: BorderSide(color: AppColors.glassBorderRed, width: 1),
          ),
        ),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          decoration: BoxDecoration(
            color: AppColors.errorBg,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: AppColors.glassBorderRed),
          ),
          child: Row(
            children: [
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: AppColors.primary.withValues(alpha: 0.2),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Icon(
                  Icons.block_rounded,
                  size: 18,
                  color: AppColors.primaryOnGlass,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      'Messaging restricted by admin',
                      style: GoogleFonts.plusJakartaSans(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                        color: AppColors.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      currentUserBan.reason.isNotEmpty
                          ? 'Reason: ${currentUserBan.reason}'
                          : 'You cannot send messages in support chat while blocked.',
                      style: GoogleFonts.inter(
                        fontSize: 12,
                        color: AppColors.textSecondary,
                        height: 1.35,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    }

    // 2. Closed ticket
    if (ticket != null && ticket.isClosed) {
      return Container(
        width: double.infinity,
        padding: EdgeInsets.fromLTRB(16, 10, 16, bottomPadding + 12),
        decoration: const BoxDecoration(
          color: AppColors.surface,
          border: Border(top: BorderSide(color: AppColors.divider)),
        ),
        child: _buildClosedComposer(ticket, isAdmin),
      );
    }

    // 3. Active composer
    return Container(
      padding: EdgeInsets.fromLTRB(12, 8, 12, bottomPadding + 10),
      decoration: const BoxDecoration(
        color: AppColors.surface,
        border: Border(top: BorderSide(color: AppColors.divider)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (isAdmin && _showQuickReplies) ...[
            SizedBox(
              height: 36,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: _quickReplies.length,
                separatorBuilder: (_, __) => const SizedBox(width: 8),
                itemBuilder: (_, idx) {
                  final text = _quickReplies[idx];
                  return GestureDetector(
                    onTap: () {
                      HapticFeedback.selectionClick();
                      _messageController.text = text;
                      _messageController.selection = TextSelection.fromPosition(
                        TextPosition(offset: text.length),
                      );
                      _focusNode.requestFocus();
                    },
                    child: Container(
                      alignment: Alignment.center,
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      decoration: BoxDecoration(
                        color: AppColors.surfaceElevated,
                        borderRadius: BorderRadius.circular(18),
                        border: Border.all(color: AppColors.rimMedium),
                      ),
                      child: Text(
                        text,
                        style: GoogleFonts.inter(
                          fontSize: 12,
                          fontWeight: FontWeight.w500,
                          color: AppColors.textPrimary,
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
            const SizedBox(height: 8),
          ],
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              if (isAdmin) ...[
                GestureDetector(
                  onTap: () {
                    HapticFeedback.selectionClick();
                    setState(() => _showQuickReplies = !_showQuickReplies);
                  },
                  child: AnimatedContainer(
                    duration: AppMotion.fast,
                    width: 42,
                    height: 42,
                    decoration: BoxDecoration(
                      color: _showQuickReplies
                          ? AppColors.primary.withValues(alpha: 0.16)
                          : AppColors.surfaceElevated,
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: _showQuickReplies
                            ? AppColors.primary.withValues(alpha: 0.45)
                            : AppColors.rimSubtle,
                      ),
                    ),
                    child: Icon(
                      Icons.bolt_rounded,
                      size: 20,
                      color: _showQuickReplies
                          ? AppColors.primaryOnGlass
                          : AppColors.textSecondary,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
              ],
              Expanded(
                child: Container(
                  constraints: const BoxConstraints(minHeight: 44),
                  decoration: BoxDecoration(
                    color: AppColors.surfaceElevated,
                    borderRadius: BorderRadius.circular(22),
                    border: Border.all(color: AppColors.rimSubtle),
                  ),
                  child: TextField(
                    controller: _messageController,
                    focusNode: _focusNode,
                    textCapitalization: TextCapitalization.sentences,
                    style: GoogleFonts.inter(
                      fontSize: 14.5,
                      color: AppColors.textPrimary,
                    ),
                    decoration: InputDecoration(
                      hintText: isAdmin
                          ? 'Write a reply...'
                          : 'Message support...',
                      hintStyle: GoogleFonts.inter(
                        fontSize: 14,
                        color: AppColors.textHint,
                      ),
                      border: InputBorder.none,
                      enabledBorder: InputBorder.none,
                      focusedBorder: InputBorder.none,
                      filled: false,
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 11,
                      ),
                      isDense: true,
                    ),
                    onSubmitted: (_) => _sendMessage(),
                    textInputAction: TextInputAction.send,
                    maxLines: 5,
                    minLines: 1,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              ValueListenableBuilder<TextEditingValue>(
                valueListenable: _messageController,
                builder: (_, value, __) {
                  final canSend =
                      value.text.trim().isNotEmpty && !_isSending;
                  return GestureDetector(
                    onTap: canSend ? _sendMessage : null,
                    child: AnimatedContainer(
                      duration: AppMotion.fast,
                      curve: AppMotion.easeOut,
                      width: 44,
                      height: 44,
                      decoration: BoxDecoration(
                        color: canSend ? AppColors.primary : AppColors.card,
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: canSend
                              ? AppColors.glassHighlightRed
                              : AppColors.rimSubtle,
                        ),
                        boxShadow: canSend
                            ? const [
                                BoxShadow(
                                  color: AppColors.primaryGlow,
                                  blurRadius: 12,
                                  offset: Offset(0, 3),
                                ),
                              ]
                            : null,
                      ),
                      child: _isSending
                          ? const Padding(
                              padding: EdgeInsets.all(12),
                              child: CircularProgressIndicator(
                                color: Colors.white,
                                strokeWidth: 2,
                              ),
                            )
                          : Icon(
                              Icons.arrow_upward_rounded,
                              color:
                                  canSend ? Colors.white : AppColors.textHint,
                              size: 21,
                            ),
                    ),
                  );
                },
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildClosedComposer(SupportTicket ticket, bool isAdmin) {
    final isCompleted = ticket.status == 'completed';
    final color = isCompleted ? AppColors.success : AppColors.error;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: AppColors.surfaceElevated,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.rimSubtle),
      ),
      child: Row(
        children: [
          Icon(
            isCompleted
                ? Icons.check_circle_outline_rounded
                : Icons.cancel_outlined,
            size: 18,
            color: color,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              isCompleted
                  ? (isAdmin
                      ? 'Completed — reopen to continue replying'
                      : 'This request has been marked as completed')
                  : (isAdmin
                      ? 'Rejected — reopen to continue replying'
                      : 'This request has been rejected'),
              style: GoogleFonts.inter(
                fontSize: 13,
                color: AppColors.textSecondary,
              ),
            ),
          ),
          if (isAdmin) ...[
            const SizedBox(width: 8),
            TextButton(
              onPressed: () => ref
                  .read(supportServiceProvider)
                  .updateTicketStatus(ticket.id, 'pending'),
              style: TextButton.styleFrom(
                foregroundColor: AppColors.primaryOnGlass,
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                minimumSize: Size.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: Text(
                'Reopen',
                style: GoogleFonts.inter(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

// ─── Mini Pill Badge ──────────────────────────────────────────────────────

class _MiniPill extends StatelessWidget {
  final String label;
  final Color color;

  const _MiniPill({required this.label, required this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(5),
        border: Border.all(color: color.withValues(alpha: 0.28)),
      ),
      child: Text(
        label,
        style: GoogleFonts.inter(
          fontSize: 10,
          fontWeight: FontWeight.w700,
          color: color,
        ),
      ),
    );
  }
}

// ─── Chat Bubble Widget ───────────────────────────────────────────────────

class _ChatBubble extends StatelessWidget {
  final SupportMessage message;
  final bool isMyMessage;
  final bool isAdminMessage;
  final bool isFirstInGroup;
  final bool isLastInGroup;
  final String? senderLabel;
  final String? userAvatarUrl;
  final String userInitial;
  final VoidCallback onCopy;

  const _ChatBubble({
    required this.message,
    required this.isMyMessage,
    required this.isAdminMessage,
    required this.isFirstInGroup,
    required this.isLastInGroup,
    this.senderLabel,
    this.userAvatarUrl,
    required this.userInitial,
    required this.onCopy,
  });

  @override
  Widget build(BuildContext context) {
    if (message.body.startsWith('\u{1F4CB}') ||
        message.body.startsWith('\u{1F6AB}') ||
        message.body.startsWith('\u{2705}')) {
      return _buildSystemPill();
    }

    final maxBubbleWidth = MediaQuery.of(context).size.width * 0.76;

    // Grouped asymmetric corner radii (sleek iMessage/Telegram feel)
    final BorderRadius radius;
    if (isMyMessage) {
      radius = BorderRadius.only(
        topLeft: const Radius.circular(18),
        bottomLeft: const Radius.circular(18),
        topRight: Radius.circular(isFirstInGroup ? 18 : 6),
        bottomRight: Radius.circular(isLastInGroup ? 5 : 6),
      );
    } else {
      radius = BorderRadius.only(
        topRight: const Radius.circular(18),
        bottomRight: const Radius.circular(18),
        topLeft: Radius.circular(isFirstInGroup ? 18 : 6),
        bottomLeft: Radius.circular(isLastInGroup ? 5 : 6),
      );
    }

    return Padding(
      padding: EdgeInsets.only(
        top: isFirstInGroup ? 8 : 2,
        bottom: isLastInGroup ? 4 : 1,
      ),
      child: Row(
        mainAxisAlignment:
            isMyMessage ? MainAxisAlignment.end : MainAxisAlignment.start,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          if (!isMyMessage) ...[
            if (isLastInGroup)
              _buildAvatar()
            else
              const SizedBox(width: 30),
            const SizedBox(width: 8),
          ],
          Flexible(
            child: GestureDetector(
              onLongPress: onCopy,
              child: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: maxBubbleWidth),
                child: Container(
                  padding: const EdgeInsets.fromLTRB(13, 9, 12, 8),
                  decoration: BoxDecoration(
                    gradient: isMyMessage
                        ? const LinearGradient(
                            colors: [Color(0xFFDC1A28), Color(0xFFB91522)],
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                          )
                        : null,
                    color: isMyMessage ? null : AppColors.surfaceElevated,
                    borderRadius: radius,
                    border: Border.all(
                      color: isMyMessage
                          ? AppColors.glassHighlightRed
                          : AppColors.rimSubtle,
                    ),
                  ),
                  child: IntrinsicWidth(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (senderLabel != null)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 3),
                            child: Text(
                              senderLabel!,
                              style: GoogleFonts.inter(
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                color: isAdminMessage
                                    ? AppColors.primaryOnGlass
                                    : AppColors.textSecondary,
                              ),
                            ),
                          ),
                        Text(
                          message.body,
                          style: GoogleFonts.inter(
                            fontSize: 14.5,
                            color: isMyMessage
                                ? Colors.white
                                : AppColors.textPrimary,
                            height: 1.42,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.end,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              message.timeFormatted,
                              style: GoogleFonts.inter(
                                fontSize: 10,
                                fontWeight: FontWeight.w500,
                                color: isMyMessage
                                    ? Colors.white.withValues(alpha: 0.72)
                                    : AppColors.textMuted,
                              ),
                            ),
                            if (isMyMessage) ...[
                              const SizedBox(width: 4),
                              _buildTicks(),
                            ],
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAvatar() {
    if (isAdminMessage) {
      return Container(
        width: 30,
        height: 30,
        decoration: BoxDecoration(
          gradient: const LinearGradient(
            colors: [AppColors.primary, AppColors.primaryHover],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
          borderRadius: BorderRadius.circular(10),
        ),
        child: const Icon(
          Icons.support_agent_rounded,
          color: Colors.white,
          size: 16,
        ),
      );
    }

    if (userAvatarUrl != null && userAvatarUrl!.isNotEmpty) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(10),
        child: CachedNetworkImage(
          imageUrl: userAvatarUrl!,
          width: 30,
          height: 30,
          fit: BoxFit.cover,
          errorWidget: (_, __, ___) => _initialAvatar(),
        ),
      );
    }

    return _initialAvatar();
  }

  Widget _initialAvatar() {
    return Container(
      width: 30,
      height: 30,
      decoration: BoxDecoration(
        color: AppColors.card,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppColors.rimSubtle),
      ),
      alignment: Alignment.center,
      child: Text(
        userInitial,
        style: GoogleFonts.plusJakartaSans(
          fontSize: 12,
          fontWeight: FontWeight.w700,
          color: AppColors.textPrimary,
        ),
      ),
    );
  }

  Widget _buildTicks() {
    final isRead = message.status == MessageStatus.read;
    return Icon(
      Icons.done_all_rounded,
      size: 14,
      color: isRead
          ? const Color(0xFF7DD3FC)
          : Colors.white.withValues(alpha: 0.65),
    );
  }

  Widget _buildSystemPill() {
    final isBlockNotice = message.body.startsWith('\u{1F6AB}');
    final isUnblockNotice = message.body.startsWith('\u{2705}');

    final Color accent;
    final IconData icon;
    if (isBlockNotice) {
      accent = AppColors.primaryOnGlass;
      icon = Icons.block_rounded;
    } else if (isUnblockNotice) {
      accent = AppColors.success;
      icon = Icons.verified_user_rounded;
    } else {
      accent = AppColors.textSecondary;
      icon = Icons.info_outline_rounded;
    }

    final cleanText = message.body
        .replaceFirst(RegExp(r'^[\u{1F4CB}\u{1F6AB}\u{2705}]\s*', unicode: true), '');

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Center(
        child: Container(
          constraints: const BoxConstraints(maxWidth: 320),
          padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 7),
          decoration: BoxDecoration(
            color: isBlockNotice
                ? AppColors.errorBg
                : isUnblockNotice
                    ? AppColors.success.withValues(alpha: 0.12)
                    : AppColors.surfaceElevated,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(
              color: isBlockNotice
                  ? AppColors.glassBorderRed
                  : isUnblockNotice
                      ? AppColors.success.withValues(alpha: 0.3)
                      : AppColors.rimSubtle,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 13.5, color: accent),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  cleanText,
                  textAlign: TextAlign.center,
                  style: GoogleFonts.inter(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: isBlockNotice || isUnblockNotice
                        ? accent
                        : AppColors.textSecondary,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
