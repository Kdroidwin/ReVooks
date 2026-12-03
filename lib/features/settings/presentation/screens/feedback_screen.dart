import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mekuru/l10n/l10n.dart';
import 'package:share_plus/share_plus.dart';

/// Feedback stays on-device until the user chooses a share target.
///
/// Pops with `true` on success, `false` on failure, or `null` on cancel.
class FeedbackScreen extends StatefulWidget {
  const FeedbackScreen({super.key});

  @override
  State<FeedbackScreen> createState() => _FeedbackScreenState();
}

class _FeedbackScreenState extends State<FeedbackScreen> {
  final _formKey = GlobalKey<FormState>();
  final _nameController = TextEditingController();
  final _emailController = TextEditingController();
  final _messageController = TextEditingController();
  bool _isSubmitting = false;

  @override
  void dispose() {
    _nameController.dispose();
    _emailController.dispose();
    _messageController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (!_formKey.currentState!.validate()) return;

    setState(() => _isSubmitting = true);

    try {
      final message = [
        if (_nameController.text.trim().isNotEmpty)
          'Name: ' + _nameController.text.trim(),
        if (_emailController.text.trim().isNotEmpty)
          'Email: ' + _emailController.text.trim(),
        '',
        _messageController.text.trim(),
      ].join('\n');
      final result = await SharePlus.instance.share(
        ShareParams(text: message, title: context.l10n.feedbackTitle),
      );
      if (!mounted) return;
      Navigator.pop(
        context,
        switch (result.status) {
          ShareResultStatus.success => true,
          ShareResultStatus.dismissed => null,
          ShareResultStatus.unavailable => false,
        },
      );
    } catch (_) {
      if (mounted) Navigator.pop(context, false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;

    return Scaffold(
      appBar: AppBar(title: Text(l10n.feedbackTitle)),
      body: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          children: [
            Expanded(
              child: SingleChildScrollView(
                child: Form(
                  key: _formKey,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        l10n.feedbackNameLabel,
                        style: theme.textTheme.labelMedium,
                      ),
                      const SizedBox(height: 4),
                      TextFormField(
                        controller: _nameController,
                        decoration: InputDecoration(
                          border: const OutlineInputBorder(),
                          hintText: l10n.feedbackNameHint,
                        ),
                        keyboardType: TextInputType.text,
                      ),
                      const SizedBox(height: 16),
                      Text(
                        l10n.feedbackEmailLabel,
                        style: theme.textTheme.labelMedium,
                      ),
                      const SizedBox(height: 4),
                      TextFormField(
                        controller: _emailController,
                        decoration: InputDecoration(
                          border: const OutlineInputBorder(),
                          hintText: l10n.feedbackEmailHint,
                        ),
                        keyboardType: TextInputType.emailAddress,
                      ),
                      const SizedBox(height: 16),
                      Row(
                        children: [
                          Text(
                            l10n.feedbackMessageLabel,
                            style: theme.textTheme.labelMedium,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            l10n.feedbackRequired,
                            style: theme.textTheme.labelMedium,
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      TextFormField(
                        controller: _messageController,
                        minLines: 5,
                        maxLines: null,
                        decoration: InputDecoration(
                          border: const OutlineInputBorder(),
                          hintText: l10n.feedbackMessageHint,
                        ),
                        keyboardType: TextInputType.multiline,
                        validator: (value) {
                          if (value == null || value.trim().isEmpty) {
                            return l10n.feedbackMessageRequiredError;
                          }
                          return null;
                        },
                        autovalidateMode: AutovalidateMode.onUserInteraction,
                        inputFormatters: [
                          LengthLimitingTextInputFormatter(4096),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: FilledButton(
                onPressed: _isSubmitting ? null : _submit,
                child: _isSubmitting
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : Text(l10n.commonSubmit),
              ),
            ),
            SizedBox(
              width: double.infinity,
              child: TextButton(
                onPressed: _isSubmitting
                    ? null
                    : () => Navigator.pop(context, null),
                child: Text(l10n.commonCancel),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
