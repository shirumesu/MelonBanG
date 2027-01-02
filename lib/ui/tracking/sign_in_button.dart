import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../features/tracking/tracking_controller.dart';

/// Cancels while the browser waits for the user: closing the browser page tells
/// the app nothing.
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
