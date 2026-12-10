import 'package:flutter/material.dart';

import '../strings.dart';

const int kMaxProjectNameLength = 60;

/// Asks for a new project name; returns it trimmed, or null when cancelled.
Future<String?> showRenameProjectDialog(BuildContext context, String name) {
  return showDialog<String>(
    context: context,
    builder: (_) => _RenameProjectDialog(name: name),
  );
}

class _RenameProjectDialog extends StatefulWidget {
  const _RenameProjectDialog({required this.name});

  final String name;

  @override
  State<_RenameProjectDialog> createState() => _RenameProjectDialogState();
}

class _RenameProjectDialogState extends State<_RenameProjectDialog> {
  late final TextEditingController _text = TextEditingController.fromValue(
    TextEditingValue(
      text: widget.name,
      selection: TextSelection(baseOffset: 0, extentOffset: widget.name.length),
    ),
  );

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _submit() {
    final value = _text.text.trim();
    if (value.isNotEmpty) Navigator.pop(context, value);
  }

  @override
  Widget build(BuildContext context) {
    final s = AppStrings.of(context);
    return AlertDialog(
      title: Text(s.renameProject),
      content: TextField(
        controller: _text,
        autofocus: true,
        maxLength: kMaxProjectNameLength,
        decoration: InputDecoration(labelText: s.projectName),
        // Keeps the dialog and the focus when the name is empty.
        onEditingComplete: _submit,
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(s.cancel),
        ),
        ValueListenableBuilder(
          valueListenable: _text,
          builder: (context, value, _) => FilledButton(
            onPressed: value.text.trim().isEmpty ? null : _submit,
            child: Text(s.apply),
          ),
        ),
      ],
    );
  }
}
