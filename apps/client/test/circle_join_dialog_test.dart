import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mywechat_client/screens/circle_detail_screen.dart';

void main() {
  for (final bool submit in <bool>[true, false]) {
    testWidgets(
      'access level dialog ${submit ? 'selects a level' : 'cancels'}',
      (tester) async {
        bool closed = false;
        int? selected;
        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () async {
                    selected = await pickCircleAccessLevel(
                      context,
                      memberName: '测试成员',
                      currentLevel: 0,
                      maxLevel: 2,
                    );
                    closed = true;
                  },
                  child: const Text('设置'),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('设置'));
        await tester.pumpAndSettle();
        expect(find.text('三级加密'), findsNothing);
        await tester.tap(find.text(submit ? '二级加密' : '取消'));
        await tester.pumpAndSettle();

        expect(closed, isTrue);
        expect(selected, submit ? 2 : null);
        expect(tester.takeException(), isNull);
      },
    );
  }
}
