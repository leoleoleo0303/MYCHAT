import 'dart:async';

import 'package:flutter/material.dart';

import 'screens/auth_screen.dart';
import 'screens/home_screen.dart';
import 'services/push_notification_service.dart';
import 'state/app_controller.dart';
import 'state/app_route_observer.dart';
import 'widgets/common_widgets.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final PushNotificationService push = PushNotificationService();
  await push.initialize();
  runApp(MyWechatApp(controller: AppController(pushService: push)));
}

final class MyWechatApp extends StatefulWidget {
  const MyWechatApp({required this.controller, super.key});

  final AppController controller;

  @override
  State<MyWechatApp> createState() => _MyWechatAppState();
}

final class _MyWechatAppState extends State<MyWechatApp> {
  @override
  void initState() {
    super.initState();
    unawaited(widget.controller.bootstrap());
  }

  @override
  void dispose() {
    widget.controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
        debugShowCheckedModeBanner: false,
        title: 'MyWechat',
        navigatorObservers: <NavigatorObserver>[appRouteObserver],
        theme: ThemeData(
          colorScheme: ColorScheme.fromSeed(
            seedColor: const Color(0xFF07C160),
            brightness: Brightness.light,
          ),
          useMaterial3: true,
          inputDecorationTheme: const InputDecorationTheme(
            filled: true,
          ),
        ),
        darkTheme: ThemeData(
          colorScheme: ColorScheme.fromSeed(
            seedColor: const Color(0xFF07C160),
            brightness: Brightness.dark,
          ),
          useMaterial3: true,
          inputDecorationTheme: const InputDecorationTheme(
            filled: true,
          ),
        ),
        home: AnimatedBuilder(
          animation: widget.controller,
          builder: (BuildContext context, Widget? child) => switch (
                widget.controller.status
              ) {
                AppStatus.booting => const Scaffold(
                    body: LoadingView(label: '正在安全恢复会话'),
                  ),
                AppStatus.signedOut => AuthScreen(
                    controller: widget.controller,
                  ),
                AppStatus.signedIn => HomeScreen(
                    controller: widget.controller,
                  ),
                AppStatus.failed => Scaffold(
                    body: ErrorView(
                      message: widget.controller.error ?? '应用初始化失败',
                      onRetry: widget.controller.bootstrap,
                    ),
                  ),
              },
        ),
      );
}
