import 'package:flutter/material.dart';

import '../../fluent_icons.dart';
import '../models/brush.dart';

IconData iconForTool(EditorTool tool) {
  return switch (tool) {
    EditorTool.pencil => FluentIcons.edit_24_regular,
    EditorTool.ink => FluentIcons.pen_24_regular,
    EditorTool.marker => FluentIcons.paint_brush_24_regular,
    EditorTool.highlighter => FluentIcons.highlight_24_regular,
    EditorTool.airbrush => FluentIcons.sparkle_24_regular,
    EditorTool.pixel => FluentIcons.square_24_regular,
    EditorTool.eraser => FluentIcons.eraser_24_regular,
    EditorTool.eyedropper => FluentIcons.eyedropper_24_regular,
  };
}
