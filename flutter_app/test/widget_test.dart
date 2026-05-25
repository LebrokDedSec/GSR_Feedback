import 'package:flutter_test/flutter_test.dart';

import 'package:flutter_app/main.dart';

void main() {
  testWidgets('GSR dashboard smoke test', (WidgetTester tester) async {
    await tester.pumpWidget(const GsrApp());

    expect(find.text('GSR Live Monitor'), findsOneWidget);
    expect(find.text('Port COM'), findsOneWidget);
    expect(find.text('Wyczysc wykres'), findsOneWidget);
  });
}
