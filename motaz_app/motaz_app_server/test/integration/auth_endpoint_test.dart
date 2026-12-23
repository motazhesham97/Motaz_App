import 'package:motaz_app_server/src/auth/sync_session_config.dart';
import 'package:serverpod_auth_core_server/serverpod_auth_core_server.dart';
import 'package:serverpod_auth_idp_server/providers/email.dart';
import 'package:test/test.dart';

import 'test_tools/serverpod_test_tools.dart';
import 'test_tools/local_test_config.dart';

void main() {
  withServerpod('Given Auth endpoint', (sessionBuilder, endpoints) {
    setUpAll(() {
      AuthServices.set(
        tokenManagerBuilders: syncSessionManagers(
          sessionPepper: 'test-only-session-pepper-not-for-production',
          jwt: JwtConfigFromPasswords(),
        ),
        identityProviderBuilders: [
          EmailIdpConfigFromPasswords(
            sendRegistrationVerificationCode:
                (
                  _, {
                  required String email,
                  required accountRequestId,
                  required String verificationCode,
                  required transaction,
                }) {},
            sendPasswordResetVerificationCode:
                (
                  _, {
                  required String email,
                  required passwordResetRequestId,
                  required String verificationCode,
                  required transaction,
                }) {},
          ),
        ],
      );
    });

    test(
      'when registering the first owner then account is created and login works',
      () async {
        final email = 'owner@example.com';
        final password = 'password123';

        expect(await endpoints.auth.hasOwnerAccount(sessionBuilder), isFalse);

        final registered = await endpoints.auth.registerOwner(
          sessionBuilder,
          email: email,
          password: password,
        );

        expect(registered, isTrue);
        expect(await endpoints.auth.hasOwnerAccount(sessionBuilder), isTrue);

        final authSuccess = await endpoints.emailIdp.login(
          sessionBuilder,
          email: email,
          password: password,
        );
        expect(authSuccess.authStrategy, 'session');
        expect(authSuccess.refreshToken, isNull);
        final session = sessionBuilder.build();
        final manager = AuthServices.instance.tokenManager;
        final identity = await manager.validateToken(
          session,
          authSuccess.token,
        );
        expect(identity?.userIdentifier, authSuccess.authUserId.toString());
        final id = authSuccess.serverSideSessionId;
        final row = (await ServerSideSession.db.findById(session, id))!;
        expect(row.expireAfterUnusedFor, const Duration(days: 90));
        final now = DateTime.now().toUtc();
        await ServerSideSession.db.updateRow(
          session,
          row.copyWith(
            createdAt: now.subtract(const Duration(days: 120)),
            lastUsedAt: now.subtract(const Duration(days: 89)),
          ),
        );
        final repeated = await manager.validateToken(
          session,
          authSuccess.token,
        );
        expect(repeated?.authId, identity!.authId);
        final renewed = (await ServerSideSession.db.findById(session, id))!;
        expect(
          renewed.lastUsedAt.isAfter(now.subtract(const Duration(minutes: 1))),
          isTrue,
        );
        await ServerSideSession.db.updateRow(
          session,
          renewed.copyWith(lastUsedAt: now.subtract(const Duration(days: 91))),
        );
        expect(await manager.validateToken(session, authSuccess.token), isNull);
        await ServerSideSession.db.updateRow(session, renewed);
        await manager.revokeToken(session, tokenId: identity.authId);
        expect(await manager.validateToken(session, authSuccess.token), isNull);

        final legacy = await AuthServices.getTokenManager<JwtTokenManager>()
            .issueToken(
              session,
              authUserId: authSuccess.authUserId,
              method: 'email',
            );
        final rotated = await endpoints.jwtRefresh.refreshAccessToken(
          sessionBuilder,
          refreshToken: legacy.refreshToken!,
        );
        final oldClient = await manager.validateToken(session, rotated.token);
        expect(oldClient?.userIdentifier, authSuccess.authUserId.toString());
      },
    );

    test(
      'when owner already exists then a second registration is rejected',
      () async {
        await endpoints.auth.registerOwner(
          sessionBuilder,
          email: 'owner@example.com',
          password: 'password123',
        );

        await expectLater(
          () => endpoints.auth.registerOwner(
            sessionBuilder,
            email: 'second@example.com',
            password: 'password123',
          ),
          throwsA(
            predicate(
              (error) => error.toString().contains('OWNER_ALREADY_EXISTS'),
            ),
          ),
        );
      },
    );
  }, configOverride: localTestConfig);
}
