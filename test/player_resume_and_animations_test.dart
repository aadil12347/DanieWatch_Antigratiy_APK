import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:daniewatch_app/presentation/screens/video_player/ambient_pause_overlay.dart';
import 'package:daniewatch_app/presentation/screens/video_player/player_controller.dart';

void main() {
  group('AmbientPauseOverlay animation lifecycle', () {
    testWidgets('animates cleanly on arrival, exit, and reduced motion without ticker leaks',
        (tester) async {
      final controller = PlayerController();
      addTearDown(controller.dispose);

      Widget buildOverlay({required bool visible, bool disableAnimations = false}) {
        return MaterialApp(
          home: MediaQuery(
            data: MediaQueryData(
              size: const Size(840, 390),
              disableAnimations: disableAnimations,
            ),
            child: Scaffold(
              body: Stack(
                fit: StackFit.expand,
                children: [
                  AmbientPauseOverlay(
                    controller: controller,
                    visible: visible,
                    title: 'Interstellar (2014)',
                    genres: const ['Sci-Fi', 'Drama'],
                    description: 'A team of explorers travel through a wormhole.',
                    onBack: () {},
                  ),
                ],
              ),
            ),
          ),
        );
      }

      // 1. Initial hidden state renders nothing interactive
      await tester.pumpWidget(buildOverlay(visible: false));
      expect(find.text('Resume'), findsNothing);

      // 2. Arrival animates forward and completes cleanly
      await tester.pumpWidget(buildOverlay(visible: true));
      await tester.pump(const Duration(milliseconds: 220));
      expect(find.text('Resume'), findsOneWidget);
      await tester.pumpAndSettle();
      expect(find.text('Interstellar'), findsOneWidget);

      // 3. Reversing hides and collapses back cleanly
      await tester.pumpWidget(buildOverlay(visible: false));
      await tester.pumpAndSettle();
      expect(find.text('Resume'), findsNothing);

      // 4. Reduced motion jumps immediately with Resume reachable
      await tester.pumpWidget(
        buildOverlay(visible: true, disableAnimations: true),
      );
      await tester.pump();
      expect(find.text('Resume'), findsOneWidget);
    });
  });
}
