import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../models/message_models.dart';
import '../services/location_service.dart';
import 'map_widgets.dart';

/// Location bubble content: map thumbnail, label, coordinates and actions.
final class LocationMessageCard extends StatelessWidget {
  const LocationMessageCard({required this.location, super.key});

  final LocationPayload location;

  void _openFullMap(BuildContext context) {
    Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (BuildContext context) => LocationMapScreen(location: location),
      ),
    );
  }

  Future<void> _openAmap(BuildContext context) async {
    final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
    try {
      final bool opened = await launchUrl(
        location.amapUri,
        mode: LaunchMode.externalApplication,
      );
      if (!opened) {
        messenger.showSnackBar(const SnackBar(content: Text('无法打开地图')));
      }
    } on Object {
      messenger.showSnackBar(const SnackBar(content: Text('无法打开地图')));
    }
  }

  Future<void> _copy(BuildContext context) async {
    final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
    await Clipboard.setData(ClipboardData(text: location.coordinatesLabel));
    messenger.showSnackBar(const SnackBar(content: Text('坐标已复制')));
  }

  @override
  Widget build(BuildContext context) {
    final TextTheme text = Theme.of(context).textTheme;
    final double? accuracy = location.accuracyMeters;
    return SizedBox(
      width: 260,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Text(
            location.label ?? '共享的位置',
            style: text.titleSmall,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: 2),
          Text(
            '${location.coordinatesLabel}${accuracy == null ? '' : ' · ±${accuracy.round()} 米'}',
            style: text.bodySmall,
          ),
          const SizedBox(height: 8),
          MiniMap(
            latitude: location.latitude,
            longitude: location.longitude,
            height: 130,
            onTap: () => _openFullMap(context),
          ),
          const SizedBox(height: 4),
          Row(
            children: <Widget>[
              TextButton.icon(
                onPressed: () => _openFullMap(context),
                icon: const Icon(Icons.map_outlined, size: 18),
                label: const Text('查看地图'),
              ),
              TextButton.icon(
                onPressed: () => _openAmap(context),
                icon: const Icon(Icons.navigation_outlined, size: 18),
                label: const Text('高德'),
              ),
              const Spacer(),
              IconButton(
                tooltip: '复制坐标',
                visualDensity: VisualDensity.compact,
                onPressed: () => _copy(context),
                icon: const Icon(Icons.copy, size: 18),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Confirms the position (with a map preview) and lets the user add a label.
/// Returns the label ('' for none), or null when cancelled.
Future<String?> confirmLocationToSend(
  BuildContext context,
  CurrentLocation position,
) =>
    showDialog<String>(
      context: context,
      builder: (BuildContext context) => _SendLocationDialog(position: position),
    );

final class _SendLocationDialog extends StatefulWidget {
  const _SendLocationDialog({required this.position});

  final CurrentLocation position;

  @override
  State<_SendLocationDialog> createState() => _SendLocationDialogState();
}

final class _SendLocationDialogState extends State<_SendLocationDialog> {
  final TextEditingController _label = TextEditingController();

  @override
  void dispose() {
    _label.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final LocationPayload preview = LocationPayload(
      latitude: widget.position.latitude,
      longitude: widget.position.longitude,
      accuracyMeters: widget.position.accuracyMeters,
      sentAt: DateTime.now(),
    );
    return AlertDialog(
      title: const Text('发送当前位置'),
      content: SizedBox(
        width: 360,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              MiniMap(
                latitude: preview.latitude,
                longitude: preview.longitude,
                height: 180,
              ),
              const SizedBox(height: 8),
              Text(
                '${preview.coordinatesLabel}'
                '${preview.accuracyMeters == null ? '' : ' · 精度约 ${preview.accuracyMeters!.round()} 米'}',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _label,
                autofocus: true,
                maxLength: LocationPayload.maxLabelLength,
                decoration: const InputDecoration(
                  labelText: '位置说明（可选）',
                  hintText: '例如：公司楼下咖啡店',
                ),
              ),
              Text(
                '位置在本机加密后发送，服务器看不到坐标。',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          ),
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, _label.text.trim()),
          child: const Text('发送'),
        ),
      ],
    );
  }
}
