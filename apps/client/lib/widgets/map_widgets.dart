import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:url_launcher/url_launcher.dart';

import '../models/message_models.dart';

/// AMap (高德) raster tiles. They are published in GCJ-02, the coordinate
/// system mandated in mainland China, so device (WGS-84) positions are
/// converted before drawing. Override with --dart-define=MAP_TILE_URL=... and
/// MAP_TILE_GCJ02=false for a WGS-84 tile server such as OpenStreetMap.
abstract final class MapConfig {
  static const String tileUrl = String.fromEnvironment(
    'MAP_TILE_URL',
    defaultValue:
        'https://webrd0{s}.is.autonavi.com/appmaptile?lang=zh_cn&size=1&scale=1&style=8&x={x}&y={y}&z={z}',
  );
  static const bool gcj02 = bool.fromEnvironment('MAP_TILE_GCJ02', defaultValue: true);
  static const List<String> subdomains = <String>['1', '2', '3', '4'];
  static const String attribution = String.fromEnvironment(
    'MAP_ATTRIBUTION',
    defaultValue: '© 高德地图',
  );

  /// Position to draw for a WGS-84 coordinate on the configured tiles.
  static LatLng display(double latitude, double longitude) {
    if (!gcj02) {
      return LatLng(latitude, longitude);
    }
    final (double lat, double lng) = Gcj02.fromWgs84(latitude, longitude);
    return LatLng(lat, lng);
  }
}

/// WGS-84 → GCJ-02 ("Mars coordinates"); identity outside mainland China.
abstract final class Gcj02 {
  static const double _a = 6378245.0;
  static const double _ee = 0.00669342162296594323;

  static (double, double) fromWgs84(double lat, double lng) {
    if (_outOfChina(lat, lng)) {
      return (lat, lng);
    }
    double dLat = _transformLat(lng - 105.0, lat - 35.0);
    double dLng = _transformLng(lng - 105.0, lat - 35.0);
    final double radLat = lat / 180.0 * math.pi;
    double magic = math.sin(radLat);
    magic = 1 - _ee * magic * magic;
    final double sqrtMagic = math.sqrt(magic);
    dLat = (dLat * 180.0) / ((_a * (1 - _ee)) / (magic * sqrtMagic) * math.pi);
    dLng = (dLng * 180.0) / (_a / sqrtMagic * math.cos(radLat) * math.pi);
    return (lat + dLat, lng + dLng);
  }

  static bool _outOfChina(double lat, double lng) =>
      lng < 72.004 || lng > 137.8347 || lat < 0.8293 || lat > 55.8271;

  static double _transformLat(double x, double y) {
    double ret = -100.0 + 2.0 * x + 3.0 * y + 0.2 * y * y + 0.1 * x * y + 0.2 * math.sqrt(x.abs());
    ret += (20.0 * math.sin(6.0 * x * math.pi) + 20.0 * math.sin(2.0 * x * math.pi)) * 2.0 / 3.0;
    ret += (20.0 * math.sin(y * math.pi) + 40.0 * math.sin(y / 3.0 * math.pi)) * 2.0 / 3.0;
    ret += (160.0 * math.sin(y / 12.0 * math.pi) + 320 * math.sin(y * math.pi / 30.0)) * 2.0 / 3.0;
    return ret;
  }

  static double _transformLng(double x, double y) {
    double ret = 300.0 + x + 2.0 * y + 0.1 * x * x + 0.1 * x * y + 0.1 * math.sqrt(x.abs());
    ret += (20.0 * math.sin(6.0 * x * math.pi) + 20.0 * math.sin(2.0 * x * math.pi)) * 2.0 / 3.0;
    ret += (20.0 * math.sin(x * math.pi) + 40.0 * math.sin(x / 3.0 * math.pi)) * 2.0 / 3.0;
    ret += (150.0 * math.sin(x / 12.0 * math.pi) + 300.0 * math.sin(x / 30.0 * math.pi)) * 2.0 / 3.0;
    return ret;
  }
}

TileLayer _tiles() => TileLayer(
      urlTemplate: MapConfig.tileUrl,
      subdomains: MapConfig.subdomains,
      userAgentPackageName: 'com.mywechat.client',
      maxNativeZoom: 18,
    );

MarkerLayer _pin(LatLng point, {double size = 40}) => MarkerLayer(
      markers: <Marker>[
        Marker(
          point: point,
          width: size,
          height: size,
          alignment: Alignment.topCenter,
          child: Icon(Icons.location_on, color: const Color(0xFFE53935), size: size),
        ),
      ],
    );

/// Non-interactive map thumbnail with a pin; used in bubbles and dialogs.
final class MiniMap extends StatelessWidget {
  const MiniMap({
    required this.latitude,
    required this.longitude,
    this.height = 140,
    this.zoom = 16,
    this.onTap,
    super.key,
  });

  final double latitude;
  final double longitude;
  final double height;
  final double zoom;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final LatLng point = MapConfig.display(latitude, longitude);
    return ClipRRect(
      borderRadius: BorderRadius.circular(10),
      child: SizedBox(
        height: height,
        child: Stack(
          children: <Widget>[
            FlutterMap(
              options: MapOptions(
                initialCenter: point,
                initialZoom: zoom,
                interactionOptions: const InteractionOptions(flags: InteractiveFlag.none),
              ),
              children: <Widget>[_tiles(), _pin(point, size: 34)],
            ),
            if (onTap != null)
              Positioned.fill(
                child: Material(
                  type: MaterialType.transparency,
                  child: InkWell(onTap: onTap),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Full-screen, zoomable map for one shared location.
final class LocationMapScreen extends StatefulWidget {
  const LocationMapScreen({required this.location, super.key});

  final LocationPayload location;

  @override
  State<LocationMapScreen> createState() => _LocationMapScreenState();
}

final class _LocationMapScreenState extends State<LocationMapScreen> {
  final MapController _map = MapController();

  @override
  void dispose() {
    _map.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final LocationPayload location = widget.location;
    final LatLng point = MapConfig.display(location.latitude, location.longitude);
    final ColorScheme colors = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: Text(location.label ?? '位置')),
      body: Stack(
        children: <Widget>[
          FlutterMap(
            mapController: _map,
            options: MapOptions(initialCenter: point, initialZoom: 16, maxZoom: 19),
            children: <Widget>[
              _tiles(),
              if (location.accuracyMeters != null)
                CircleLayer(
                  circles: <CircleMarker>[
                    CircleMarker(
                      point: point,
                      radius: location.accuracyMeters!,
                      useRadiusInMeter: true,
                      color: colors.primary.withValues(alpha: 0.12),
                      borderColor: colors.primary.withValues(alpha: 0.5),
                      borderStrokeWidth: 1,
                    ),
                  ],
                ),
              _pin(point),
              // Top-left: the bottom edge is covered by the place card and
              // the top-right corner by the zoom buttons.
              const SimpleAttributionWidget(
                source: Text(MapConfig.attribution),
                alignment: Alignment.topLeft,
              ),
            ],
          ),
          Positioned(
            right: 16,
            top: 16,
            child: Column(
              children: <Widget>[
                _MapButton(icon: Icons.add, onTap: () => _zoom(1)),
                const SizedBox(height: 8),
                _MapButton(icon: Icons.remove, onTap: () => _zoom(-1)),
                const SizedBox(height: 8),
                _MapButton(
                  icon: Icons.my_location,
                  onTap: () => _map.move(point, 16),
                ),
              ],
            ),
          ),
          Positioned(
            left: 16,
            right: 16,
            bottom: 24,
            child: Card(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 12, 12),
                child: Row(
                  children: <Widget>[
                    Icon(Icons.location_on, color: colors.error),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          Text(
                            location.label ?? '共享的位置',
                            style: Theme.of(context).textTheme.titleSmall,
                          ),
                          Text(
                            '${location.coordinatesLabel}'
                            '${location.accuracyMeters == null ? '' : ' · 精度约 ${location.accuracyMeters!.round()} 米'}',
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ],
                      ),
                    ),
                    FilledButton.icon(
                      onPressed: () => launchUrl(
                        location.amapUri,
                        mode: LaunchMode.externalApplication,
                      ),
                      icon: const Icon(Icons.navigation_outlined, size: 18),
                      label: const Text('导航'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  void _zoom(double delta) {
    final MapCamera camera = _map.camera;
    _map.move(camera.center, (camera.zoom + delta).clamp(3, 19));
  }
}

final class _MapButton extends StatelessWidget {
  const _MapButton({required this.icon, required this.onTap});

  final IconData icon;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Material(
        color: Theme.of(context).colorScheme.surface,
        elevation: 2,
        shape: const CircleBorder(),
        child: IconButton(onPressed: onTap, icon: Icon(icon)),
      );
}
