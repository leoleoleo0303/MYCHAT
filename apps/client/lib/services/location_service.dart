import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';

final class LocationException implements Exception {
  const LocationException(this.message, {this.canOpenSettings = false});

  final String message;

  /// The user can fix this in the system location/app settings.
  final bool canOpenSettings;

  @override
  String toString() => message;
}

final class CurrentLocation {
  const CurrentLocation({
    required this.latitude,
    required this.longitude,
    required this.accuracyMeters,
  });

  final double latitude;
  final double longitude;
  final double? accuracyMeters;
}

/// One-shot position lookup for location messages. Nothing is tracked in the
/// background and no coordinates leave the device except inside an encrypted
/// message the user chose to send.
final class LocationService {
  const LocationService();

  Future<CurrentLocation> current() async {
    // Browsers have no "service enabled" switch; asking is the permission prompt.
    if (!kIsWeb && !await Geolocator.isLocationServiceEnabled()) {
      throw const LocationException(
        '系统定位服务已关闭，请在系统设置中开启定位后重试',
        canOpenSettings: true,
      );
    }
    LocationPermission permission = await Geolocator.checkPermission();
    if (permission == LocationPermission.denied) {
      permission = await Geolocator.requestPermission();
    }
    if (permission == LocationPermission.denied) {
      throw const LocationException('没有获得定位权限');
    }
    if (permission == LocationPermission.deniedForever) {
      throw const LocationException(
        '定位权限已被永久拒绝，请在系统设置中为 MyWechat 开启定位',
        canOpenSettings: true,
      );
    }
    try {
      final Position position = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: Duration(seconds: 20),
        ),
      );
      return CurrentLocation(
        latitude: position.latitude,
        longitude: position.longitude,
        accuracyMeters: position.accuracy > 0 ? position.accuracy : null,
      );
    } on Object catch (error) {
      // Fall back to the last fix (e.g. indoors where GPS times out).
      final Position? last = kIsWeb ? null : await _lastKnown();
      if (last != null) {
        return CurrentLocation(
          latitude: last.latitude,
          longitude: last.longitude,
          accuracyMeters: last.accuracy > 0 ? last.accuracy : null,
        );
      }
      if (error is TimeoutException) {
        throw const LocationException(
          '定位超时：请到信号更好的地方，或打开 Wi-Fi/移动网络后重试',
        );
      }
      if (error is PermissionDeniedException) {
        throw const LocationException('没有获得定位权限');
      }
      if (error is LocationServiceDisabledException) {
        throw const LocationException(
          '系统定位服务已关闭，请在系统设置中开启定位后重试',
          canOpenSettings: true,
        );
      }
      throw LocationException('获取位置失败：$error');
    }
  }

  Future<void> openSettings() async {
    if (kIsWeb) {
      return;
    }
    if (!await Geolocator.openLocationSettings()) {
      await Geolocator.openAppSettings();
    }
  }

  static Future<Position?> _lastKnown() async {
    try {
      return await Geolocator.getLastKnownPosition();
    } on Object {
      return null;
    }
  }
}
