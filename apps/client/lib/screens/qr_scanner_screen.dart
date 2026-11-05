import 'dart:async';

import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../services/friend_invite_qr.dart';

final class QrScannerScreen extends StatefulWidget {
  const QrScannerScreen({super.key});

  @override
  State<QrScannerScreen> createState() => _QrScannerScreenState();
}

final class _QrScannerScreenState extends State<QrScannerScreen> {
  bool _handling = false;
  String? _error;

  Future<void> _onDetect(BarcodeCapture capture) async {
    if (_handling) {
      return;
    }
    final String? raw = capture.barcodes
        .map((Barcode barcode) => barcode.rawValue)
        .whereType<String>()
        .firstOrNull;
    if (raw == null) {
      return;
    }
    _handling = true;
    try {
      final String token = FriendInviteQrParser.parseToken(raw);
      if (mounted) {
        Navigator.of(context).pop(token);
      }
    } on FormatException catch (exception) {
      if (mounted) {
        setState(() => _error = exception.message.toString());
      }
      await Future<void>.delayed(const Duration(milliseconds: 1200));
      _handling = false;
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('扫描好友二维码')),
        body: Stack(
          fit: StackFit.expand,
          children: <Widget>[
            MobileScanner(onDetect: _onDetect),
            IgnorePointer(
              child: Center(
                child: Container(
                  width: 250,
                  height: 250,
                  decoration: BoxDecoration(
                    border: Border.all(
                      color: Theme.of(context).colorScheme.primary,
                      width: 3,
                    ),
                    borderRadius: BorderRadius.circular(20),
                  ),
                ),
              ),
            ),
            Positioned(
              left: 20,
              right: 20,
              bottom: 28,
              child: Card(
                color: Theme.of(context).colorScheme.surface.withValues(
                      alpha: 0.92,
                    ),
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Text(
                    _error ??
                        '将好友的短期邀请二维码放入框内。网页扫码需要 localhost 或 HTTPS。',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: _error == null
                          ? null
                          : Theme.of(context).colorScheme.error,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      );
}

extension _FirstOrNull<T> on Iterable<T> {
  T? get firstOrNull {
    final Iterator<T> iterator = this.iterator;
    return iterator.moveNext() ? iterator.current : null;
  }
}
