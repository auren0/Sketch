import 'package:flutter/widgets.dart';

// The names intentionally mirror the Fluent icon names.
// ignore_for_file: constant_identifier_names

/// Only the Fluent icon glyphs used by Sketch.
///
/// The original `fluentui_system_icons` package exposes thousands of icons,
/// which prevents the icon tree-shaker from dropping unused glyphs. Keeping a
/// small local list makes the released icon font dramatically smaller.
abstract final class FluentIcons {
  static const _fontFamily = 'FluentSystemIcons-Regular';
  static const _filledFamily = 'FluentSystemIcons-Filled';

  static const IconData weather_sunny_24_regular = IconData(
    63650,
    fontFamily: _fontFamily,
  );
  static const IconData weather_moon_24_regular = IconData(
    63614,
    fontFamily: _fontFamily,
  );
  static const IconData dark_theme_24_regular = IconData(
    62268,
    fontFamily: _fontFamily,
  );
  static const IconData text_font_24_regular = IconData(
    63461,
    fontFamily: _fontFamily,
  );
  static const IconData text_font_info_24_regular = IconData(
    60687,
    fontFamily: _fontFamily,
  );
  static const IconData text_bold_24_regular = IconData(
    63397,
    fontFamily: _fontFamily,
  );
  static const IconData text_italic_24_regular = IconData(
    63477,
    fontFamily: _fontFamily,
  );
  static const IconData local_language_24_regular = IconData(
    62708,
    fontFamily: _fontFamily,
  );
  static const IconData settings_24_regular = IconData(
    63146,
    fontFamily: _fontFamily,
  );
  static const IconData eye_24_regular = IconData(
    58867,
    fontFamily: _fontFamily,
  );
  static const IconData pen_24_regular = IconData(
    59608,
    fontFamily: _fontFamily,
  );
  static const IconData edit_24_regular = IconData(
    62430,
    fontFamily: _fontFamily,
  );
  static const IconData highlight_24_regular = IconData(
    62589,
    fontFamily: _fontFamily,
  );
  static const IconData eraser_24_regular = IconData(
    58853,
    fontFamily: _fontFamily,
  );
  static const IconData draw_image_24_regular = IconData(
    58740,
    fontFamily: _fontFamily,
  );
  static const IconData folder_24_regular = IconData(
    62489,
    fontFamily: _fontFamily,
  );
  static const IconData folder_add_24_regular = IconData(
    62493,
    fontFamily: _fontFamily,
  );
  static const IconData folder_arrow_right_24_regular = IconData(
    58957,
    fontFamily: _fontFamily,
  );
  static const IconData folder_arrow_up_24_regular = IconData(
    58962,
    fontFamily: _fontFamily,
  );
  static const IconData group_24_regular = IconData(
    62566,
    fontFamily: _fontFamily,
  );
  static const IconData group_dismiss_24_regular = IconData(
    59081,
    fontFamily: _fontFamily,
  );
  static const IconData transparency_square_24_regular = IconData(
    984608,
    fontFamily: _fontFamily,
  );
  static const IconData arrow_down_left_24_regular = IconData(
    61771,
    fontFamily: _fontFamily,
  );
  static const IconData folder_open_24_regular = IconData(
    62511,
    fontFamily: _fontFamily,
  );
  static const IconData add_24_regular = IconData(
    61706,
    fontFamily: _fontFamily,
  );
  static const IconData color_24_regular = IconData(
    62198,
    fontFamily: _fontFamily,
  );
  static const IconData more_vertical_24_regular = IconData(
    62807,
    fontFamily: _fontFamily,
  );
  static const IconData arrow_left_24_regular = IconData(
    61788,
    fontFamily: _fontFamily,
    matchTextDirection: true,
  );
  static const IconData arrow_export_24_regular = IconData(
    983681,
    fontFamily: _fontFamily,
  );
  static const IconData arrow_undo_24_regular = IconData(
    61850,
    fontFamily: _fontFamily,
  );
  static const IconData arrow_redo_24_regular = IconData(
    61807,
    fontFamily: _fontFamily,
  );
  static const IconData more_horizontal_24_regular = IconData(
    59429,
    fontFamily: _fontFamily,
  );
  static const IconData hand_draw_24_regular = IconData(
    59096,
    fontFamily: _fontFamily,
  );
  static const IconData broom_24_regular = IconData(
    61954,
    fontFamily: _fontFamily,
  );
  static const IconData delete_24_regular = IconData(
    62285,
    fontFamily: _fontFamily,
  );
  static const IconData layer_24_regular = IconData(
    62668,
    fontFamily: _fontFamily,
  );
  static const IconData zoom_in_24_regular = IconData(
    63685,
    fontFamily: _fontFamily,
  );
  static const IconData zoom_out_24_regular = IconData(
    63687,
    fontFamily: _fontFamily,
  );
  static const IconData zoom_fit_24_regular = IconData(
    61069,
    fontFamily: _fontFamily,
  );
  static const IconData eye_off_24_regular = IconData(
    58870,
    fontFamily: _fontFamily,
  );
  static const IconData lock_closed_24_regular = IconData(
    59280,
    fontFamily: _fontFamily,
  );
  static const IconData lock_open_24_regular = IconData(
    59286,
    fontFamily: _fontFamily,
  );
  static const IconData merge_24_regular = IconData(
    62782,
    fontFamily: _fontFamily,
  );
  static const IconData save_24_regular = IconData(
    63104,
    fontFamily: _fontFamily,
  );
  static const IconData copy_24_regular = IconData(
    62252,
    fontFamily: _fontFamily,
  );
  static const IconData image_24_regular = IconData(
    62601,
    fontFamily: _fontFamily,
  );
  static const IconData paint_brush_24_regular = IconData(
    62867,
    fontFamily: _fontFamily,
  );
  static const IconData sparkle_24_regular = IconData(
    60212,
    fontFamily: _fontFamily,
  );
  static const IconData square_24_regular = IconData(
    60278,
    fontFamily: _fontFamily,
  );
  static const IconData grid_24_regular = IconData(
    62563,
    fontFamily: _fontFamily,
  );
  static const IconData eyedropper_24_regular = IconData(
    58878,
    fontFamily: _fontFamily,
  );
  static const IconData color_fill_24_regular = IconData(
    62202,
    fontFamily: _fontFamily,
  );
  static const IconData arrow_up_24_regular = IconData(
    61852,
    fontFamily: _fontFamily,
  );
  static const IconData arrow_down_24_regular = IconData(
    61769,
    fontFamily: _fontFamily,
  );
  static const IconData arrow_sort_24_regular = IconData(
    61835,
    fontFamily: _fontFamily,
  );
  static const IconData checkmark_24_regular = IconData(
    62101,
    fontFamily: _fontFamily,
  );
  static const IconData dismiss_24_regular = IconData(
    62314,
    fontFamily: _fontFamily,
  );
  static const IconData document_24_regular = IconData(
    62329,
    fontFamily: _fontFamily,
  );
  static const IconData warning_24_regular = IconData(
    63594,
    fontFamily: _fontFamily,
  );
  static const IconData error_circle_24_regular = IconData(
    62450,
    fontFamily: _fontFamily,
  );
  static const IconData info_24_regular = IconData(
    62628,
    fontFamily: _fontFamily,
  );
  static const IconData chevron_down_24_regular = IconData(
    62116,
    fontFamily: _fontFamily,
  );
  static const IconData chevron_up_24_regular = IconData(
    62135,
    fontFamily: _fontFamily,
  );
  static const IconData panel_right_24_regular = IconData(
    59582,
    fontFamily: _fontFamily,
  );
  static const IconData full_screen_maximize_24_regular = IconData(
    59013,
    fontFamily: _fontFamily,
  );
  static const IconData arrow_upload_24_regular = IconData(
    61861,
    fontFamily: _fontFamily,
  );
  static const IconData arrow_download_24_regular = IconData(
    61777,
    fontFamily: _fontFamily,
  );
  static const IconData grid_dots_24_regular = IconData(
    62563,
    fontFamily: _fontFamily,
  );
  static const IconData phone_desktop_24_regular = IconData(
    62950,
    fontFamily: _fontFamily,
  );
  static const IconData star_24_regular = IconData(
    63248,
    fontFamily: _fontFamily,
  );
  static const IconData text_bullet_list_add_24_regular = IconData(
    63400,
    fontFamily: _fontFamily,
  );
  static const IconData crop_24_regular = IconData(
    62257,
    fontFamily: _fontFamily,
  );
  static const IconData resize_24_regular = IconData(
    59923,
    fontFamily: _fontFamily,
  );
  static const IconData resize_image_24_regular = IconData(
    63085,
    fontFamily: _fontFamily,
  );
  static const IconData flip_horizontal_24_regular = IconData(
    58925,
    fontFamily: _fontFamily,
  );
  static const IconData flip_vertical_24_regular = IconData(
    58931,
    fontFamily: _fontFamily,
  );
  static const IconData arrow_rotate_clockwise_24_regular = IconData(
    61830,
    fontFamily: _fontFamily,
  );
  static const IconData arrow_rotate_counterclockwise_24_regular = IconData(
    61832,
    fontFamily: _fontFamily,
  );
  static const IconData arrow_sync_24_regular = IconData(
    61841,
    fontFamily: _fontFamily,
  );
  static const IconData circle_24_regular = IconData(
    62140,
    fontFamily: _fontFamily,
  );
  static const IconData pin_24_regular = IconData(
    62978,
    fontFamily: _fontFamily,
  );
  static const IconData lasso_24_regular = IconData(
    62665,
    fontFamily: _fontFamily,
  );
  static const IconData select_all_on_24_regular = IconData(
    60039,
    fontFamily: _fontFamily,
  );
  static const IconData select_all_off_24_regular = IconData(
    63126,
    fontFamily: _fontFamily,
  );
  static const IconData add_square_24_regular = IconData(
    63690,
    fontFamily: _fontFamily,
  );
  static const IconData subtract_square_24_regular = IconData(
    60378,
    fontFamily: _fontFamily,
  );
  static const IconData arrow_swap_24_regular = IconData(
    61838,
    fontFamily: _fontFamily,
  );
  static const IconData clipboard_paste_24_regular = IconData(
    62166,
    fontFamily: _fontFamily,
  );
  static const IconData collections_add_24_regular = IconData(
    62196,
    fontFamily: _fontFamily,
  );
  static const IconData cut_24_regular = IconData(
    62267,
    fontFamily: _fontFamily,
  );
  static const IconData line_horizontal_1_24_regular = IconData(
    983736,
    fontFamily: _fontFamily,
  );
  static const IconData triangle_24_regular = IconData(
    983973,
    fontFamily: _fontFamily,
  );
  static const IconData link_24_regular = IconData(
    62693,
    fontFamily: _fontFamily,
  );
  static const IconData arrow_move_24_regular = IconData(
    61801,
    fontFamily: _fontFamily,
  );
  static const IconData target_24_regular = IconData(
    63362,
    fontFamily: _fontFamily,
  );
  static const IconData shapes_24_regular = IconData(
    63150,
    fontFamily: _fontFamily,
  );
  static const IconData text_t_24_regular = IconData(
    60772,
    fontFamily: _fontFamily,
  );
  static const IconData select_object_24_regular = IconData(
    63128,
    fontFamily: _fontFamily,
  );
  static const IconData options_24_regular = IconData(
    62856,
    fontFamily: _fontFamily,
  );
  static const IconData chevron_left_24_regular = IconData(
    62123,
    fontFamily: _fontFamily,
  );
  static const IconData chevron_right_24_regular = IconData(
    62129,
    fontFamily: _fontFamily,
  );
  static const IconData compass_northwest_24_regular = IconData(
    62225,
    fontFamily: _fontFamily,
  );
  static const IconData multiselect_ltr_24_regular = IconData(
    59469,
    fontFamily: _fontFamily,
  );
  static const IconData cloud_checkmark_24_regular = IconData(
    58266,
    fontFamily: _fontFamily,
  );
  static const IconData cloud_sync_24_regular = IconData(
    58287,
    fontFamily: _fontFamily,
  );
  static const IconData cloud_off_24_regular = IconData(
    62186,
    fontFamily: _fontFamily,
  );
  static const IconData align_center_horizontal_24_regular = IconData(
    57382,
    fontFamily: _fontFamily,
  );
  static const IconData arrow_counterclockwise_24_regular = IconData(
    61760,
    fontFamily: _fontFamily,
  );
  static const IconData person_arrow_right_24_regular = IconData(
    62920,
    fontFamily: _fontFamily,
  );
  static const IconData sign_out_24_regular = IconData(
    63194,
    fontFamily: _fontFamily,
  );
  static const IconData text_align_left_24_regular = IconData(
    63392,
    fontFamily: _fontFamily,
  );
  static const IconData text_align_center_24_regular = IconData(
    63386,
    fontFamily: _fontFamily,
  );
  static const IconData text_align_right_24_regular = IconData(
    63394,
    fontFamily: _fontFamily,
  );
  static const IconData dismiss_square_24_regular = IconData(
    58565,
    fontFamily: _fontFamily,
  );
  static const IconData square_multiple_24_regular = IconData(
    63372,
    fontFamily: _fontFamily,
  );
  static const IconData fire_24_regular = IconData(
    61290,
    fontFamily: _fontFamily,
  );
  static const IconData brightness_high_24_regular = IconData(
    57848,
    fontFamily: _fontFamily,
  );
  static const IconData brightness_low_24_regular = IconData(
    57854,
    fontFamily: _fontFamily,
  );
  static const IconData layer_diagonal_24_regular = IconData(
    984266,
    fontFamily: _fontFamily,
  );
  static const IconData lightbulb_24_regular = IconData(
    62679,
    fontFamily: _fontFamily,
  );
  static const IconData flash_24_regular = IconData(
    58905,
    fontFamily: _fontFamily,
  );
  static const IconData subtract_circle_24_regular = IconData(
    63409,
    fontFamily: _fontFamily,
  );
  static const IconData circle_half_fill_24_regular = IconData(
    62142,
    fontFamily: _fontFamily,
  );
  static const IconData folder_zip_24_regular = IconData(
    62518,
    fontFamily: _fontFamily,
  );
  static const IconData rectangle_landscape_24_regular = IconData(
    59914,
    fontFamily: _fontFamily,
  );
  static const IconData hd_24_regular = IconData(
    59114,
    fontFamily: _fontFamily,
  );
  static const IconData star_24_filled = IconData(
    63257,
    fontFamily: _filledFamily,
  );
  static const IconData radio_button_24_filled = IconData(
    63055,
    fontFamily: _filledFamily,
  );
  static const IconData circle_24_filled = IconData(
    62140,
    fontFamily: _filledFamily,
  );
  static const IconData dismiss_square_24_filled = IconData(
    58577,
    fontFamily: _filledFamily,
  );
  static const IconData weather_moon_24_filled = IconData(
    63638,
    fontFamily: _filledFamily,
  );
  static const IconData fire_24_filled = IconData(
    61290,
    fontFamily: _filledFamily,
  );
  static const IconData brightness_high_24_filled = IconData(
    57868,
    fontFamily: _filledFamily,
  );
  static const IconData weather_sunny_24_filled = IconData(
    63674,
    fontFamily: _filledFamily,
  );
  static const IconData flash_24_filled = IconData(
    58918,
    fontFamily: _filledFamily,
  );
  static const IconData square_multiple_24_filled = IconData(
    63396,
    fontFamily: _filledFamily,
  );
  static const IconData brightness_low_24_filled = IconData(
    57874,
    fontFamily: _filledFamily,
  );
  static const IconData lightbulb_24_filled = IconData(
    62689,
    fontFamily: _filledFamily,
  );
  static const IconData subtract_circle_24_filled = IconData(
    63433,
    fontFamily: _filledFamily,
  );
  static const IconData circle_half_fill_24_filled = IconData(
    62142,
    fontFamily: _filledFamily,
  );
  static const IconData phone_24_regular = IconData(
    62945,
    fontFamily: _fontFamily,
  );
}
