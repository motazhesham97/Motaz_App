import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

final clientDialerProvider = Provider<ClientDialer>((ref) => ClientDialer());

class ClientDialer {
  Future<bool> open(String phone) async {
    if (!Platform.isAndroid) {
      return false;
    }
    return await const MethodChannel(
          'fastika/notifications',
        ).invokeMethod<bool>('dial', {'phone': phone}) ??
        false;
  }
}
