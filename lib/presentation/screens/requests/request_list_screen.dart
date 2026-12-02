import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:go_router/go_router.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/utils/toast_utils.dart';
import '../../../domain/models/support_ban.dart';
import '../../../domain/models/support_ticket.dart';
import '../../providers/support_provider.dart';

class RequestListScreen extends ConsumerStatefulWidget {
  const RequestListScreen({super.key});

  @override
  ConsumerState<RequestListScreen> createState() => _RequestListScreenState();
}

class _RequestListScreenState extends ConsumerState<RequestListScreen> {
  bool _selectionMode = false;
  final Set<String> _selectedIds = {};
  String _statusFilter = 'all';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      loadHiddenTicketIds(ref, isAdmin: false);
    });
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
      if (_selectedIds.length == tickets.length) {
        _selectedIds.clear();
        _selectionMode = false;
      } else {
        _selectedIds.addAll(tickets.map((t) => t.id));
      }
    });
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
          'Delete $count request${count > 1 ? 's' : ''}?',
          style: GoogleFonts.plusJakartaSans(
            fontWeight: FontWeight.w700,
            color: AppColors.textPrimary,
          ),
        ),
        content: Text(
          'This will permanently delete ${count > 1 ? 'these conversations' : 'this conversation'} and all messages.',
          style: GoogleFonts.inter(
            fontSize: 13.5,
            color: AppColors.textSecondary,
            height: 1.5,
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

    final service = ref.read(supportServiceProvider);
    final ok = await service.deleteTickets(_selectedIds.toList());

    ref.invalidate(userTicketsProvider);
    ref.invalidate(allTicketsProvider);

    if (mounted) {
      if (ok) {
        CustomToast.show(
          context,
          'Deleted $count request${count > 1 ? 's' : ''}',
          type: ToastType.success,
        );
        setState(() {
          _selectedIds.clear();
          _selectionMode = false;
        });
      } else {
        CustomToast.show(
          context,
          'Failed to delete request(s)',
          type: ToastType.error,
        );
      }
    }
  }

  void _exitSelectionMode() {
    setState(() {
      _selectedIds.clear();
      _selectionMode = false;
    });
  }

  List<SupportTicket> _applyFilter(List<SupportTicket> tickets) {
    switch (_statusFilter) {
      case 'active':
        return tickets.where((t) => !t.isClosed).toList();
      case 'completed':
        return tickets.where((t) => t.status == 'completed').toList();
      case 'rejected':
        return tickets.where((t) => t.status == 'rejected').toList();
      default:
        return tickets;
    }
  }

  @override
  Widget build(BuildContext context) {
    final ticketsAsync = ref.watch(userTicketsProvider);
    final currentBan = ref.watch(currentUserBanProvider).valueOrNull;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_selectionMode) {
          _exitSelectionMode();
          return;
        }
        if (context.canPop()) {
          context.pop();
        } else {
          context.go('/profile');
        }
      },
      child: Scaffold(
        backgroundColor: AppColors.background,
        appBar: AppBar(
          backgroundColor: AppColors.surface,
          surfaceTintColor: Colors.transparent,
          elevation: 0,
          leading: _selectionMode
              ? IconButton(
                  icon: const Icon(Icons.close_rounded),
                  onPressed: _exitSelectionMode,
                )
              : IconButton(
                  icon: const Icon(
                    Icons.arrow_back_ios_new_rounded,
                    size: 19,
                  ),
                  onPressed: () {
                    if (context.canPop()) {
                      context.pop();
                    } else {
                      context.go('/profile');
                    }
                  },
                ),
          title: Text(
            _selectionMode ? '${_selectedIds.length} selected' : 'Support Chat',
            style: GoogleFonts.plusJakartaSans(
              fontSize: 18,
              fontWeight: FontWeight.w800,
              letterSpacing: -0.3,
            ),
          ),
          actions: _selectionMode
              ? [
                  ticketsAsync.whenOrNull(
                        data: (tickets) => IconButton(
                          icon: Icon(
                            _selectedIds.length == tickets.length
                                ? Icons.deselect_rounded
                                : Icons.select_all_rounded,
                          ),
                          tooltip: 'Select all',
                          onPressed: () => _selectAll(tickets),
                        ),
                      ) ??
                      const SizedBox(),
                  IconButton(
                    icon: const Icon(
                      Icons.delete_outline_rounded,
                      color: AppColors.primaryOnGlass,
                    ),
                    tooltip: 'Delete selected',
                    onPressed: _deleteSelected,
                  ),
                ]
              : null,
          bottom: const PreferredSize(
            preferredSize: Size.fromHeight(1),
            child: Divider(height: 1, thickness: 1, color: AppColors.divider),
          ),
        ),
        floatingActionButton: (_selectionMode || currentBan != null)
            ? null
            : _buildFAB(context),
        body: ticketsAsync.when(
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
            if (tickets.isEmpty) {
              return _buildEmptyState(context, currentBan);
            }
            final filtered = _applyFilter(tickets);

            return Column(
              children: [
                if (currentBan != null) _buildBlockedBanner(currentBan),
                if (tickets.length > 1) _buildFilterBar(tickets),
                Expanded(
                  child: filtered.isEmpty
                      ? Center(
                          child: Text(
                            'No requests in this filter',
                            style: GoogleFonts.inter(
                              fontSize: 14,
                              color: AppColors.textMuted,
                            ),
                          ),
                        )
                      : ListView.builder(
                          padding: const EdgeInsets.fromLTRB(16, 10, 16, 100),
                          itemCount: filtered.length,
                          itemBuilder: (context, index) => _TicketCard(
                            ticket: filtered[index],
                            selectionMode: _selectionMode,
                            isSelected: _selectedIds.contains(filtered[index].id),
                            onTap: () {
                              if (_selectionMode) {
                                _toggleSelection(filtered[index].id);
                              } else {
                                context.push('/requests/chat/${filtered[index].id}');
                              }
                            },
                            onLongPress: () {
                              if (!_selectionMode) {
                                HapticFeedback.mediumImpact();
                                setState(() => _selectionMode = true);
                              }
                              _toggleSelection(filtered[index].id);
                            },
                          ),
                        ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _buildBlockedBanner(SupportBan ban) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: const BoxDecoration(
        color: AppColors.errorBg,
        border: Border(
          bottom: BorderSide(color: AppColors.glassBorderRed, width: 1),
        ),
      ),
      child: Row(
        children: [
          const Icon(
            Icons.block_rounded,
            size: 18,
            color: AppColors.primaryOnGlass,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Support messaging restricted',
                  style: GoogleFonts.plusJakartaSans(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: AppColors.textPrimary,
                  ),
                ),
                Text(
                  ban.reason.isNotEmpty
                      ? 'Reason: ${ban.reason}'
                      : 'You cannot start new requests or reply while blocked by an admin.',
                  style: GoogleFonts.inter(
                    fontSize: 11.5,
                    color: AppColors.textSecondary,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildFilterBar(List<SupportTicket> tickets) {
    final activeCount = tickets.where((t) => !t.isClosed).length;
    final completedCount = tickets.where((t) => t.status == 'completed').length;
    final rejectedCount = tickets.where((t) => t.status == 'rejected').length;

    final tabs = [
      ('all', 'All', tickets.length),
      ('active', 'Active', activeCount),
      ('completed', 'Completed', completedCount),
      ('rejected', 'Rejected', rejectedCount),
    ];

    return SizedBox(
      height: 48,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
        itemCount: tabs.length,
        separatorBuilder: (_, __) => const SizedBox(width: 8),
        itemBuilder: (_, idx) {
          final (key, label, count) = tabs[idx];
          final active = _statusFilter == key;
          return GestureDetector(
            onTap: () => setState(() => _statusFilter = key),
            child: AnimatedContainer(
              duration: AppMotion.fast,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: active
                    ? AppColors.primary.withValues(alpha: 0.16)
                    : AppColors.surfaceElevated,
                borderRadius: BorderRadius.circular(20),
                border: Border.all(
                  color: active ? AppColors.glassBorderRed : AppColors.rimSubtle,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    label,
                    style: GoogleFonts.inter(
                      fontSize: 12,
                      fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                      color: active
                          ? AppColors.primaryOnGlass
                          : AppColors.textSecondary,
                    ),
                  ),
                  const SizedBox(width: 5),
                  Text(
                    '$count',
                    style: GoogleFonts.inter(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: active
                          ? AppColors.primaryOnGlass.withValues(alpha: 0.85)
                          : AppColors.textMuted,
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildFAB(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        gradient: const LinearGradient(
          colors: [AppColors.primary, AppColors.primaryHover],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        border: Border.all(color: AppColors.glassHighlightRed),
        boxShadow: const [
          BoxShadow(
            color: AppColors.primaryGlow,
            blurRadius: 16,
            offset: Offset(0, 6),
          ),
        ],
      ),
      child: FloatingActionButton.extended(
        onPressed: () => context.push('/requests/new'),
        backgroundColor: Colors.transparent,
        elevation: 0,
        icon: const Icon(Icons.add_rounded, color: Colors.white),
        label: Text(
          'New Request',
          style: GoogleFonts.plusJakartaSans(
            fontWeight: FontWeight.w700,
            color: Colors.white,
          ),
        ),
      ),
    );
  }

  Widget _buildEmptyState(BuildContext context, SupportBan? ban) {
    final isBlocked = ban != null;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(36),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 84,
              height: 84,
              decoration: BoxDecoration(
                color: AppColors.primary.withValues(alpha: 0.12),
                shape: BoxShape.circle,
                border: Border.all(color: AppColors.glassBorderRed),
              ),
              child: Icon(
                isBlocked ? Icons.block_rounded : Icons.support_agent_rounded,
                size: 40,
                color: AppColors.primaryOnGlass,
              ),
            ),
            const SizedBox(height: 22),
            Text(
              isBlocked ? 'Messaging Restricted' : 'No Conversations Yet',
              style: GoogleFonts.plusJakartaSans(
                fontSize: 20,
                fontWeight: FontWeight.w800,
                color: AppColors.textPrimary,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              isBlocked
                  ? (ban.reason.isNotEmpty
                      ? 'Blocked by admin: ${ban.reason}'
                      : 'You are currently blocked from contacting support.')
                  : 'Request a movie or series, report a bug,\nor chat directly with the team.',
              textAlign: TextAlign.center,
              style: GoogleFonts.inter(
                fontSize: 13.5,
                color: AppColors.textSecondary,
                height: 1.5,
              ),
            ),
            if (!isBlocked) ...[
              const SizedBox(height: 26),
              GestureDetector(
                onTap: () => context.push('/requests/new'),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 24,
                    vertical: 13,
                  ),
                  decoration: BoxDecoration(
                    gradient: const LinearGradient(
                      colors: [AppColors.primary, AppColors.primaryHover],
                    ),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: AppColors.glassHighlightRed),
                    boxShadow: const [
                      BoxShadow(
                        color: AppColors.primaryGlow,
                        blurRadius: 14,
                        offset: Offset(0, 4),
                      ),
                    ],
                  ),
                  child: Text(
                    'Start Your First Request',
                    style: GoogleFonts.plusJakartaSans(
                      fontWeight: FontWeight.w700,
                      color: Colors.white,
                      fontSize: 14,
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _TicketCard extends StatelessWidget {
  final SupportTicket ticket;
  final bool selectionMode;
  final bool isSelected;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  const _TicketCard({
    required this.ticket,
    required this.selectionMode,
    required this.isSelected,
    required this.onTap,
    required this.onLongPress,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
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
            padding: const EdgeInsets.all(15),
            decoration: BoxDecoration(
              color: isSelected
                  ? AppColors.primary.withValues(alpha: 0.1)
                  : AppColors.surfaceElevated,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(
                color: isSelected
                    ? AppColors.primary.withValues(alpha: 0.55)
                    : ticket.unreadByUser
                        ? AppColors.glassBorderRed
                        : AppColors.rimSubtle,
                width: isSelected ? 1.5 : 1,
              ),
            ),
            child: Row(
              children: [
                if (selectionMode)
                  AnimatedContainer(
                    duration: AppMotion.fast,
                    width: 24,
                    height: 24,
                    margin: const EdgeInsets.only(right: 14),
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: isSelected
                          ? AppColors.primary
                          : Colors.transparent,
                      border: Border.all(
                        color: isSelected
                            ? AppColors.primary
                            : AppColors.textMuted,
                        width: 2,
                      ),
                    ),
                    child: isSelected
                        ? const Icon(
                            Icons.check_rounded,
                            size: 15,
                            color: Colors.white,
                          )
                        : null,
                  )
                else
                  Container(
                    width: 42,
                    height: 42,
                    decoration: BoxDecoration(
                      color: ticket.categoryColor.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: ticket.categoryColor.withValues(alpha: 0.24),
                      ),
                    ),
                    child: Icon(
                      ticket.categoryIcon,
                      color: ticket.categoryColor,
                      size: 20,
                    ),
                  ),
                if (!selectionMode) const SizedBox(width: 13),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              ticket.subject,
                              style: GoogleFonts.plusJakartaSans(
                                fontSize: 14.5,
                                fontWeight: ticket.unreadByUser
                                    ? FontWeight.w700
                                    : FontWeight.w600,
                                color: AppColors.textPrimary,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            ticket.timeAgo,
                            style: GoogleFonts.inter(
                              fontSize: 11,
                              color: AppColors.textMuted,
                            ),
                          ),
                        ],
                      ),
                      if (ticket.lastMessagePreview != null) ...[
                        const SizedBox(height: 4),
                        Text(
                          ticket.lastMessagePreview!,
                          style: GoogleFonts.inter(
                            fontSize: 12.5,
                            color: AppColors.textSecondary,
                            height: 1.35,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          if (ticket.showStatusBadge) ...[
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 7,
                                vertical: 2.5,
                              ),
                              decoration: BoxDecoration(
                                color: ticket.statusColor.withValues(alpha: 0.14),
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Text(
                                ticket.statusLabel,
                                style: GoogleFonts.inter(
                                  fontSize: 10,
                                  fontWeight: FontWeight.w700,
                                  color: ticket.statusColor,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                          ],
                          Text(
                            ticket.categoryLabel,
                            style: GoogleFonts.inter(
                              fontSize: 10.5,
                              color: AppColors.textMuted,
                            ),
                          ),
                          const Spacer(),
                          if (ticket.unreadByUser)
                            Container(
                              width: 8,
                              height: 8,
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
}
