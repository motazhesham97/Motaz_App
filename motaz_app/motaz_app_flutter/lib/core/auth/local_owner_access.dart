import 'package:serverpod_auth_core_client/serverpod_auth_core_client.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/validation.dart';

/// Device-local owner identity, independent of the rotating sync credentials.
/// An email or an imported business database alone never grants access.
class LocalOwnerAccess {
  LocalOwnerAccess(this._prefs);

  final SharedPreferences _prefs;
  static const _ownerKey = 'motaz_local_owner_id';
  static const _emailKey = 'motaz_signed_in_email';

  String? get email => _prefs.getString(_emailKey)?.trim();
  String? get ownerId => _prefs.getString(_ownerKey);
  bool get active =>
      (email?.isNotEmpty ?? false) &&
      UuidValidation.isValidUUID(fromString: ownerId ?? '');

  bool accepts(AuthSuccess session) =>
      active && session.authUserId.toString() == ownerId;

  // Run under the same storage lock in both Android engines. The first
  // engine after upgrade can be a worker about to refresh an expired JWT.
  Future<void> migrate(AuthSuccess? session) async {
    if (ownerId != null || session == null || session.token.isEmpty) return;
    if (email?.isNotEmpty ?? false) {
      await _write(_ownerKey, session.authUserId.toString());
    }
  }

  Future<void> grant(AuthSuccess session, String email) async {
    await _write(_emailKey, email);
    await _write(_ownerKey, session.authUserId.toString());
  }

  Future<void> revoke() async {
    // Distinguish explicit logout from a pre-upgrade install even if the
    // process stops before Serverpod has removed the old credential.
    await _write(_ownerKey, '');
    await _prefs.remove(_emailKey);
  }

  Future<void> _write(String key, String value) async {
    if (!await _prefs.setString(key, value)) {
      throw StateError('Could not persist local owner access');
    }
  }
}
