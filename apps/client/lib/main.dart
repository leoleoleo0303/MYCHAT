import 'dart:async';

import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';

import 'screens/auth_screen.dart';
import 'screens/home_screen.dart';
import 'services/legacy_data_migration.dart';
import 'services/push_notification_service.dart';
import 'state/app_controller.dart';
import 'state/app_route_observer.dart';
import 'theme/app_theme.dart';
import 'widgets/common_widgets.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Before any storage access: the Windows data folder moved with the
  // rename to MYChat.
  await migrateLegacyAppData();
  // Loads libmpv for the music player (browser audio on the web).
  MediaKit.ensureInitialized();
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
  // Mobile OSes may stop the process soon after it leaves the foreground,
  // so pending backup changes are written then.
  late final AppLifecycleListener _lifecycle = AppLifecycleListener(
    onHide: widget.controller.backup.onAppPaused,
    onDetach: widget.controller.backup.onAppPaused,
  );

  @override
  void initState() {
    super.initState();
    _lifecycle;
    unawaited(widget.controller.bootstrap());
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    widget.controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
        debugShowCheckedModeBanner: false,
        title: 'MYChat',
        navigatorObservers: <NavigatorObserver>[appRouteObserver],
        theme: AppTheme.light(),
        darkTheme: AppTheme.dark(),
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
