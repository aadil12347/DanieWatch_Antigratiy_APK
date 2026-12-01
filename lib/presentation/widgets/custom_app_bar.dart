import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'liquid_tap_effect.dart';

class CustomAppBar extends ConsumerStatefulWidget {
  final Widget child;
  final bool extendBehindAppBar;
  final bool isSearchScreen;
  final bool showBackButton;

  const CustomAppBar({
    super.key,
    required this.child,
    this.extendBehindAppBar = false,
    this.isSearchScreen = false,
    this.showBackButton = false,
  });

  @override
  ConsumerState<CustomAppBar> createState() => _CustomAppBarState();
}

class _CustomAppBarState extends ConsumerState<CustomAppBar>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final Animation<Offset> _slideAnimation;
  late final Animation<double> _fadeAnimation;

  bool _isVisible = true;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 300),
    );
    _slideAnimation = Tween<Offset>(
      begin: Offset.zero,
      end: const Offset(0, -1.0),
    ).animate(CurvedAnimation(
      parent: _controller,
      curve: Curves.easeInOut,
    ));
    _fadeAnimation = Tween<double>(
      begin: 1.0,
      end: 0.0,
    ).animate(CurvedAnimation(
      parent: _controller,
      curve: Curves.easeInOut,
    ));
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _handleScroll(ScrollNotification notification) {
    if (notification is ScrollUpdateNotification &&
        notification.metrics.axis == Axis.vertical &&
        notification.scrollDelta != null) {
      if (notification.scrollDelta! > 10 &&
          _isVisible &&
          !widget.isSearchScreen) {
        _isVisible = false;
        _controller.forward();
      } else if (notification.scrollDelta! < -10 && !_isVisible) {
        _isVisible = true;
        _controller.reverse();
      } else if (notification.metrics.pixels <= 0 && !_isVisible) {
        _isVisible = true;
        _controller.reverse();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        Positioned.fill(
          child: NotificationListener<ScrollNotification>(
            onNotification: (notification) {
              _handleScroll(notification);
              return false;
            },
            child: widget.extendBehindAppBar
                ? widget.child
                : Padding(
                    padding: const EdgeInsets.only(top: kToolbarHeight),
                    child: widget.child,
                  ),
          ),
        ),
        if (widget.showBackButton)
          Positioned(
            top: MediaQuery.paddingOf(context).top + 8,
            left: 12,
            child: FadeTransition(
              opacity: _fadeAnimation,
              child: SlideTransition(
                position: _slideAnimation,
                child: Semantics(
                  button: true,
                  label: 'Back',
                  child: LiquidTapEffect(
                    onTap: () {
                      if (context.canPop()) {
                        context.pop();
                      } else {
                        context.go('/home');
                      }
                    },
                    child: Container(
                      width: 48,
                      height: 48,
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.5),
                        shape: BoxShape.circle,
                        border: Border.all(color: Colors.white24),
                      ),
                      child: const Icon(
                        Icons.arrow_back_ios_new_rounded,
                        color: Colors.white,
                        size: 18,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}
