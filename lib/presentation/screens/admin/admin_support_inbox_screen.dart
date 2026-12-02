import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:go_router/go_router.dart';
import 'package:cached_network_image/cached_network_image.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/utils/toast_utils.dart';
import '../../../domain/models/support_ban.dart';
import '../../../domain/models/support_ticket.dart';
import '../../providers/support_provider.dart';

class AdminSupportInboxScreen extends ConsumerStatefulWidget {
  const AdminSupportInboxScreen({super.key});

  @override
  ConsumerState<AdminSupportInboxScreen> createState() =>
      _AdminSupportInboxScreenState();
}

class _AdminSupportInboxScreenState
    extends ConsumerState<AdminSupportInboxScreen> {
  final _searchController = TextEditingController();
  String _searchQuery = '';
  String _statusFilter = 'all';
  String _categoryFilter = 'all';
  bool _selectionMode = false;
  final Set<String> _selectedIds = {};

  static const _statusTabs = [
    ('all', 'All'),
    ('unread', 'Unread'),
    ('new', 'New'),
    ('pending', 'Pending'),
    ('completed', 'Completed'),
    ('rejected', 'Rejected'),
    ('blocked', 'Blocked'),
  ];

  static const _categoryOptions = [
    ('all', 'All Types'),
    ('add_movie_series', 'Movie / Series'),
    ('bug_report', 'Bug'),
    ('feature_request', 'Feature'),
    ('other', 'Other'),
  ];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      loadHiddenTicketIds(ref, isAdmin: true);
    });
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  List<SupportTicket> _applyFilters(
    List<SupportTicket> tickets,
    Set<String> bannedIds,
  ) {
    final q = _searchQuery.trim().toLowerCase();
    return tickets.where((t) {
      if (_categoryFilter != 'all') {
        if (_categoryFilter == 'add_movie_series') {
          if (t.category != 'add_movie_series' &&
              t.category != 'add_movie' &&
              t.category != 'add_tv_show') {
            return false;
          }
        } else if (t.category != _categoryFilter) {
          return false;
        }
      }

      switch (_statusFilter) {
        case 'unread':
          if (!t.unreadByAdmin) return false;
          break;
        case 'blocked':
          if (!bannedIds.contains(t.userId)) return false;
          break;
        case 'all':
          break;
        default:
          if (t.status != _statusFilter) return false;
      }

      if (q.isNotEmpty) {
        final inSubject = t.subject.toLowerCase().contains(q);
        final inPreview =
            (t.lastMessagePreview ?? '').toLowerCase().contains(q);
        final inUser = (t.username ?? '').toLowerCase().contains(q);
        final inEmail = (t.userEmail ?? '').toLowerCase().contains(q);
        if (!inSubject && !inPreview && !inUser && !inEmail) return false;
      }

      return true;
    }).toList();
  }

  void _toggleSelection(String id) {
    setState(() {
      if (_selectedIds.contains(id)) {
        _selectedIds.remove(id);
        if (_selectedIds.isEmpty) _selectionMode = false;
      } else {
        _selectedIds.add(id);
      }
    });
  }

  void _selectAll(List<SupportTicket> tickets) {
    setState(() {
      if (_selectedIds.length == tickets.length && tickets.isNotEmpty) {
        _selectedIds.clear();
        _selectionMode = false;
      } else {
        _selectedIds
          ..clear()
          ..addAll(tickets.map((t) => t.id));
      }
    });
  }

  Future<void> _bulkChangeStatus(String newStatus) async {
    if (_selectedIds.isEmpty) return;
    final count = _selectedIds.length;
    final success = await ref
        .read(supportServiceProvider)
        .bulkUpdateStatus(_selectedIds.toList(), newStatus);
    if (!mounted) return;
    if (success) {
      CustomToast.show(
        context,
        'Updated $count conversation${count > 1 ? 's' : ''}',
        type: ToastType.success,
      );
      setState(() {
        _selectedIds.clear();
        _selectionMode = false;
      });
    } else {
      CustomToast.show(context, 'Failed to update', type: ToastType.error);
    }
  }

  Future<void> _showBulkReplyDialog() async {
    if (_selectedIds.isEmpty) return;
    final controller = TextEditingController();
    final result = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: AppColors.surfaceElevated,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: const BorderSide(color: AppColors.rimMedium),
        ),
        title: Text(
          'Bulk Reply (${_selectedIds.length})',
          style: GoogleFonts.plusJakartaSans(
            fontWeight: FontWeight.w700,
            color: AppColors.textPrimary,
            fontSize: 17,
          ),
        ),
        content: TextField(
          controller: controller,
          maxLines: 4,
          style: GoogleFonts.inter(color: AppColors.textPrimary, fontSize: 14),
          decoration: InputDecoration(
            hintText: 'Write reply to send to all selected chats...',
            hintStyle: GoogleFonts.inter(color: AppColors.textHint),
            filled: true,
            fillColor: AppColors.input,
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
              borderSide: const BorderSide(color: AppColors.primary),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(
              'Cancel',
              style: GoogleFonts.inter(color: AppColors.textSecondary),
            ),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(context, controller.text.trim()),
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
              'Send All',
              style: GoogleFonts.inter(fontWeight: FontWeight.w700),
            ),
          ),
        ],
      ),
    );
    controller.dispose();

    if (result != null && result.isNotEmpty) {
      final count = _selectedIds.length;
      final success = await ref
          .read(supportServiceProvider)
          .bulkReply(_selectedIds.toList(), result);
      if (!mounted) return;
      if (success) {
        CustomToast.show(
          context,
          'Replied to $count conversation${count > 1 ? 's' : ''}',
          type: ToastType.success,
        );
        setState(() {
          _selectedIds.clear();
          _selectionMode = false;
        });
      } else {
        CustomToast.show(context, 'Failed to send', type: ToastType.error);
      }
    }
  }

  Future<void> _deleteSelected() async {
    if (_selectedIds.isEmpty) return;

    final count = _selectedIds.length;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: AppColors.surfaceElevated,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: const BorderSide(color: AppColors.rimMedium),
        ),
        title: Text(
          'Delete $count conversation${count > 1 ? 's' : ''}?',
          style: GoogleFonts.plusJakartaSans(
            fontWeight: FontWeight.w700,
            color: AppColors.textPrimary,
          ),
        ),
        content: Text(
          'This permanently deletes ${count > 1 ? 'these conversations' : 'this conversation'} and all messages.',
          style: GoogleFonts.inter(
            fontSize: 13.5,
            color: AppColors.textSecondary,
            height: 1.45,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(
              'Cancel',
              style: GoogleFonts.inter(color: AppColors.textSecondary),
            ),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(context, true),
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

    final ok = await ref
        .read(supportServiceProvider)
        .deleteTickets(_selectedIds.toList());
    ref.invalidate(allTicketsProvider);

    if (!mounted) return;
    if (ok) {
      CustomToast.show(
        context,
        'Deleted $count conversation${count > 1 ? 's' : ''}',
        type: ToastType.success,
      );
      setState(() {
        _selectedIds.clear();
        _selectionMode = false;
      });
    } else {
      CustomToast.show(
        context,
        'Failed to delete conversation(s)',
        type: ToastType.error,
      );
    }
  }

  Future<void> _quickBlockOrUnblockTicketOwner(
    SupportTicket ticket,
    bool isCurrentlyBlocked,
  ) async {
    final targetName = ticket.username != null && ticket.username!.isNotEmpty
        ? '@${ticket.username}'
        : (ticket.userEmail ?? 'this user');

    if (isCurrentlyBlocked) {
      final res = await ref.read(supportServiceProvider).unbanUser(
            userId: ticket.userId,
            ticketId: ticket.id,
          );
      if (!mounted) return;
      if (res.success) {
        ref.read(banRefreshTickProvider.notifier).state++;
        CustomToast.show(
          context,
          '$targetName unblocked',
          type: ToastType.success,
        );
      } else {
        CustomToast.show(
          context,
          res.errorMessage ?? 'Could not unblock user.',
          type: ToastType.error,
        );
      }
      return;
    }

    final reasonCtrl = TextEditingController();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.surfaceElevated,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: const BorderSide(color: AppColors.rimMedium),
        ),
        title: Text(
          'Block $targetName?',
          style: GoogleFonts.plusJakartaSans(
            fontSize: 16.5,
            fontWeight: FontWeight.w700,
            color: AppColors.textPrimary,
          ),
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'They will be unable to send messages or open new support requests until unblocked.',
              style: GoogleFonts.inter(
                fontSize: 13,
                color: AppColors.textSecondary,
                height: 1.4,
              ),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: reasonCtrl,
              style: GoogleFonts.inter(
                fontSize: 13.5,
                color: AppColors.textPrimary,
              ),
              decoration: InputDecoration(
                hintText: 'Reason (optional)...',
                hintStyle: GoogleFonts.inter(color: AppColors.textHint),
                filled: true,
                fillColor: AppColors.input,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: const BorderSide(color: AppColors.rimSubtle),
                ),
              ),
            ),
          ],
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
              'Block User',
              style: GoogleFonts.inter(fontWeight: FontWeight.w700),
            ),
          ),
        ],
      ),
    );
    final reason = reasonCtrl.text.trim();
    reasonCtrl.dispose();

    if (confirmed != true || !mounted) return;
    final res = await ref.read(supportServiceProvider).banUser(
          userId: ticket.userId,
          reason: reason,
          ticketId: ticket.id,
          username: ticket.username,
          email: ticket.userEmail,
          avatarUrl: ticket.userAvatarUrl,
        );
    if (!mounted) return;
    if (res.success) {
      ref.read(banRefreshTickProvider.notifier).state++;
      CustomToast.show(
        context,
        '$targetName blocked from support chat',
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

  void _showBlockedUsersSheet() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => const _BlockedUsersManagerSheet(),
    );
  }

  @override
  Widget build(BuildContext context) {
    final ticketsAsync = ref.watch(allTicketsProvider);
    final bannedIds = ref.watch(bannedUserIdsProvider);

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_selectionMode) {
          setState(() {
            _selectionMode = false;
            _selectedIds.clear();
          });
        } else if (context.canPop()) {
          context.pop();
        } else {
          context.go('/profile');
        }
      },
      child: Scaffold(
        backgroundColor: AppColors.background,
        appBar: _buildAppBar(ticketsAsync, bannedIds.length),
        body: Column(
          children: [
            _buildSearchAndFilters(
              ticketsAsync.valueOrNull ?? const [],
              bannedIds,
            ),
            Expanded(
              child: ticketsAsync.when(
                loading: () => const Center(
                  child: CircularProgressIndicator(
                    color: AppColors.primary,
                    strokeWidth: 2.5,
                  ),
                ),
                error: (e, _) => Center(
                  child: Text(
                    'Error: $e',
                    style: const TextStyle(color: AppColors.textMuted),
                  ),
                ),
                data: (tickets) {
                  final filtered = _applyFilters(tickets, bannedIds);
                  if (filtered.isEmpty) {
                    return _buildEmptyState();
                  }
                  return ListView.builder(
                    padding: const EdgeInsets.fromLTRB(16, 6, 16, 100),
                    itemCount: filtered.length,
                    itemBuilder: (context, index) {
                      final ticket = filtered[index];
                      final isBlocked = bannedIds.contains(ticket.userId);
                      return _AdminTicketCard(
                        ticket: ticket,
                        isSelected: _selectedIds.contains(ticket.id),
                        selectionMode: _selectionMode,
                        isUserBlocked: isBlocked,
                        onTap: () {
                          if (_selectionMode) {
                            _toggleSelection(ticket.id);
                          } else {
                            context.push('/requests/chat/${ticket.id}');
                          }
                        },
                        onLongPress: () {
                          if (!_selectionMode) {
                            HapticFeedback.mediumImpact();
                            setState(() => _selectionMode = true);
                          }
                          _toggleSelection(ticket.id);
                        },
                        onQuickBlockToggle: () =>
                            _quickBlockOrUnblockTicketOwner(ticket, isBlocked),
                      );
                    },
                  );
                },
              ),
            ),
            if (_selectionMode && _selectedIds.isNotEmpty)
              _buildBulkActionBar(),
          ],
        ),
      ),
    );
  }

  PreferredSizeWidget _buildAppBar(
    AsyncValue<List<SupportTicket>> ticketsAsync,
    int blockedCount,
  ) {
    final tickets = ticketsAsync.valueOrNull ?? const [];
    final totalCount = tickets.length;
    final unreadCount = tickets.where((t) => t.unreadByAdmin).length;

    return AppBar(
      backgroundColor: AppColors.surface,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      leading: IconButton(
        icon: Icon(
          _selectionMode ? Icons.close_rounded : Icons.arrow_back_ios_new_rounded,
          size: _selectionMode ? 22 : 19,
        ),
        onPressed: () {
          if (_selectionMode) {
            setState(() {
              _selectionMode = false;
              _selectedIds.clear();
            });
          } else if (context.canPop()) {
            context.pop();
          } else {
            context.go('/profile');
          }
        },
      ),
      title: _selectionMode
          ? Text(
              '${_selectedIds.length} selected',
              style: GoogleFonts.plusJakartaSans(
                fontSize: 17,
                fontWeight: FontWeight.w800,
              ),
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Support Inbox',
                  style: GoogleFonts.plusJakartaSans(
                    fontSize: 17.5,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.3,
                  ),
                ),
                Text(
                  unreadCount > 0
                      ? '$totalCount chats · $unreadCount unread'
                      : '$totalCount conversation${totalCount == 1 ? '' : 's'}',
                  style: GoogleFonts.inter(
                    fontSize: 11.5,
                    color: AppColors.textMuted,
                  ),
                ),
              ],
            ),
      actions: _selectionMode
          ? [
              IconButton(
                icon: const Icon(Icons.select_all_rounded),
                tooltip: 'Select All',
                onPressed: () {
                  final list = ref.read(allTicketsProvider).valueOrNull ?? [];
                  final bannedIds = ref.read(bannedUserIdsProvider);
                  _selectAll(_applyFilters(list, bannedIds));
                },
              ),
            ]
          : [
              Padding(
                padding: const EdgeInsets.only(right: 12),
                child: GestureDetector(
                  onTap: _showBlockedUsersSheet,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 11,
                      vertical: 7,
                    ),
                    decoration: BoxDecoration(
                      color: blockedCount > 0
                          ? AppColors.errorBg
                          : AppColors.surfaceElevated,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: blockedCount > 0
                            ? AppColors.glassBorderRed
                            : AppColors.rimSubtle,
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.block_rounded,
                          size: 15,
                          color: blockedCount > 0
                              ? AppColors.primaryOnGlass
                              : AppColors.textSecondary,
                        ),
                        const SizedBox(width: 5),
                        Text(
                          'Blocked',
                          style: GoogleFonts.inter(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: blockedCount > 0
                                ? AppColors.primaryOnGlass
                                : AppColors.textSecondary,
                          ),
                        ),
                        if (blockedCount > 0) ...[
                          const SizedBox(width: 5),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 5.5,
                              vertical: 1,
                            ),
                            decoration: BoxDecoration(
                              color: AppColors.primary,
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Text(
                              '$blockedCount',
                              style: GoogleFonts.inter(
                                fontSize: 10,
                                fontWeight: FontWeight.w800,
                                color: Colors.white,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            ],
      bottom: const PreferredSize(
        preferredSize: Size.fromHeight(1),
        child: Divider(height: 1, thickness: 1, color: AppColors.divider),
      ),
    );
  }

  Widget _buildSearchAndFilters(
    List<SupportTicket> allTickets,
    Set<String> bannedIds,
  ) {
    int countFor(String key) {
      switch (key) {
        case 'all':
          return allTickets.length;
        case 'unread':
          return allTickets.where((t) => t.unreadByAdmin).length;
        case 'blocked':
          return allTickets.where((t) => bannedIds.contains(t.userId)).length;
        default:
          return allTickets.where((t) => t.status == key).length;
      }
    }

    return Container(
      color: AppColors.background,
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
      child: Column(
        children: [
          // Search field + Category dropdown chip
          Row(
            children: [
              Expanded(
                child: Container(
                  height: 42,
                  decoration: BoxDecoration(
                    color: AppColors.surfaceElevated,
                    borderRadius: BorderRadius.circular(13),
                    border: Border.all(color: AppColors.rimSubtle),
                  ),
                  child: TextField(
                    controller: _searchController,
                    onChanged: (v) => setState(() => _searchQuery = v),
                    style: GoogleFonts.inter(
                      fontSize: 13.5,
                      color: AppColors.textPrimary,
                    ),
                    decoration: InputDecoration(
                      hintText: 'Search @user, email, or topic...',
                      hintStyle: GoogleFonts.inter(
                        fontSize: 13,
                        color: AppColors.textHint,
                      ),
                      prefixIcon: const Icon(
                        Icons.search_rounded,
                        size: 18,
                        color: AppColors.textMuted,
                      ),
                      suffixIcon: _searchQuery.isNotEmpty
                          ? IconButton(
                              icon: const Icon(
                                Icons.close_rounded,
                                size: 16,
                                color: AppColors.textMuted,
                              ),
                              onPressed: () {
                                _searchController.clear();
                                setState(() => _searchQuery = '');
                              },
                            )
                          : null,
                      border: InputBorder.none,
                      enabledBorder: InputBorder.none,
                      focusedBorder: InputBorder.none,
                      filled: false,
                      contentPadding: const EdgeInsets.symmetric(vertical: 10),
                      isDense: true,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              PopupMenuButton<String>(
                tooltip: 'Filter by category',
                color: AppColors.surfaceElevated,
                surfaceTintColor: Colors.transparent,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                  side: const BorderSide(color: AppColors.rimMedium),
                ),
                onSelected: (v) => setState(() => _categoryFilter = v),
                itemBuilder: (_) => _categoryOptions
                    .map(
                      (opt) => PopupMenuItem<String>(
                        value: opt.$1,
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                opt.$2,
                                style: GoogleFonts.inter(
                                  fontSize: 13.5,
                                  fontWeight: _categoryFilter == opt.$1
                                      ? FontWeight.w700
                                      : FontWeight.w500,
                                  color: _categoryFilter == opt.$1
                                      ? AppColors.primaryOnGlass
                                      : AppColors.textPrimary,
                                ),
                              ),
                            ),
                            if (_categoryFilter == opt.$1)
                              const Icon(
                                Icons.check_rounded,
                                size: 16,
                                color: AppColors.primaryOnGlass,
                              ),
                          ],
                        ),
                      ),
                    )
                    .toList(),
                child: Container(
                  height: 42,
                  padding: const EdgeInsets.symmetric(horizontal: 11),
                  decoration: BoxDecoration(
                    color: _categoryFilter != 'all'
                        ? AppColors.primary.withValues(alpha: 0.14)
                        : AppColors.surfaceElevated,
                    borderRadius: BorderRadius.circular(13),
                    border: Border.all(
                      color: _categoryFilter != 'all'
                          ? AppColors.glassBorderRed
                          : AppColors.rimSubtle,
                    ),
                  ),
                  child: Icon(
                    Icons.tune_rounded,
                    size: 18,
                    color: _categoryFilter != 'all'
                        ? AppColors.primaryOnGlass
                        : AppColors.textSecondary,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          // Status pill strip
          SizedBox(
            height: 34,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: _statusTabs.length,
              separatorBuilder: (_, __) => const SizedBox(width: 7),
              itemBuilder: (_, idx) {
                final (key, label) = _statusTabs[idx];
                final active = _statusFilter == key;
                final count = countFor(key);
                final isBlockedTab = key == 'blocked';

                return GestureDetector(
                  onTap: () => setState(() => _statusFilter = key),
                  child: AnimatedContainer(
                    duration: AppMotion.fast,
                    padding: const EdgeInsets.symmetric(horizontal: 11),
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: active
                          ? (isBlockedTab
                              ? AppColors.errorBg
                              : AppColors.primary.withValues(alpha: 0.16))
                          : AppColors.surfaceElevated,
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(
                        color: active
                            ? AppColors.glassBorderRed
                            : AppColors.rimSubtle,
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          label,
                          style: GoogleFonts.inter(
                            fontSize: 12,
                            fontWeight:
                                active ? FontWeight.w700 : FontWeight.w500,
                            color: active
                                ? AppColors.primaryOnGlass
                                : AppColors.textSecondary,
                          ),
                        ),
                        if (count > 0) ...[
                          const SizedBox(width: 5),
                          Text(
                            '$count',
                            style: GoogleFonts.inter(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w700,
                              color: active
                                  ? AppColors.primaryOnGlass
                                  : AppColors.textMuted,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBulkActionBar() {
    return Container(
      padding: EdgeInsets.fromLTRB(
        12,
        10,
        12,
        MediaQuery.of(context).padding.bottom + 10,
      ),
      decoration: const BoxDecoration(
        color: AppColors.surface,
        border: Border(top: BorderSide(color: AppColors.divider)),
      ),
      child: Row(
        children: [
          _BulkActionButton(
            icon: Icons.swap_horiz_rounded,
            label: 'Status',
            color: const Color(0xFF38BDF8),
            onTap: _showStatusPicker,
          ),
          const SizedBox(width: 8),
          _BulkActionButton(
            icon: Icons.reply_all_rounded,
            label: 'Reply',
            color: AppColors.success,
            onTap: _showBulkReplyDialog,
          ),
          const SizedBox(width: 8),
          _BulkActionButton(
            icon: Icons.delete_outline_rounded,
            label: 'Delete',
            color: AppColors.primaryOnGlass,
            onTap: _deleteSelected,
          ),
          const SizedBox(width: 8),
          _BulkActionButton(
            icon: Icons.deselect_rounded,
            label: 'Clear',
            color: AppColors.textSecondary,
            onTap: () {
              setState(() {
                _selectedIds.clear();
                _selectionMode = false;
              });
            },
          ),
        ],
      ),
    );
  }

  void _showStatusPicker() {
    showModalBottomSheet(
      context: context,
      backgroundColor: AppColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (context) => Padding(
        padding: EdgeInsets.fromLTRB(
          20,
          12,
          20,
          MediaQuery.of(context).padding.bottom + 16,
        ),
        child: Column(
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
            const SizedBox(height: 16),
            Text(
              'Change Status (${_selectedIds.length})',
              style: GoogleFonts.plusJakartaSans(
                fontSize: 16,
                fontWeight: FontWeight.w700,
                color: AppColors.textPrimary,
              ),
            ),
            const SizedBox(height: 12),
            _statusOption('new', 'New', const Color(0xFF38BDF8)),
            _statusOption('pending', 'Pending', AppColors.warning),
            _statusOption('completed', 'Completed', AppColors.success),
            _statusOption('rejected', 'Rejected', AppColors.error),
          ],
        ),
      ),
    );
  }

  Widget _statusOption(String value, String label, Color color) {
    return ListTile(
      leading: Container(
        width: 11,
        height: 11,
        decoration: BoxDecoration(color: color, shape: BoxShape.circle),
      ),
      title: Text(
        label,
        style: GoogleFonts.inter(
          fontSize: 14.5,
          fontWeight: FontWeight.w600,
          color: AppColors.textPrimary,
        ),
      ),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      onTap: () {
        Navigator.pop(context);
        _bulkChangeStatus(value);
      },
    );
  }

  Widget _buildEmptyState() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 68,
              height: 68,
              decoration: BoxDecoration(
                color: AppColors.surfaceElevated,
                shape: BoxShape.circle,
                border: Border.all(color: AppColors.rimSubtle),
              ),
              child: const Icon(
                Icons.inbox_rounded,
                size: 32,
                color: AppColors.textMuted,
              ),
            ),
            const SizedBox(height: 14),
            Text(
              'No matching conversations',
              style: GoogleFonts.plusJakartaSans(
                fontSize: 16,
                fontWeight: FontWeight.w700,
                color: AppColors.textPrimary,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              'Try clearing your search or switching filters',
              style: GoogleFonts.inter(
                fontSize: 13,
                color: AppColors.textMuted,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ─── Admin Ticket Card ────────────────────────────────────────────────────

class _AdminTicketCard extends StatelessWidget {
  final SupportTicket ticket;
  final bool isSelected;
  final bool selectionMode;
  final bool isUserBlocked;
  final VoidCallback onTap;
  final VoidCallback onLongPress;
  final VoidCallback onQuickBlockToggle;

  const _AdminTicketCard({
    required this.ticket,
    required this.isSelected,
    required this.selectionMode,
    required this.isUserBlocked,
    required this.onTap,
    required this.onLongPress,
    required this.onQuickBlockToggle,
  });

  @override
  Widget build(BuildContext context) {
    final initial = (ticket.username != null && ticket.username!.isNotEmpty)
        ? ticket.username![0].toUpperCase()
        : '?';

    return Container(
      margin: const EdgeInsets.only(bottom: 9),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(16),
        child: InkWell(
          onTap: onTap,
          onLongPress: onLongPress,
          borderRadius: BorderRadius.circular(16),
          splashColor: AppColors.primary.withValues(alpha: 0.08),
          child: AnimatedContainer(
            duration: AppMotion.fast,
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: isSelected
                  ? AppColors.primary.withValues(alpha: 0.1)
                  : AppColors.surfaceElevated,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(
                color: isSelected
                    ? AppColors.primary.withValues(alpha: 0.55)
                    : isUserBlocked
                        ? AppColors.glassBorderRed
                        : ticket.unreadByAdmin
                            ? AppColors.primary.withValues(alpha: 0.35)
                            : AppColors.rimSubtle,
                width: isSelected ? 1.4 : 1,
              ),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (selectionMode)
                  Padding(
                    padding: const EdgeInsets.only(right: 12, top: 8),
                    child: AnimatedContainer(
                      duration: AppMotion.fast,
                      width: 22,
                      height: 22,
                      decoration: BoxDecoration(
                        color:
                            isSelected ? AppColors.primary : Colors.transparent,
                        borderRadius: BorderRadius.circular(7),
                        border: Border.all(
                          color: isSelected
                              ? AppColors.primary
                              : AppColors.textMuted,
                          width: 1.6,
                        ),
                      ),
                      child: isSelected
                          ? const Icon(
                              Icons.check_rounded,
                              size: 14,
                              color: Colors.white,
                            )
                          : null,
                    ),
                  )
                else
                  Padding(
                    padding: const EdgeInsets.only(right: 12, top: 2),
                    child: Stack(
                      clipBehavior: Clip.none,
                      children: [
                        Container(
                          width: 40,
                          height: 40,
                          decoration: BoxDecoration(
                            color: AppColors.card,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: isUserBlocked
                                  ? AppColors.glassBorderRed
                                  : AppColors.rimSubtle,
                            ),
                          ),
                          clipBehavior: Clip.antiAlias,
                          child: ticket.userAvatarUrl != null &&
                                  ticket.userAvatarUrl!.isNotEmpty
                              ? CachedNetworkImage(
                                  imageUrl: ticket.userAvatarUrl!,
                                  fit: BoxFit.cover,
                                  errorWidget: (_, __, ___) =>
                                      _initialText(initial),
                                )
                              : _initialText(initial),
                        ),
                        if (isUserBlocked)
                          Positioned(
                            right: -3,
                            bottom: -3,
                            child: Container(
                              width: 16,
                              height: 16,
                              decoration: BoxDecoration(
                                color: AppColors.primary,
                                shape: BoxShape.circle,
                                border: Border.all(
                                  color: AppColors.surfaceElevated,
                                  width: 1.5,
                                ),
                              ),
                              child: const Icon(
                                Icons.block_rounded,
                                size: 9.5,
                                color: Colors.white,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          if (ticket.username != null)
                            Flexible(
                              child: Text(
                                '@${ticket.username}',
                                style: GoogleFonts.inter(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w700,
                                  color: AppColors.primaryOnGlass,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            )
                          else if (ticket.userEmail != null)
                            Flexible(
                              child: Text(
                                ticket.userEmail!,
                                style: GoogleFonts.inter(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                  color: AppColors.textSecondary,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          if (isUserBlocked) ...[
                            const SizedBox(width: 6),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 1.5,
                              ),
                              decoration: BoxDecoration(
                                color: AppColors.errorBg,
                                borderRadius: BorderRadius.circular(5),
                                border: Border.all(
                                  color: AppColors.glassBorderRed,
                                ),
                              ),
                              child: Text(
                                'Blocked',
                                style: GoogleFonts.inter(
                                  fontSize: 9.5,
                                  fontWeight: FontWeight.w700,
                                  color: AppColors.primaryOnGlass,
                                ),
                              ),
                            ),
                          ],
                          const Spacer(),
                          Text(
                            ticket.timeAgo,
                            style: GoogleFonts.inter(
                              fontSize: 10.5,
                              color: AppColors.textMuted,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 3),
                      Text(
                        ticket.subject,
                        style: GoogleFonts.plusJakartaSans(
                          fontSize: 14,
                          fontWeight: ticket.unreadByAdmin
                              ? FontWeight.w700
                              : FontWeight.w600,
                          color: AppColors.textPrimary,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      if (ticket.lastMessagePreview != null) ...[
                        const SizedBox(height: 3),
                        Text(
                          ticket.lastMessagePreview!,
                          style: GoogleFonts.inter(
                            fontSize: 12,
                            color: AppColors.textSecondary,
                            height: 1.3,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6.5,
                              vertical: 2.5,
                            ),
                            decoration: BoxDecoration(
                              color:
                                  ticket.categoryColor.withValues(alpha: 0.13),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  ticket.categoryIcon,
                                  size: 10.5,
                                  color: ticket.categoryColor,
                                ),
                                const SizedBox(width: 4),
                                Text(
                                  ticket.categoryLabel,
                                  style: GoogleFonts.inter(
                                    fontSize: 9.5,
                                    fontWeight: FontWeight.w700,
                                    color: ticket.categoryColor,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          if (ticket.showStatusBadge) ...[
                            const SizedBox(width: 6),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6.5,
                                vertical: 2.5,
                              ),
                              decoration: BoxDecoration(
                                color:
                                    ticket.statusColor.withValues(alpha: 0.14),
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Text(
                                ticket.statusLabel,
                                style: GoogleFonts.inter(
                                  fontSize: 9.5,
                                  fontWeight: FontWeight.w700,
                                  color: ticket.statusColor,
                                ),
                              ),
                            ),
                          ],
                          const Spacer(),
                          if (ticket.unreadByAdmin)
                            Container(
                              width: 8,
                              height: 8,
                              margin: const EdgeInsets.only(right: 8),
                              decoration: const BoxDecoration(
                                color: AppColors.primary,
                                shape: BoxShape.circle,
                                boxShadow: [
                                  BoxShadow(
                                    color: AppColors.primaryGlow,
                                    blurRadius: 6,
                                  ),
                                ],
                              ),
                            ),
                          if (!selectionMode)
                            GestureDetector(
                              onTap: onQuickBlockToggle,
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 3.5,
                                ),
                                decoration: BoxDecoration(
                                  color: isUserBlocked
                                      ? AppColors.success
                                          .withValues(alpha: 0.14)
                                      : AppColors.card,
                                  borderRadius: BorderRadius.circular(8),
                                  border: Border.all(
                                    color: isUserBlocked
                                        ? AppColors.success
                                            .withValues(alpha: 0.35)
                                        : AppColors.rimSubtle,
                                  ),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      isUserBlocked
                                          ? Icons.lock_open_rounded
                                          : Icons.block_rounded,
                                      size: 11.5,
                                      color: isUserBlocked
                                          ? AppColors.success
                                          : AppColors.textMuted,
                                    ),
                                    const SizedBox(width: 4),
                                    Text(
                                      isUserBlocked ? 'Unblock' : 'Block',
                                      style: GoogleFonts.inter(
                                        fontSize: 10.5,
                                        fontWeight: FontWeight.w600,
                                        color: isUserBlocked
                                            ? AppColors.success
                                            : AppColors.textSecondary,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _initialText(String initial) {
    return Center(
      child: Text(
        initial,
        style: GoogleFonts.plusJakartaSans(
          fontSize: 15,
          fontWeight: FontWeight.w700,
          color: AppColors.textPrimary,
        ),
      ),
    );
  }
}

// ─── Bulk Action Button ───────────────────────────────────────────────────

class _BulkActionButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color color;
  final VoidCallback onTap;

  const _BulkActionButton({
    required this.icon,
    required this.label,
    required this.color,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 10),
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: color.withValues(alpha: 0.25)),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 18, color: color),
              const SizedBox(height: 4),
              Text(
                label,
                style: GoogleFonts.inter(
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  color: color,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ─── Blocked Users Manager Sheet ──────────────────────────────────────────

class _BlockedUsersManagerSheet extends ConsumerStatefulWidget {
  const _BlockedUsersManagerSheet();

  @override
  ConsumerState<_BlockedUsersManagerSheet> createState() =>
      _BlockedUsersManagerSheetState();
}

class _BlockedUsersManagerSheetState
    extends ConsumerState<_BlockedUsersManagerSheet> {
  final _identifierController = TextEditingController();
  final _reasonController = TextEditingController();
  bool _isAdding = false;
  bool _showManualBlockForm = false;
  final Set<String> _unblockingIds = {};

  @override
  void dispose() {
    _identifierController.dispose();
    _reasonController.dispose();
    super.dispose();
  }

  Future<void> _handleManualBlock() async {
    final id = _identifierController.text.trim();
    if (id.isEmpty || _isAdding) return;

    setState(() => _isAdding = true);
    final res = await ref.read(supportServiceProvider).banUserByIdentifier(
          identifier: id,
          reason: _reasonController.text.trim(),
        );
    if (!mounted) return;
    setState(() => _isAdding = false);

    if (res.success) {
      ref.read(banRefreshTickProvider.notifier).state++;
      _identifierController.clear();
      _reasonController.clear();
      setState(() => _showManualBlockForm = false);
      CustomToast.show(
        context,
        'User blocked from support chat',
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

  Future<void> _handleUnblock(SupportBan ban) async {
    setState(() => _unblockingIds.add(ban.userId));
    final res = await ref
        .read(supportServiceProvider)
        .unbanUser(userId: ban.userId);
    if (!mounted) return;
    setState(() => _unblockingIds.remove(ban.userId));

    if (res.success) {
      ref.read(banRefreshTickProvider.notifier).state++;
      CustomToast.show(
        context,
        '${ban.displayName} unblocked',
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

  @override
  Widget build(BuildContext context) {
    final bansAsync = ref.watch(bannedUsersProvider);
    final maxHeight = MediaQuery.sizeOf(context).height * 0.82;

    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: Container(
        constraints: BoxConstraints(maxHeight: maxHeight),
        decoration: const BoxDecoration(
          color: AppColors.surface,
          borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
          border: Border(
            top: BorderSide(color: AppColors.rimMedium, width: 1),
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 10),
            Container(
              width: 36,
              height: 4,
              decoration: BoxDecoration(
                color: AppColors.rimBright,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 14, 14, 12),
              child: Row(
                children: [
                  Container(
                    width: 38,
                    height: 38,
                    decoration: BoxDecoration(
                      color: AppColors.errorBg,
                      borderRadius: BorderRadius.circular(11),
                      border: Border.all(color: AppColors.glassBorderRed),
                    ),
                    child: const Icon(
                      Icons.block_rounded,
                      color: AppColors.primaryOnGlass,
                      size: 19,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Blocked Users',
                          style: GoogleFonts.plusJakartaSans(
                            fontSize: 17,
                            fontWeight: FontWeight.w800,
                            color: AppColors.textPrimary,
                          ),
                        ),
                        Text(
                          'Blocked users cannot send support messages',
                          style: GoogleFonts.inter(
                            fontSize: 11.5,
                            color: AppColors.textMuted,
                          ),
                        ),
                      ],
                    ),
                  ),
                  GestureDetector(
                    onTap: () => setState(
                      () => _showManualBlockForm = !_showManualBlockForm,
                    ),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 7,
                      ),
                      decoration: BoxDecoration(
                        color: _showManualBlockForm
                            ? AppColors.card
                            : AppColors.primary,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            _showManualBlockForm
                                ? Icons.close_rounded
                                : Icons.person_add_disabled_rounded,
                            size: 15,
                            color: Colors.white,
                          ),
                          const SizedBox(width: 5),
                          Text(
                            _showManualBlockForm ? 'Close' : 'Block User',
                            style: GoogleFonts.inter(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w700,
                              color: Colors.white,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const Divider(color: AppColors.divider, height: 1),
            if (_showManualBlockForm) _buildManualBlockCard(),
            Flexible(
              child: bansAsync.when(
                loading: () => const Padding(
                  padding: EdgeInsets.all(40),
                  child: Center(
                    child: CircularProgressIndicator(
                      color: AppColors.primary,
                      strokeWidth: 2.2,
                    ),
                  ),
                ),
                error: (e, _) => Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text(
                    'Error loading blocked users: $e',
                    style: GoogleFonts.inter(
                      color: AppColors.textMuted,
                      fontSize: 13,
                    ),
                  ),
                ),
                data: (bans) {
                  if (bans.isEmpty) {
                    return Padding(
                      padding: EdgeInsets.fromLTRB(
                        24,
                        36,
                        24,
                        MediaQuery.of(context).padding.bottom + 36,
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            width: 60,
                            height: 60,
                            decoration: BoxDecoration(
                              color: AppColors.surfaceElevated,
                              shape: BoxShape.circle,
                              border: Border.all(color: AppColors.rimSubtle),
                            ),
                            child: const Icon(
                              Icons.verified_user_outlined,
                              color: AppColors.success,
                              size: 28,
                            ),
                          ),
                          const SizedBox(height: 14),
                          Text(
                            'No blocked users',
                            style: GoogleFonts.plusJakartaSans(
                              fontSize: 15.5,
                              fontWeight: FontWeight.w700,
                              color: AppColors.textPrimary,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            'You can block users from any chat or tap "Block User" above.',
                            textAlign: TextAlign.center,
                            style: GoogleFonts.inter(
                              fontSize: 12.5,
                              color: AppColors.textMuted,
                            ),
                          ),
                        ],
                      ),
                    );
                  }

                  return ListView.separated(
                    shrinkWrap: true,
                    padding: EdgeInsets.fromLTRB(
                      16,
                      12,
                      16,
                      MediaQuery.of(context).padding.bottom + 20,
                    ),
                    itemCount: bans.length,
                    separatorBuilder: (_, __) => const SizedBox(height: 8),
                    itemBuilder: (_, idx) {
                      final ban = bans[idx];
                      final isBusy = _unblockingIds.contains(ban.userId);
                      return _BlockedUserRow(
                        ban: ban,
                        isBusy: isBusy,
                        onUnblock: () => _handleUnblock(ban),
                      );
                    },
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildManualBlockCard() {
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.surfaceElevated,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.glassBorderRed),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Block by username or email',
            style: GoogleFonts.plusJakartaSans(
              fontSize: 13.5,
              fontWeight: FontWeight.w700,
              color: AppColors.textPrimary,
            ),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _identifierController,
            style: GoogleFonts.inter(fontSize: 13.5, color: AppColors.textPrimary),
            decoration: InputDecoration(
              hintText: '@username or email@example.com',
              hintStyle: GoogleFonts.inter(color: AppColors.textHint, fontSize: 13),
              filled: true,
              fillColor: AppColors.input,
              isDense: true,
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 12,
                vertical: 11,
              ),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: const BorderSide(color: AppColors.rimSubtle),
              ),
            ),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _reasonController,
            style: GoogleFonts.inter(fontSize: 13.5, color: AppColors.textPrimary),
            decoration: InputDecoration(
              hintText: 'Reason (optional)',
              hintStyle: GoogleFonts.inter(color: AppColors.textHint, fontSize: 13),
              filled: true,
              fillColor: AppColors.input,
              isDense: true,
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 12,
                vertical: 11,
              ),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: const BorderSide(color: AppColors.rimSubtle),
              ),
            ),
          ),
          const SizedBox(height: 10),
          SizedBox(
            width: double.infinity,
            child: ElevatedButton(
              onPressed: _isAdding ? null : _handleManualBlock,
              style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.primary,
                foregroundColor: Colors.white,
                minimumSize: const Size(0, 42),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
              child: _isAdding
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        color: Colors.white,
                        strokeWidth: 2,
                      ),
                    )
                  : const Text('Confirm Block'),
            ),
          ),
        ],
      ),
    );
  }
}

class _BlockedUserRow extends StatelessWidget {
  final SupportBan ban;
  final bool isBusy;
  final VoidCallback onUnblock;

  const _BlockedUserRow({
    required this.ban,
    required this.isBusy,
    required this.onUnblock,
  });

  @override
  Widget build(BuildContext context) {
    final initial = ban.displayName.replaceFirst('@', '').isNotEmpty
        ? ban.displayName.replaceFirst('@', '')[0].toUpperCase()
        : 'U';

    return Container(
      padding: const EdgeInsets.all(13),
      decoration: BoxDecoration(
        color: AppColors.surfaceElevated,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.rimSubtle),
      ),
      child: Row(
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: AppColors.card,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: AppColors.glassBorderRed),
            ),
            clipBehavior: Clip.antiAlias,
            child: ban.avatarUrl != null && ban.avatarUrl!.isNotEmpty
                ? CachedNetworkImage(
                    imageUrl: ban.avatarUrl!,
                    fit: BoxFit.cover,
                    errorWidget: (_, __, ___) => Center(
                      child: Text(
                        initial,
                        style: GoogleFonts.plusJakartaSans(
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
                        fontWeight: FontWeight.w700,
                        color: AppColors.textPrimary,
                      ),
                    ),
                  ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  ban.displayName,
                  style: GoogleFonts.plusJakartaSans(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: AppColors.textPrimary,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                if (ban.email != null &&
                    ban.email!.isNotEmpty &&
                    ban.displayName != ban.email)
                  Text(
                    ban.email!,
                    style: GoogleFonts.inter(
                      fontSize: 11.5,
                      color: AppColors.textMuted,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                const SizedBox(height: 3),
                Text(
                  ban.reason.isNotEmpty
                      ? '${ban.reason} · ${ban.timeAgo}'
                      : 'Blocked ${ban.timeAgo}',
                  style: GoogleFonts.inter(
                    fontSize: 11.5,
                    color: AppColors.textSecondary,
                  ),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          GestureDetector(
            onTap: isBusy ? null : onUnblock,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: AppColors.success.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(11),
                border: Border.all(
                  color: AppColors.success.withValues(alpha: 0.4),
                ),
              ),
              child: isBusy
                  ? const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: AppColors.success,
                      ),
                    )
                  : Text(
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
}
