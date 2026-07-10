// Smoke test: the lobby renders and shows the title + deploy button.
import 'package:flutter_test/flutter_test.dart';

import 'package:gun_arena/main.dart';

void main() {
  testWidgets('Lobby shows title and deploy button', (tester) async {
    await tester.pumpWidget(const GunArenaApp());
    expect(find.text('GUN ARENA'), findsOneWidget);
    expect(find.text('DEPLOY'), findsOneWidget);
  });
}
