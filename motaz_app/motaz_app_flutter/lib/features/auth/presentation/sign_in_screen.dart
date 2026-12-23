import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/auth_provider.dart';
import '../../../core/auth/auth_state.dart';
import '../../../core/server/server_client_provider.dart';

class SignInScreen extends ConsumerStatefulWidget {
  const SignInScreen({super.key, this.syncEmail});

  final String? syncEmail;

  @override
  ConsumerState<SignInScreen> createState() => _SignInScreenState();
}

class _SignInScreenState extends ConsumerState<SignInScreen> {
  final _formKey = GlobalKey<FormState>();
  late final _emailController = TextEditingController(text: widget.syncEmail);
  final _passwordController = TextEditingController();
  bool _submitting = false;
  bool _syncFailed = false;

  @override
  void dispose() {
    _emailController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final authState = ref.watch(authStateProvider);
    final appConfig = ref.watch(appConfigProvider);
    final syncOnly = widget.syncEmail != null;

    return Scaffold(
      appBar: syncOnly ? AppBar(leading: const CloseButton()) : null,
      resizeToAvoidBottomInset: true,
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final bottomInset = MediaQuery.viewInsetsOf(context).bottom;
            return SingleChildScrollView(
              padding: EdgeInsets.fromLTRB(24, 24, 24, bottomInset + 24),
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  minHeight: constraints.maxHeight - 48,
                ),
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 460),
                    child: Card(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Form(
                          key: _formKey,
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                syncOnly
                                    ? 'تسجيل الدخول للمزامنة'
                                    : 'تسجيل الدخول',
                                style: Theme.of(
                                  context,
                                ).textTheme.headlineSmall,
                              ),
                              const SizedBox(height: 24),
                              TextFormField(
                                controller: _emailController,
                                readOnly: syncOnly,
                                keyboardType: TextInputType.emailAddress,
                                decoration: const InputDecoration(
                                  labelText: 'البريد الإلكتروني',
                                ),
                                validator: (value) {
                                  if (value == null || value.trim().isEmpty) {
                                    return 'البريد الإلكتروني مطلوب';
                                  }
                                  if (!value.contains('@')) {
                                    return 'البريد الإلكتروني غير صالح';
                                  }
                                  return null;
                                },
                              ),
                              const SizedBox(height: 16),
                              TextFormField(
                                controller: _passwordController,
                                obscureText: true,
                                decoration: const InputDecoration(
                                  labelText: 'كلمة المرور',
                                ),
                                validator: (value) {
                                  if (value == null || value.isEmpty) {
                                    return 'كلمة المرور مطلوبة';
                                  }
                                  return null;
                                },
                              ),
                              if (_syncFailed) ...[
                                const SizedBox(height: 16),
                                Text(
                                  'تعذّر تفعيل المزامنة. تحقق من الاتصال وكلمة المرور. يمكنك الرجوع ومتابعة العمل محليًا.',
                                  style: TextStyle(
                                    color: Theme.of(context).colorScheme.error,
                                  ),
                                ),
                              ] else if (authState is AuthUnauthenticated &&
                                  authState.errorMessage != null) ...[
                                const SizedBox(height: 16),
                                Text(
                                  authState.errorMessage!,
                                  style: TextStyle(
                                    color: Theme.of(context).colorScheme.error,
                                  ),
                                ),
                              ],
                              const SizedBox(height: 12),
                              SelectableText(
                                'الخادم الحالي: ${appConfig.effectiveApiUrl}',
                                textAlign: TextAlign.center,
                                style: Theme.of(context).textTheme.bodySmall,
                              ),
                              const SizedBox(height: 24),
                              SizedBox(
                                width: double.infinity,
                                child: ElevatedButton(
                                  onPressed: _submitting ? null : _submit,
                                  child: Text(
                                    _submitting
                                        ? 'جاري التحقق...'
                                        : 'تسجيل الدخول',
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Future<void> _submit() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() {
      _submitting = true;
      _syncFailed = false;
    });
    final syncOnly = widget.syncEmail != null;
    final success = await ref
        .read(authControllerProvider)
        .signIn(
          _emailController.text.trim(),
          _passwordController.text,
          syncOnly: syncOnly,
        );
    if (!mounted) return;
    if (syncOnly && success) {
      Navigator.of(context).pop();
      return;
    }
    setState(() {
      _syncFailed = syncOnly && !success;
      _submitting = false;
    });
  }
}
