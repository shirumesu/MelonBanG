import 'package:material_ui/material_ui.dart';

/// Signs in to Bangumi beside a line saying what that brings; [busy] while
/// the browser waits for the user.
class SignInButton extends StatelessWidget {
  const SignInButton({super.key, required this.busy, required this.onPressed});
  final bool busy;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => TextButton(
    onPressed: busy ? null : onPressed,
    child: Text(busy ? '登录中…' : '登录 Bangumi'),
  );
}
