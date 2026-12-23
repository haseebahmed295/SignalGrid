import 'package:flutter_test/flutter_test.dart';
import 'package:signalgrid_mobile/main.dart';

void main() {
  testWidgets('SignalGrid renders navigation tabs', (WidgetTester tester) async {
    await tester.pumpWidget(const SignalGridApp());
    expect(find.text('Live Map'), findsOneWidget);
    expect(find.text('Zones'), findsOneWidget);
    expect(find.text('Monitor'), findsOneWidget);
  });
}
