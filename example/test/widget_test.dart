import 'package:flutter_test/flutter_test.dart';

import 'package:text_morph_demo/main.dart';

void main() {
  testWidgets('app renders smoke test', (WidgetTester tester) async {
    await tester.pumpWidget(const TextMorphDemoApp());
    await tester.pump();
    expect(find.text('text_morph_flutter Demo'), findsOneWidget);
  });
}
