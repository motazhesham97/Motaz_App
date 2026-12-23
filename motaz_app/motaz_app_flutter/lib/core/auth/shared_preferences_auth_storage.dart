import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:serverpod_auth_core_client/serverpod_auth_core_client.dart';
import 'package:shared_preferences/shared_preferences.dart';

class SharedPreferencesAuthStorage implements KeyValueStorage {
  SharedPreferencesAuthStorage(this._prefs, {FlutterSecureStorage? vault})
    : _vault =
          vault ??
          (Platform.isAndroid
              ? const FlutterSecureStorage(
                  aOptions: AndroidOptions(resetOnError: false),
                )
              : null);

  final SharedPreferences _prefs;
  final FlutterSecureStorage? _vault;

  @override
  Future<String?> get(String key) async {
    await _prefs.reload();
    final legacy = _prefs.getString(key);
    final vault = _vault;
    if (vault == null) return legacy;
    // Both engines enter here under the session storage lease. Never restore
    // an older plaintext token over a credential already in secure storage.
    final current = await vault.read(key: key);
    if (legacy == null) return current;
    if (current == null) {
      await vault.write(key: key, value: legacy);
      if (await vault.read(key: key) != legacy) {
        throw StateError('Could not migrate saved credentials');
      }
    }
    await _removeLegacy(key);
    return current ?? legacy;
  }

  @override
  Future<void> set(String key, String? value) async {
    final vault = _vault;
    if (vault != null) {
      await _removeLegacy(key);
      if (value == null) {
        await vault.delete(key: key);
      } else {
        await vault.write(key: key, value: value);
      }
      return;
    }
    final saved = value == null
        ? await _prefs.remove(key)
        : await _prefs.setString(key, value);
    if (!saved) {
      throw StateError('Could not persist the authentication session');
    }
  }

  Future<void> _removeLegacy(String key) async {
    if (_prefs.containsKey(key) && !await _prefs.remove(key)) {
      throw StateError('Could not remove legacy credentials');
    }
  }
}
