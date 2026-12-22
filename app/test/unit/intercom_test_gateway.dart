import 'package:omi/services/auth_service.dart';
import 'package:omi/services/auth/auth_token_result.dart';

class IntercomTestGateway implements AuthTokenGateway {
  AuthUserSnapshot? user;

  void signIn(AuthService auth, String uid) {
    user = uid.isEmpty ? null : AuthUserSnapshot(uid: uid, email: '$uid@example.com', displayName: uid);
    auth.handleAuthUserChanged(user?.uid);
  }

  @override
  AuthUserSnapshot? get currentUser => user;
  @override
  Future<RefreshedAuthToken?> forceRefresh() async => null;
  @override
  Future<void> signOut() async => user = null;
}
