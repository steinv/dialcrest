import 'package:flutter/material.dart';

import '../services/accounts_service.dart';

/// Blocks [child] while accounts are being signed out, which can take a while
/// on a bad connection, and calls [onSignedOut] once none is left — wherever
/// in the app the sign-out was started.
class SignOutGate extends StatefulWidget {
  const SignOutGate({super.key, required this.accounts, required this.onSignedOut, required this.child});

  final AccountsService accounts;
  final VoidCallback onSignedOut;
  final Widget child;

  @override
  State<SignOutGate> createState() => _SignOutGateState();
}

class _SignOutGateState extends State<SignOutGate> {
  late bool _signingOut = widget.accounts.signingOut;

  @override
  void initState() {
    super.initState();
    widget.accounts.addListener(_onChanged);
  }

  @override
  void dispose() {
    widget.accounts.removeListener(_onChanged);
    super.dispose();
  }

  void _onChanged() {
    final signingOut = widget.accounts.signingOut;
    if (signingOut == _signingOut) return;
    setState(() => _signingOut = signingOut);
    if (!signingOut && widget.accounts.services.isEmpty) widget.onSignedOut();
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_signingOut,
      child: Stack(
        children: [
          widget.child,
          if (_signingOut) ...const [
            ModalBarrier(dismissible: false, color: Colors.black54),
            Center(child: CircularProgressIndicator()),
          ],
        ],
      ),
    );
  }
}
