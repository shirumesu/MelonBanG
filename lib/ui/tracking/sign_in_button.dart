import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../features/tracking/tracking_controller.dart';

/// Signs in to Bangumi beside a line saying what that brings. While the
/// browser waits for the user it cancels that instead: closing the browser
/// page tells the app nothing.
class SignInButton extends StatelessWidget {
  const SignInButton({
    super.key,
    required this.account,
    required this.onSignIn,
  });
  final TrackingController account;
  final VoidCallback onSignIn;

  @override
  Widget build(BuildContext context) => TextButton(
    onPressed: account.signingIn
        ? () => unawaited(account.cancelSignIn())
        : account.accountBusy
        ? null
        : onSignIn,
    child: Text(account.signingIn ? '取消登录' : '登录 Bangumi'),
  );
}
