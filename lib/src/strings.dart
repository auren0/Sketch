import 'models/layer.dart';

import 'package:flutter/material.dart';

import 'models/brush.dart';
import 'settings.dart';

class AppStrings {
  const AppStrings(this.language);

  final AppLanguage language;

  static AppStrings of(BuildContext context) {
    return AppStrings(AppScope.maybeOf(context)?.language ?? AppLanguage.ru);
  }

  String _t(String ru, String en, String de) {
    return switch (language) {
      AppLanguage.ru => ru,
      AppLanguage.en => en,
      AppLanguage.de => de,
    };
  }

  // ---------------------------------------------------------------------------
  // General / settings
  // ---------------------------------------------------------------------------

  String get settings => _t('Настройки', 'Settings', 'Einstellungen');
  String get languageLabel => _t('Язык', 'Language', 'Sprache');
  String get theme => _t('Тема', 'Theme', 'Design');
  String get themeSystem => _t('Системная', 'System', 'System');
  String get themeLight => _t('Светлая', 'Light', 'Hell');
  String get themeDark => _t('Тёмная', 'Dark', 'Dunkel');
  String get themeOled => 'OLED';
  String get font => _t('Шрифт', 'Font', 'Schriftart');
  String get weight => _t('Начертание', 'Weight', 'Schriftstärke');
  String get weightRegular => _t('Обычное', 'Regular', 'Normal');
  String get weightBold => _t('Жирное', 'Bold', 'Fett');
  String get accent => _t('Акцентный цвет', 'Accent color', 'Akzentfarbe');
  String get accentViolet => _t('Фиолетовый', 'Violet', 'Violett');
  String get accentBlue => _t('Синий', 'Blue', 'Blau');
  String get accentTeal => _t('Бирюзовый', 'Teal', 'Türkis');
  String get accentGreen => _t('Зелёный', 'Green', 'Grün');
  String get accentOrange => _t('Оранжевый', 'Orange', 'Orange');
  String get accentPink => _t('Розовый', 'Pink', 'Rosa');
  String get preview => _t('Предпросмотр', 'Preview', 'Vorschau');
  String get previewText =>
      _t('Быстрый рисунок', 'Quick sketch', 'Schnelle Skizze');
  String get diagnostics => _t(
    'Диагностика производительности',
    'Performance diagnostics',
    'Leistungsdiagnose',
  );
  String get performanceOverlay =>
      _t('Оверлей производительности', 'Performance HUD', 'Performance-HUD');
  String get performanceOverlayDesc => _t(
    'Отображает FPS и время кадров UI / Raster',
    'Displays live FPS and UI / Raster frame latency',
    'Zeigt aktuelle FPS und UI / Raster-Frame-Latenz an',
  );
  String get cancel => _t('Отмена', 'Cancel', 'Abbrechen');
  String get create => _t('Создать', 'Create', 'Erstellen');
  String get apply => _t('Применить', 'Apply', 'Anwenden');
  String get done => _t('Готово', 'Done', 'Fertig');
  String get close => _t('Закрыть', 'Close', 'Schließen');
  String get delete => _t('Удалить', 'Delete', 'Löschen');
  String get rename => _t('Переименовать', 'Rename', 'Umbenennen');
  String get duplicate => _t('Дублировать', 'Duplicate', 'Duplizieren');
  String get clear => _t('Очистить', 'Clear', 'Leeren');
  String get more => _t('Дополнительно', 'More', 'Mehr');
  String get retry => _t('Повторить', 'Retry', 'Wiederholen');
  String get dismiss => _t('Понятно', 'Got it', 'Verstanden');
  String get unknownError =>
      _t('Неизвестная ошибка', 'Unknown error', 'Unbekannter Fehler');
  String get loading => _t('Загрузка…', 'Loading…', 'Wird geladen…');

  // ---------------------------------------------------------------------------
  // Project library
  // ---------------------------------------------------------------------------

  String get myProjects => _t('Мои проекты', 'My projects', 'Meine Projekte');
  String get projectsSubtitle => _t(
    'Рисунки сохраняются на этом устройстве',
    'Drawings are saved on this device',
    'Zeichnungen werden auf diesem Gerät gespeichert',
  );
  String get newProject => _t('Новый проект', 'New project', 'Neues Projekt');
  String get newDrawing => _t('Новый рисунок', 'New drawing', 'Neue Zeichnung');
  String get importedProject =>
      _t('Импортированный проект', 'Imported project', 'Importiertes Projekt');
  String get importProject =>
      _t('Импортировать проект', 'Import project', 'Projekt importieren');
  String get emptyTitle =>
      _t('Пока пусто', 'Nothing here yet', 'Noch nichts vorhanden');
  String get emptyBody => _t(
    'Нажмите «Новый проект», чтобы начать рисовать,\n'
        'или импортируйте готовый файл.',
    'Tap “New project” to start drawing,\n'
        'or import an existing file.',
    'Tippen Sie auf „Neues Projekt“, um mit dem Zeichnen zu beginnen,\n'
        'oder importieren Sie eine vorhandene Datei.',
  );
  String modified(String date) =>
      _t('Изменён $date', 'Modified $date', 'Geändert $date');
  String get export => _t('Экспортировать', 'Export', 'Exportieren');
  String get exportProject =>
      _t('Экспортировать проект', 'Export project', 'Projekt exportieren');
  String get exportProjectFile => _t(
    'Файл проекта (.sketch)',
    'Project file (.sketch)',
    'Projektdatei (.sketch)',
  );
  String get nameLabel => _t('Название', 'Name', 'Name');
  String get projectImported =>
      _t('Проект импортирован', 'Project imported', 'Projekt importiert');
  String get importFailed => _t(
    'Не удалось открыть файл проекта. Нужен файл .sketch или архив проектов.',
    'Could not open the project file. Choose a .sketch file or a project archive.',
    'Projektdatei konnte nicht geöffnet werden. Wählen Sie eine .sketch-Datei oder ein Projektarchiv.',
  );
  String get importTooLarge => _t(
    'Файл слишком большой для импорта',
    'This file is too large to import',
    'Diese Datei ist zu groß zum Importieren',
  );
  String get projectFileTooNew => _t(
    'Файл создан более новой версией Sketch',
    'This file was created by a newer version of Sketch',
    'Diese Datei wurde mit einer neueren Sketch-Version erstellt',
  );
  String get exportFailed => _t(
    'Не удалось экспортировать проект. Проверьте свободное место и повторите.',
    'Could not export the project. Check free space and try again.',
    'Projekt konnte nicht exportiert werden. Prüfen Sie den Speicherplatz und versuchen Sie es erneut.',
  );
  String get imageExportFailed => _t(
    'Не удалось экспортировать изображение. Проверьте свободное место и повторите.',
    'Could not export the image. Check free space and try again.',
    'Bild konnte nicht exportiert werden. Prüfen Sie den Speicherplatz und versuchen Sie es erneut.',
  );
  String get exportSaved =>
      _t('Экспорт сохранён', 'Export saved', 'Export gespeichert');
  String get exportEmpty =>
      _t('Нечего экспортировать', 'Nothing to export', 'Nichts zu exportieren');
  String get deleteProjectTitle =>
      _t('Удалить проект?', 'Delete project?', 'Projekt löschen?');
  String deleteProjectBody(String name) => _t(
    '«$name» будет удалён с устройства. Это действие нельзя отменить.',
    '“$name” will be removed from this device. This cannot be undone.',
    '„$name“ wird von diesem Gerät entfernt. Dies kann nicht rückgängig gemacht werden.',
  );
  String get allProjects => _t('Все проекты', 'All projects', 'Alle Projekte');
  String get loadProjectsFailed => _t(
    'Не удалось загрузить проекты',
    'Could not load projects',
    'Projekte konnten nicht geladen werden',
  );
  String get noSearchResults =>
      _t('Ничего не найдено', 'Nothing found', 'Nichts gefunden');

  // Batch project management
  String get selectProjects =>
      _t('Выбрать проекты', 'Select projects', 'Projekte auswählen');
  String get exitSelection =>
      _t('Выйти из выбора', 'Exit selection', 'Auswahl beenden');
  String selectedCount(int count) =>
      _t('Выбрано: $count', '$count selected', '$count ausgewählt');
  String get selectAll => _t('Выбрать все', 'Select all', 'Alle auswählen');
  String get clearSelection =>
      _t('Снять выбор', 'Clear selection', 'Auswahl aufheben');
  String deleteSelectedTitle(int count) => _t(
    'Удалить выбранные проекты ($count)?',
    'Delete selected projects ($count)?',
    'Ausgewählte Projekte löschen ($count)?',
  );
  String deleteSelectedBody(int count) => _t(
    'Будет удалено проектов: $count. Это действие нельзя отменить.',
    '$count project(s) will be permanently deleted. This cannot be undone.',
    '$count Projekt(e) werden dauerhaft gelöscht. Dies kann nicht rückgängig gemacht werden.',
  );
  String batchDeleteSummary(int deleted, int failed) {
    if (failed == 0) {
      return _t(
        'Удалено проектов: $deleted',
        'Deleted $deleted project(s)',
        '$deleted Projekt(e) gelöscht',
      );
    }
    return _t(
      'Удалено: $deleted, не удалось удалить: $failed',
      'Deleted $deleted, failed: $failed',
      'Gelöscht: $deleted, fehlgeschlagen: $failed',
    );
  }

  String get batchExportTitle => _t(
    'Экспорт выбранных проектов',
    'Export selected projects',
    'Ausgewählte Projekte exportieren',
  );
  String get exportFormatLabel => _t('Формат', 'Format', 'Format');
  String get exportDestinationFolder =>
      _t('Папка назначения', 'Destination folder', 'Zielordner');
  String get exportZipArchive => _t('ZIP-архив', 'ZIP archive', 'ZIP-Archiv');
  String batchExportProgress(int current, int total) => _t(
    'Экспорт $current из $total…',
    'Exporting $current of $total…',
    'Exportiere $current von $total…',
  );
  String batchExportSummary(
    int exported,
    int failed, {
    bool cancelled = false,
  }) {
    if (cancelled) {
      return _t(
        'Экспорт отменён (сохранено: $exported)',
        'Export cancelled ($exported saved)',
        'Export abgebrochen ($exported gespeichert)',
      );
    }
    if (failed == 0) {
      return _t(
        'Экспортировано проектов: $exported',
        'Exported $exported project(s)',
        '$exported Projekt(e) exportiert',
      );
    }
    return _t(
      'Экспортировано: $exported, с ошибками: $failed',
      'Exported $exported, failed: $failed',
      'Exportiert: $exported, fehlgeschlagen: $failed',
    );
  }

  String batchImportSummary(int imported, int failed) {
    if (failed == 0) {
      return _t(
        'Импортировано проектов: $imported',
        'Imported $imported project(s)',
        '$imported Projekt(e) importiert',
      );
    }
    return _t(
      'Импортировано: $imported, не удалось: $failed',
      'Imported $imported, failed: $failed',
      'Importiert: $imported, fehlgeschlagen: $failed',
    );
  }

  // ---------------------------------------------------------------------------
  // New project
  // ---------------------------------------------------------------------------

  String get canvasSize => _t('Размер холста', 'Canvas size', 'Leinwandgröße');
  String get width => _t('Ширина', 'Width', 'Breite');
  String get height => _t('Высота', 'Height', 'Höhe');
  String get orientation => _t('Ориентация', 'Orientation', 'Ausrichtung');
  String get landscape => _t('Альбомная', 'Landscape', 'Querformat');
  String get portrait => _t('Книжная', 'Portrait', 'Hochformat');
  String get swapOrientation =>
      _t('Поменять ориентацию', 'Swap orientation', 'Ausrichtung tauschen');
  String get background => _t('Фон', 'Background', 'Hintergrund');
  String get solidBackground => _t('Непрозрачный', 'Solid', 'Deckend');
  String get transparentBackground =>
      _t('Прозрачный', 'Transparent', 'Transparent');
  String get backgroundColor =>
      _t('Цвет фона', 'Background color', 'Hintergrundfarbe');
  String get presetSquare => _t('Квадрат', 'Square', 'Quadrat');
  String get presetLandscape => _t('Пейзаж', 'Landscape', 'Querformat');
  String get presetPortrait => _t('Портрет', 'Portrait', 'Porträt');
  String get presetHd => 'HD 1920×1080';
  String get presetCustom => _t('Другой', 'Custom', 'Benutzerdefiniert');
  String get invalidDimensions => _t(
    'Введите размеры от 64 до 4096 px',
    'Enter dimensions from 64 to 4096 px',
    'Geben Sie 64 bis 4096 px ein',
  );
  String get projectNameRequired => _t(
    'Введите название проекта',
    'Enter a project name',
    'Geben Sie einen Projektnamen ein',
  );
  String pixels(int width, int height) => '$width × $height px';
  String get createProject =>
      _t('Создать проект', 'Create project', 'Projekt erstellen');

  // ---------------------------------------------------------------------------
  // Editor tools and brushes
  // ---------------------------------------------------------------------------

  String get undo => _t('Отменить', 'Undo', 'Rückgängig');
  String get redo => _t('Вернуть', 'Redo', 'Wiederholen');
  String get editorMore => _t('Ещё', 'More', 'Mehr');
  String get fingerDrawing =>
      _t('Пальцы рисуют', 'Finger drawing', 'Finger zeichnen');
  String get onlyStylus => _t('Только стилус', 'Stylus only', 'Nur Stift');
  String get clearCanvas =>
      _t('Очистить холст', 'Clear canvas', 'Leinwand leeren');
  String get clearCanvasTitle =>
      _t('Очистить холст?', 'Clear canvas?', 'Leinwand leeren?');
  String get clearCanvasBody => _t(
    'Незаблокированные слои будут очищены. Это действие можно отменить.',
    'Unlocked layers will be cleared. You can undo this action.',
    'Entsperrte Ebenen werden geleert. Dies kann rückgängig gemacht werden.',
  );
  String get color => _t('Цвет', 'Color', 'Farbe');
  String thickness(int size) =>
      _t('Толщина $size', 'Size $size', 'Größe $size');

  String toolLabel(EditorTool tool) {
    return switch (tool) {
      EditorTool.pencil => _t('Карандаш', 'Pencil', 'Bleistift'),
      EditorTool.ink => _t('Ручка', 'Ink pen', 'Tintenstift'),
      EditorTool.marker => _t('Маркер', 'Marker', 'Marker'),
      EditorTool.highlighter => _t('Хайлайтер', 'Highlighter', 'Textmarker'),
      EditorTool.airbrush => _t('Аэрограф', 'Airbrush', 'Airbrush'),
      EditorTool.pixel => _t('Пиксель', 'Pixel', 'Pixel'),
      EditorTool.eraser => _t('Ластик', 'Eraser', 'Radierer'),
      EditorTool.eyedropper => _t('Пипетка', 'Eyedropper', 'Pipette'),
    };
  }

  String get brush => _t('Кисть', 'Brush', 'Pinsel');
  String get brushSettings =>
      _t('Настройки кисти', 'Brush settings', 'Pinsel-Einstellungen');
  String get size => _t('Размер', 'Size', 'Größe');
  String get opacity => _t('Непрозрачность', 'Opacity', 'Deckkraft');
  String get hardness => _t('Жёсткость', 'Hardness', 'Härte');
  String get smoothing => _t('Сглаживание', 'Smoothing', 'Glättung');
  String get stabilization =>
      _t('Стабилизация', 'Stabilization', 'Stabilisierung');
  String get selectTool => _t('Выделение', 'Selection', 'Auswahl');
  String get selectRect => _t('Прямоугольник', 'Rectangle', 'Rechteck');
  String get selectLasso => _t('Лассо', 'Lasso', 'Lasso');
  String get selectReplace =>
      _t('Новое выделение', 'New selection', 'Neue Auswahl');
  String get selectAdd =>
      _t('Добавить к выделению', 'Add to selection', 'Zur Auswahl hinzufügen');
  String get selectSubtract => _t(
    'Вычесть из выделения',
    'Subtract from selection',
    'Von Auswahl abziehen',
  );
  String get selectAllLayers => _t('Все слои', 'All layers', 'Alle Ebenen');
  String get invertSelection =>
      _t('Инвертировать выделение', 'Invert selection', 'Auswahl umkehren');
  String get deselect => _t('Снять выделение', 'Deselect', 'Auswahl aufheben');
  String get applyTransform => _t('Применить', 'Apply', 'Anwenden');
  String get cancelTransform =>
      _t('Отменить изменение', 'Cancel transform', 'Änderung verwerfen');
  String get flipHorizontal =>
      _t('Отразить по горизонтали', 'Flip horizontally', 'Horizontal spiegeln');
  String get flipVertical =>
      _t('Отразить по вертикали', 'Flip vertically', 'Vertikal spiegeln');
  String get keepProportions =>
      _t('Сохранять пропорции', 'Keep proportions', 'Proportionen beibehalten');
  String get copySelection => _t('Копировать', 'Copy', 'Kopieren');
  String get cutSelection => _t('Вырезать', 'Cut', 'Ausschneiden');
  String get pasteSelection => _t('Вставить', 'Paste', 'Einfügen');
  String get duplicateSelection =>
      _t('Дублировать', 'Duplicate', 'Duplizieren');
  String get deleteSelection =>
      _t('Удалить выделенное', 'Delete selection', 'Auswahl löschen');
  String get selectionLayer => _t('Выделение', 'Selection', 'Auswahl');
  String get selectionCopyFailed => _t(
    'Не удалось скопировать: изображение недоступно',
    'Could not copy: an image is unavailable',
    'Kopieren fehlgeschlagen: ein Bild ist nicht verfügbar',
  );
  String get canvas => _t('Холст', 'Canvas', 'Leinwand');
  String get cropCanvas =>
      _t('Обрезать холст', 'Crop canvas', 'Leinwand zuschneiden');
  String get scaleImage =>
      _t('Масштабировать изображение', 'Scale image', 'Bild skalieren');
  String get rotateRight => _t(
    'Повернуть на 90° по часовой',
    'Rotate 90° clockwise',
    '90° im Uhrzeigersinn drehen',
  );
  String get rotateLeft => _t(
    'Повернуть на 90° против часовой',
    'Rotate 90° counter-clockwise',
    '90° gegen den Uhrzeigersinn drehen',
  );
  String get rotateHalf =>
      _t('Повернуть на 180°', 'Rotate 180°', 'Um 180° drehen');
  String get anchor => _t('Привязка', 'Anchor', 'Ankerpunkt');
  String get cropValues =>
      _t('Задать числами', 'Enter values', 'Werte eingeben');
  String canvasLimit(int min, int max) => _t(
    'Сторона холста: от $min до $max px',
    'Canvas sides must be $min to $max px',
    'Leinwandseiten: $min bis $max px',
  );
  String get bucketFill => _t('Заливка области', 'Bucket fill', 'Fülleimer');
  String get fillTolerance => _t('Допуск', 'Tolerance', 'Toleranz');
  String get fillGapClosing =>
      _t('Закрывать зазоры', 'Close gaps', 'Lücken schließen');
  String get fillSampleAll => _t(
    'Учитывать все слои',
    'Sample all layers',
    'Alle Ebenen berücksichtigen',
  );
  String get fillNothing =>
      _t('Здесь нечего заливать', 'Nothing to fill here', 'Nichts zu füllen');
  String get fillOutdated => _t(
    'Рисунок изменился, заливка отменена',
    'The drawing changed, fill cancelled',
    'Zeichnung geändert, Füllen abgebrochen',
  );
  String get insertImage =>
      _t('Вставить изображение', 'Insert image', 'Bild einfügen');
  String get pasteImage =>
      _t('Вставить из буфера', 'Paste image', 'Bild aus Zwischenablage');
  String get imageLayer => _t('Изображение', 'Image', 'Bild');
  String get imageDownscaled => _t(
    'Изображение уменьшено, чтобы уложиться в лимит памяти',
    'The image was downscaled to fit the memory limit',
    'Das Bild wurde wegen des Speicherlimits verkleinert',
  );
  String get imageLimitReached => _t(
    'Достигнут лимит изображений и заливок в проекте',
    'The project reached its limit for images and fills',
    'Das Projekt hat sein Limit für Bilder und Füllungen erreicht',
  );
  String get imageUnsupported => _t(
    'Не удалось открыть изображение. Поддерживаются PNG, JPEG и WebP',
    'Could not open the image. PNG, JPEG and WebP are supported',
    'Bild konnte nicht geöffnet werden. PNG, JPEG und WebP werden unterstützt',
  );
  String get imageTooLarge => _t(
    'Изображение слишком большое для этого устройства. Уменьшите его и повторите',
    'The image is too large for this device. Make it smaller and try again',
    'Das Bild ist für dieses Gerät zu groß. Verkleinern Sie es und versuchen Sie es erneut',
  );
  String get clipboardNoImage => _t(
    'В буфере обмена нет изображения',
    'There is no image on the clipboard',
    'Kein Bild in der Zwischenablage',
  );
  String get shapes => _t('Фигуры', 'Shapes', 'Formen');
  String get shapeLine => _t('Линия', 'Line', 'Linie');
  String get shapeRectangle => _t('Прямоугольник', 'Rectangle', 'Rechteck');
  String get shapeEllipse => _t('Эллипс', 'Ellipse', 'Ellipse');
  String get shapeTriangle => _t('Треугольник', 'Triangle', 'Dreieck');
  String get snapping => _t('Привязка', 'Snapping', 'Einrasten');
  String get snappingDescription => _t(
    'Выравнивание фигур, текста и выделения. Alt во время перетаскивания отключает.',
    'Aligns shapes, text and selections. Alt while dragging turns it off.',
    'Richtet Formen, Text und Auswahl aus. Alt beim Ziehen schaltet es ab.',
  );
  String get textTool => _t('Текст', 'Text', 'Text');
  String get textNew => _t('Новый текст', 'New text', 'Neuer Text');
  String get textEdit => _t('Изменить текст', 'Edit text', 'Text bearbeiten');
  String get textHint => _t('Введите текст', 'Enter text', 'Text eingeben');
  String get textFont => _t('Шрифт', 'Font', 'Schriftart');
  String get textSize => _t('Размер', 'Size', 'Größe');
  String get textBold => _t('Жирный', 'Bold', 'Fett');
  String get textItalic => _t('Курсив', 'Italic', 'Kursiv');
  String get textAlignLeft => _t('По левому краю', 'Align left', 'Linksbündig');
  String get textAlignCenter => _t('По центру', 'Center', 'Zentriert');
  String get textAlignRight =>
      _t('По правому краю', 'Align right', 'Rechtsbündig');
  String get textLineSpacing =>
      _t('Межстрочный интервал', 'Line spacing', 'Zeilenabstand');
  String get textLetterSpacing =>
      _t('Межбуквенный интервал', 'Letter spacing', 'Zeichenabstand');
  String get textTransform =>
      _t('Переместить / повернуть', 'Move / rotate', 'Bewegen / drehen');
  String get textUnsupported => _t(
    'Эти символы (например, эмодзи) не поддерживаются шрифтами и убраны.',
    'These characters (such as emoji) are not in the fonts and were removed.',
    'Diese Zeichen (z. B. Emojis) fehlen in den Schriften und wurden entfernt.',
  );
  String get textChanged => _t(
    'Рисунок изменился, текст не сохранён.',
    'The drawing changed; the text was not saved.',
    'Die Zeichnung wurde geändert; der Text wurde nicht gespeichert.',
  );
  String get symmetry => _t('Симметрия', 'Symmetry', 'Symmetrie');
  String get symmetryOff => _t('Выкл.', 'Off', 'Aus');
  String get symmetryVertical =>
      _t('Вертикальная ось', 'Vertical axis', 'Vertikale Achse');
  String get symmetryHorizontal =>
      _t('Горизонтальная ось', 'Horizontal axis', 'Horizontale Achse');
  String get symmetryQuad => _t('Обе оси', 'Both axes', 'Beide Achsen');
  String get symmetryRadial => _t('Радиальная', 'Radial', 'Radial');
  String get symmetrySegments => _t('Сегменты', 'Segments', 'Segmente');
  String get symmetryMirror =>
      _t('Отражать сегменты', 'Mirror segments', 'Segmente spiegeln');
  String get symmetryMoveAxis =>
      _t('Переместить ось', 'Move axis', 'Achse verschieben');
  String get symmetryMoveHint => _t(
    'Перетащите по холсту, чтобы переместить ось',
    'Drag on the canvas to move the axis',
    'Auf der Zeichenfläche ziehen, um die Achse zu verschieben',
  );
  String get symmetryResetCenter =>
      _t('Вернуть ось в центр', 'Reset axis to center', 'Achse zentrieren');
  String get strokeWidth =>
      _t('Толщина контура', 'Stroke width', 'Konturstärke');
  String get shapeFill => _t('Заливка', 'Fill', 'Füllung');
  String get fillColor => _t('Цвет заливки', 'Fill color', 'Füllfarbe');
  String get sameAsStroke =>
      _t('Как у контура', 'Same as outline', 'Wie die Kontur');
  String get constrainShape => _t(
    'Ровные пропорции / 45° (Shift)',
    'Equal sides / 45° (Shift)',
    'Gleiche Seiten / 45° (Umschalt)',
  );
  String get spacing => _t('Интервал', 'Spacing', 'Abstand');
  String get pressure => _t('Нажим', 'Pressure', 'Druck');
  String get pressureHint => _t(
    'Работает со стилусом; мышь и палец рисуют с полным нажимом.',
    'Works with a stylus; mouse and finger draw at full pressure.',
    'Funktioniert mit Stift; Maus und Finger zeichnen mit vollem Druck.',
  );
  String get tilt => _t('Наклон', 'Tilt', 'Neigung');
  String get tiltHint => _t(
    'Реагирует на наклон совместимого стилуса.',
    'Responds to tilt on supported styluses.',
    'Reagiert auf die Neigung unterstützter Stifte.',
  );
  String get resetBrush =>
      _t('Сбросить кисть', 'Reset brush', 'Pinsel zurücksetzen');
  String get presets => _t('Пресеты', 'Presets', 'Voreinstellungen');
  String get recent => _t('Недавние', 'Recent', 'Zuletzt verwendet');
  String get recentBrushes =>
      _t('Недавние кисти', 'Recent brushes', 'Zuletzte Pinsel');
  String get brushPreview =>
      _t('Предпросмотр кисти', 'Brush preview', 'Pinselvorschau');
  String get hardnessPixelUnavailable => _t(
    'Для пиксельной кисти жёсткость не используется.',
    'Hardness is not used by the pixel brush.',
    'Die Härte wird vom Pixelpinsel nicht verwendet.',
  );

  String presetLabel(String id, String fallback) {
    return switch (id) {
      'pencil_soft' => _t(
        'Мягкий карандаш',
        'Soft pencil',
        'Weicher Bleistift',
      ),
      'pencil_hard' => _t(
        'Твёрдый карандаш',
        'Hard pencil',
        'Harter Bleistift',
      ),
      'ink_fine' => _t('Тонкая ручка', 'Fine ink', 'Feine Tinte'),
      'ink_bold' => _t('Жирная ручка', 'Bold ink', 'Kräftige Tinte'),
      'marker_broad' => _t('Широкий маркер', 'Broad marker', 'Breiter Marker'),
      'highlighter' => _t('Хайлайтер', 'Highlighter', 'Textmarker'),
      'airbrush_soft' => _t(
        'Мягкий аэрограф',
        'Soft airbrush',
        'Weicher Airbrush',
      ),
      'pixel' => _t('Пиксельная кисть', 'Pixel brush', 'Pixelpinsel'),
      _ => fallback,
    };
  }

  // ---------------------------------------------------------------------------
  // Color picker
  // ---------------------------------------------------------------------------

  String get colorPicker => _t('Выбор цвета', 'Color picker', 'Farbauswahl');
  String get hex => 'HEX';
  String get invalidHex =>
      _t('Неверный HEX-код', 'Invalid HEX code', 'Ungültiger HEX-Code');
  String get pickFromCanvas => _t(
    'Взять цвет с холста',
    'Pick color from canvas',
    'Farbe von der Leinwand nehmen',
  );
  String get eyedropperActive => _t(
    'Нажмите на холст, чтобы взять цвет',
    'Tap the canvas to pick a color',
    'Tippen Sie auf die Leinwand, um eine Farbe zu wählen',
  );
  String get transparentPixel => _t(
    'Здесь прозрачный пиксель',
    'That pixel is transparent',
    'Dieses Pixel ist transparent',
  );
  String get recentColors =>
      _t('Недавние цвета', 'Recent colors', 'Zuletzt verwendete Farben');
  String get favoriteColors =>
      _t('Избранные цвета', 'Favorite colors', 'Favoritenfarben');
  String get addToFavorites =>
      _t('Добавить в избранное', 'Add to favorites', 'Zu Favoriten hinzufügen');
  String get removeFromFavorites => _t(
    'Удалить из избранного',
    'Remove from favorites',
    'Aus Favoriten entfernen',
  );
  String get palettes => _t('Палитры', 'Palettes', 'Paletten');
  String get newPalette => _t('Новая палитра', 'New palette', 'Neue Palette');
  String get renamePalette =>
      _t('Переименовать палитру', 'Rename palette', 'Palette umbenennen');
  String get deletePalette =>
      _t('Удалить палитру', 'Delete palette', 'Palette löschen');
  String get paletteName =>
      _t('Название палитры', 'Palette name', 'Palettenname');
  String get addColor => _t('Добавить цвет', 'Add color', 'Farbe hinzufügen');
  String get removeColor =>
      _t('Удалить цвет', 'Remove color', 'Farbe entfernen');
  String paletteTitle(String id, String fallback) {
    return switch (id) {
      'basic' => _t('Базовая', 'Basic', 'Basis'),
      'pastel' => _t('Пастель', 'Pastel', 'Pastell'),
      'sketching' => _t('Наброски', 'Sketching', 'Skizzieren'),
      _ => fallback,
    };
  }

  // ---------------------------------------------------------------------------
  // Layers
  // ---------------------------------------------------------------------------

  String get layers => _t('Слои', 'Layers', 'Ebenen');
  String get layer => _t('Слой', 'Layer', 'Ebene');
  String get activeLayer => _t('Активный слой', 'Active layer', 'Aktive Ebene');
  String layerNumber(int index) =>
      _t('Слой $index', 'Layer $index', 'Ebene $index');
  String get addLayer => _t('Добавить слой', 'Add layer', 'Ebene hinzufügen');
  String get duplicateLayer =>
      _t('Дублировать слой', 'Duplicate layer', 'Ebene duplizieren');
  String get renameLayer =>
      _t('Переименовать слой', 'Rename layer', 'Ebene umbenennen');
  String get deleteLayer => _t('Удалить слой', 'Delete layer', 'Ebene löschen');
  String get clearLayer => _t('Очистить слой', 'Clear layer', 'Ebene leeren');
  String get mergeDown =>
      _t('Объединить слой вниз', 'Merge down', 'Nach unten zusammenführen');
  String get layerOpacity =>
      _t('Непрозрачность слоя', 'Layer opacity', 'Ebenendeckkraft');
  String get showLayer => _t('Показать слой', 'Show layer', 'Ebene anzeigen');
  String get hideLayer => _t('Скрыть слой', 'Hide layer', 'Ebene ausblenden');
  String get lockLayer =>
      _t('Заблокировать слой', 'Lock layer', 'Ebene sperren');
  String get unlockLayer =>
      _t('Разблокировать слой', 'Unlock layer', 'Ebene entsperren');
  String get layerHidden => _t(
    'Активный слой скрыт',
    'The active layer is hidden',
    'Die aktive Ebene ist ausgeblendet',
  );
  String get layerLocked => _t(
    'Активный слой заблокирован',
    'The active layer is locked',
    'Die aktive Ebene ist gesperrt',
  );
  String get lastLayerCannotDelete => _t(
    'Нельзя удалить единственный слой',
    'The last layer cannot be deleted',
    'Die letzte Ebene kann nicht gelöscht werden',
  );
  String get moveLayerUp =>
      _t('Поднять слой', 'Move layer up', 'Ebene nach oben');
  String get moveLayerDown =>
      _t('Опустить слой', 'Move layer down', 'Ebene nach unten');
  String get renameLayerTitle =>
      _t('Название слоя', 'Layer name', 'Ebenenname');
  String deleteLayerTitle(String name) =>
      _t('Удалить «$name»?', 'Delete “$name”?', '„$name“ löschen?');
  String deleteLayerBody(String name) => _t(
    'Слой и его содержимое будут удалены. Действие можно отменить.',
    'The layer and its contents will be removed. You can undo this.',
    'Die Ebene und ihr Inhalt werden entfernt. Dies kann rückgängig gemacht werden.',
  );
  String clearLayerTitle(String name) =>
      _t('Очистить «$name»?', 'Clear “$name”?', '„$name“ leeren?');
  String get clearLayerBody => _t(
    'Содержимое слоя будет удалено. Действие можно отменить.',
    'The layer contents will be removed. You can undo this.',
    'Der Inhalt der Ebene wird entfernt. Dies kann rückgängig gemacht werden.',
  );
  String get mergeDownTitle =>
      _t('Объединить слои?', 'Merge layers?', 'Ebenen zusammenführen?');
  String get mergeDownBody => _t(
    'Верхний слой будет объединён с нижним. Действие можно отменить.',
    'The upper layer will be merged into the one below. You can undo this.',
    'Die obere Ebene wird mit der darunterliegenden zusammengeführt. Dies kann rückgängig gemacht werden.',
  );
  String get mergeSuccess =>
      _t('Слои объединены', 'Layers merged', 'Ebenen zusammengeführt');
  String get mergeNoLayerBelow => _t(
    'Под этим слоем нет другого слоя',
    'There is no layer below this one',
    'Unter dieser Ebene gibt es keine weitere Ebene',
  );
  String get mergeDownImageBody => _t(
    'Слои будут объединены в изображение, чтобы вид не изменился: штрихи '
        'перестанут редактироваться по отдельности. Действие можно отменить.',
    'The layers will be merged into an image so that nothing changes visually: '
        'their strokes can no longer be edited one by one. You can undo this.',
    'Die Ebenen werden zu einem Bild zusammengeführt, damit das Aussehen '
        'gleich bleibt: Einzelne Striche sind dann nicht mehr bearbeitbar. '
        'Dies kann rückgängig gemacht werden.',
  );
  String get mergeVisible =>
      _t('Объединить видимые', 'Merge visible', 'Sichtbare zusammenführen');
  String get mergeVisibleCopy => _t(
    'Объединить видимые в новый слой',
    'Merge visible into a new layer',
    'Sichtbare in neue Ebene zusammenführen',
  );
  String get mergedLayer => _t('Объединённый', 'Merged', 'Zusammengeführt');
  String get mergeNothing =>
      _t('Нечего объединять', 'Nothing to merge', 'Nichts zusammenzuführen');
  String get mergeBusy => _t(
    'Дождитесь окончания предыдущей операции',
    'Wait for the current operation to finish',
    'Warten Sie, bis der laufende Vorgang beendet ist',
  );
  String get mergeOutdated => _t(
    'Рисунок изменился, объединение отменено',
    'The drawing changed, merge cancelled',
    'Zeichnung geändert, Zusammenführen abgebrochen',
  );
  String get mergeTooLarge => _t(
    'Холст слишком большой для объединения: уменьшите его до 4096 px',
    'The canvas is too large to merge: reduce it to 4096 px',
    'Leinwand zu groß zum Zusammenführen: auf 4096 px verkleinern',
  );
  String get newGroup => _t('Новая группа', 'New group', 'Neue Gruppe');
  String get groupName => _t('Группа', 'Group', 'Gruppe');
  String get groupLayers =>
      _t('Сгруппировать', 'Group layers', 'Ebenen gruppieren');
  String layersChosen(int count) =>
      _t('Выбрано: $count', 'Selected: $count', 'Ausgewählt: $count');
  String get ungroup =>
      _t('Разгруппировать', 'Ungroup', 'Gruppierung aufheben');
  String get mergeGroup =>
      _t('Объединить группу', 'Merge group', 'Gruppe zusammenführen');
  String get mergeGroupTitle =>
      _t('Объединить группу?', 'Merge group?', 'Gruppe zusammenführen?');
  String get mergeGroupBody => _t(
    'Группа станет одним слоем. Действие можно отменить.',
    'The group becomes a single layer. You can undo this.',
    'Die Gruppe wird zu einer Ebene. Dies kann rückgängig gemacht werden.',
  );
  String get mergeGroupImageBody => _t(
    'Группа станет одним слоем с изображением, чтобы вид не изменился: штрихи '
        'перестанут редактироваться по отдельности. Действие можно отменить.',
    'The group becomes a single layer with an image so that nothing changes '
        'visually: its strokes can no longer be edited one by one. You can '
        'undo this.',
    'Die Gruppe wird zu einer Ebene mit einem Bild, damit das Aussehen gleich '
        'bleibt: Einzelne Striche sind dann nicht mehr bearbeitbar. Dies kann '
        'rückgängig gemacht werden.',
  );
  String get moveToGroup =>
      _t('Переместить в группу…', 'Move to group…', 'In Gruppe verschieben…');
  String get moveOutOfGroup =>
      _t('Вынести из группы', 'Move out of group', 'Aus Gruppe herausnehmen');
  String get expandGroup =>
      _t('Развернуть группу', 'Expand group', 'Gruppe aufklappen');
  String get collapseGroup =>
      _t('Свернуть группу', 'Collapse group', 'Gruppe zuklappen');
  String get deleteGroupBody => _t(
    'Удалить группу вместе с её слоями или только разгруппировать? Действие '
        'можно отменить.',
    'Delete the group with its layers, or only ungroup them? You can undo '
        'this.',
    'Gruppe mit ihren Ebenen löschen oder nur die Gruppierung aufheben? Dies '
        'kann rückgängig gemacht werden.',
  );
  String get deleteWithLayers =>
      _t('Удалить со слоями', 'Delete with layers', 'Mit Ebenen löschen');
  String get groupTooDeep => _t(
    'Слишком много вложенных групп',
    'Groups are nested too deeply',
    'Gruppen sind zu tief verschachtelt',
  );
  String get groupActive => _t(
    'Выбрана группа. Выберите в ней слой, чтобы рисовать',
    'A group is selected. Choose a layer to draw on',
    'Eine Gruppe ist ausgewählt. Wählen Sie eine Ebene zum Zeichnen',
  );
  String get dragLayersHint => _t(
    'Перетащите, чтобы изменить порядок. Удерживайте слой, чтобы выбрать '
        'несколько',
    'Drag to reorder. Hold a layer to select several',
    'Ziehen zum Sortieren. Ebene halten, um mehrere auszuwählen',
  );
  String get clipLayer => _t(
    'Обрезать по слою ниже',
    'Clip to the layer below',
    'Auf Ebene darunter beschneiden',
  );
  String get clipNothingBelow => _t(
    'Под этим слоем нет слоя, по которому можно обрезать',
    'There is no layer below to clip to',
    'Darunter gibt es keine Ebene zum Beschneiden',
  );
  String get mask => _t('Маска', 'Mask', 'Maske');
  String get addMask => _t('Добавить маску', 'Add mask', 'Maske hinzufügen');
  String get maskRevealAll =>
      _t('Показать всё', 'Reveal all', 'Alles einblenden');
  String get maskHideAll => _t('Скрыть всё', 'Hide all', 'Alles ausblenden');
  String get maskFromSelection =>
      _t('Из выделения', 'From selection', 'Aus Auswahl');
  String get maskNoSelection => _t(
    'Сначала выделите область инструментом выделения',
    'Select an area with the selection tool first',
    'Wählen Sie zuerst einen Bereich mit dem Auswahlwerkzeug',
  );
  String get editLayerContent =>
      _t('Рисовать на слое', 'Paint on the layer', 'Auf Ebene malen');
  String get editMask =>
      _t('Рисовать на маске', 'Paint on the mask', 'Auf Maske malen');
  String get editingMask =>
      _t('Рисование на маске', 'Painting on the mask', 'Malen auf Maske');
  String get maskHint => _t(
    'Белый показывает, чёрный скрывает',
    'White reveals, black hides',
    'Weiß zeigt, Schwarz verbirgt',
  );
  String get maskWhite => _t('Показывать', 'Reveal', 'Einblenden');
  String get maskGray =>
      _t('Наполовину', 'Half transparent', 'Halbtransparent');
  String get maskBlack => _t('Скрывать', 'Hide', 'Ausblenden');
  String get maskOverlay => _t(
    'Подсветить скрытое',
    'Highlight hidden areas',
    'Verborgenes hervorheben',
  );
  String get invertMask =>
      _t('Инвертировать маску', 'Invert mask', 'Maske umkehren');
  String get disableMask =>
      _t('Отключить маску', 'Disable mask', 'Maske deaktivieren');
  String get enableMask =>
      _t('Включить маску', 'Enable mask', 'Maske aktivieren');
  String get applyMask => _t('Применить маску', 'Apply mask', 'Maske anwenden');
  String get deleteMask => _t('Удалить маску', 'Delete mask', 'Maske löschen');
  String get maskOff => _t(
    'Маска отключена. Включите её, чтобы рисовать на ней',
    'The mask is disabled. Enable it to paint on it',
    'Die Maske ist deaktiviert. Aktivieren Sie sie, um darauf zu malen',
  );
  String get maskApplied =>
      _t('Маска применена', 'Mask applied', 'Maske angewendet');
  String get alphaLock =>
      _t('Блокировка прозрачности', 'Lock transparency', 'Transparenz sperren');
  String blendModeName(LayerBlendMode mode) => switch (mode) {
    LayerBlendMode.normal => _t('Обычный', 'Normal', 'Normal'),
    LayerBlendMode.multiply => _t('Умножение', 'Multiply', 'Multiplizieren'),
    LayerBlendMode.screen => _t('Экран', 'Screen', 'Negativ multiplizieren'),
    LayerBlendMode.overlay => _t('Перекрытие', 'Overlay', 'Ineinanderkopieren'),
    LayerBlendMode.darken => _t('Темнее', 'Darken', 'Abdunkeln'),
    LayerBlendMode.lighten => _t('Светлее', 'Lighten', 'Aufhellen'),
    LayerBlendMode.colorDodge => _t(
      'Осветление основы',
      'Color Dodge',
      'Farbig abwedeln',
    ),
    LayerBlendMode.colorBurn => _t(
      'Затемнение основы',
      'Color Burn',
      'Farbig nachbelichten',
    ),
    LayerBlendMode.softLight => _t(
      'Мягкий свет',
      'Soft Light',
      'Weiches Licht',
    ),
    LayerBlendMode.hardLight => _t(
      'Жёсткий свет',
      'Hard Light',
      'Hartes Licht',
    ),
    LayerBlendMode.difference => _t('Разница', 'Difference', 'Differenz'),
    LayerBlendMode.exclusion => _t('Исключение', 'Exclusion', 'Ausschluss'),
  };
  String get blendMode => _t('Режим наложения', 'Blend mode', 'Mischmodus');
  String get blendGroupNormal => _t('Обычные', 'Normal', 'Normal');
  String get blendGroupDarken => _t('Затемнение', 'Darken', 'Abdunkeln');
  String get blendGroupLighten => _t('Осветление', 'Lighten', 'Aufhellen');
  String get blendGroupContrast => _t('Контраст', 'Contrast', 'Kontrast');
  String get blendGroupDifference => _t('Разность', 'Difference', 'Differenz');
  String blendModeHint(LayerBlendMode mode) => switch (mode) {
    LayerBlendMode.normal => _t(
      'Слой без смешивания',
      'No blending',
      'Ohne Mischen',
    ),
    LayerBlendMode.multiply => _t(
      'Перемножает цвета, для теней',
      'Multiplies colors, for shadows',
      'Multipliziert Farben, für Schatten',
    ),
    LayerBlendMode.darken => _t(
      'Оставляет более тёмный цвет',
      'Keeps the darker color',
      'Behält die dunklere Farbe',
    ),
    LayerBlendMode.colorBurn => _t(
      'Насыщенные глубокие тени',
      'Rich, deep shadows',
      'Satte, tiefe Schatten',
    ),
    LayerBlendMode.screen => _t(
      'Мягко осветляет',
      'Softly brightens',
      'Hellt sanft auf',
    ),
    LayerBlendMode.lighten => _t(
      'Оставляет более светлый цвет',
      'Keeps the lighter color',
      'Behält die hellere Farbe',
    ),
    LayerBlendMode.colorDodge => _t(
      'Яркие блики и свечение',
      'Bright highlights and glow',
      'Helle Glanzlichter und Leuchten',
    ),
    LayerBlendMode.overlay => _t(
      'Усиливает контраст',
      'Boosts contrast',
      'Verstärkt den Kontrast',
    ),
    LayerBlendMode.softLight => _t(
      'Мягкий контраст',
      'Gentle contrast',
      'Sanfter Kontrast',
    ),
    LayerBlendMode.hardLight => _t(
      'Резкий контраст',
      'Harsh contrast',
      'Harter Kontrast',
    ),
    LayerBlendMode.difference => _t(
      'Разность цветов',
      'Subtracts the colors',
      'Subtrahiert die Farben',
    ),
    LayerBlendMode.exclusion => _t(
      'Мягкая разность',
      'Softer difference',
      'Sanftere Differenz',
    ),
  };
  String get mergeHidden => _t(
    'Сначала сделайте оба слоя видимыми',
    'Make both layers visible first',
    'Machen Sie zuerst beide Ebenen sichtbar',
  );
  String get mergeLocked => _t(
    'Сначала разблокируйте оба слоя',
    'Unlock both layers first',
    'Entsperren Sie zuerst beide Ebenen',
  );

  // ---------------------------------------------------------------------------
  // Zoom
  // ---------------------------------------------------------------------------

  String get zoom => _t('Масштаб', 'Zoom', 'Zoom');
  String get zoomIn => _t('Увеличить', 'Zoom in', 'Vergrößern');
  String get zoomOut => _t('Уменьшить', 'Zoom out', 'Verkleinern');
  // --- Cloud sync (Google Drive) ---
  String get syncTitle => _t('Синхронизация', 'Sync', 'Synchronisierung');
  String get syncDescription => _t(
    'Необязательно. Проекты хранятся в скрытой папке вашего Google Диска, доступной только этому приложению. Без входа всё работает офлайн.',
    'Optional. Projects are stored in a hidden Google Drive folder that only this app can access. Everything works offline without signing in.',
    'Optional. Projekte liegen in einem versteckten Google-Drive-Ordner, auf den nur diese App zugreift. Ohne Anmeldung funktioniert alles offline.',
  );
  String get syncSignIn =>
      _t('Войти через Google', 'Sign in with Google', 'Mit Google anmelden');
  String get syncSignOut => _t('Выйти', 'Sign out', 'Abmelden');
  String get syncSignOutHint => _t(
    'Локальные проекты сохранятся.',
    'Local projects are kept.',
    'Lokale Projekte bleiben erhalten.',
  );
  String get syncNow =>
      _t('Синхронизировать', 'Sync now', 'Jetzt synchronisieren');
  String syncSignedInAs(String account) => _t(
    'Вход выполнен: $account',
    'Signed in as $account',
    'Angemeldet als $account',
  );
  String get syncSignedOutLabel =>
      _t('Вход не выполнен', 'Not signed in', 'Nicht angemeldet');
  String get syncStateIdle =>
      _t('Всё синхронизировано', 'Up to date', 'Aktuell');
  String get syncStateSyncing =>
      _t('Синхронизация…', 'Syncing…', 'Synchronisiere…');
  String get syncStateOffline => _t(
    'Нет сети. Изменения отправятся позже.',
    'Offline. Changes will sync later.',
    'Offline. Änderungen werden später synchronisiert.',
  );
  String get syncStateError =>
      _t('Ошибка синхронизации', 'Sync error', 'Synchronisierungsfehler');
  String get syncStateAuthRequired =>
      _t('Нужно войти снова', 'Please sign in again', 'Bitte erneut anmelden');
  String get syncUnavailablePlatform => _t(
    'Вход через Google пока недоступен на этой платформе.',
    'Google sign-in is not available on this platform yet.',
    'Google-Anmeldung ist auf dieser Plattform noch nicht verfügbar.',
  );
  String get syncUnavailableNotConfigured => _t(
    'Вход через Google не настроен в этой сборке (нет client ID).',
    'Google sign-in is not configured in this build (missing client ID).',
    'Google-Anmeldung ist in diesem Build nicht konfiguriert (Client-ID fehlt).',
  );
  String get syncSignInFailed =>
      _t('Не удалось войти', 'Sign-in failed', 'Anmeldung fehlgeschlagen');
  String get projectSyncSynced =>
      _t('Синхронизировано', 'Synced', 'Synchronisiert');
  String get projectSyncSyncing =>
      _t('Синхронизация…', 'Syncing…', 'Synchronisiere…');
  String get projectSyncOffline => _t('Офлайн', 'Offline', 'Offline');
  String get projectSyncError => _t('Ошибка', 'Error', 'Fehler');
  String get conflictSuffix => _t('конфликт', 'conflict', 'Konflikt');

  String get rotationReset =>
      _t('Сбросить поворот', 'Reset rotation', 'Drehung zurücksetzen');
  String get zoomFit =>
      _t('Вписать в экран', 'Fit to screen', 'An Bildschirm anpassen');
  String get zoomReset => _t(
    'Сбросить масштаб (100%)',
    'Reset zoom (100%)',
    'Zoom zurücksetzen (100 %)',
  );
  String zoomPercent(int percent) => '$percent%';

  // ---------------------------------------------------------------------------
  // Saving / status
  // ---------------------------------------------------------------------------

  String get saved => _t(
    'Все изменения сохранены',
    'All changes saved',
    'Alle Änderungen gespeichert',
  );
  String get saving => _t('Сохранение…', 'Saving…', 'Wird gespeichert…');
  String get unsaved => _t(
    'Есть несохранённые изменения',
    'Unsaved changes',
    'Ungespeicherte Änderungen',
  );
  String get saveStatusFailed =>
      _t('Ошибка сохранения', 'Save failed', 'Speichern fehlgeschlagen');
  String lastSaved(DateTime time) {
    final local = time.toLocal();
    final d = local.day.toString().padLeft(2, '0');
    final m = local.month.toString().padLeft(2, '0');
    final y = local.year.toString();
    final hh = local.hour.toString().padLeft(2, '0');
    final mm = local.minute.toString().padLeft(2, '0');
    final ss = local.second.toString().padLeft(2, '0');
    final formatted = '$d.$m.$y, $hh:$mm:$ss';
    return _t(
      'Последнее сохранение: $formatted',
      'Last saved: $formatted',
      'Zuletzt gespeichert: $formatted',
    );
  }

  String get save => _t('Сохранить', 'Save', 'Speichern');
  String get saveFailed => _t(
    'Не удалось сохранить проект',
    'Could not save the project',
    'Projekt konnte nicht gespeichert werden',
  );
  String get saveBeforeExitFailed => _t(
    'Проект не сохранён. Выйти без сохранения?',
    'The project could not be saved. Exit without saving?',
    'Das Projekt konnte nicht gespeichert werden. Ohne Speichern beenden?',
  );
  String get exitWithoutSaving => _t(
    'Выйти без сохранения',
    'Exit without saving',
    'Ohne Speichern beenden',
  );
  String get stay => _t('Остаться', 'Stay', 'Bleiben');
  String get renameProject =>
      _t('Переименовать проект', 'Rename project', 'Projekt umbenennen');
  String get projectName =>
      _t('Название проекта', 'Project name', 'Projektname');

  // ---------------------------------------------------------------------------
  // Export
  // ---------------------------------------------------------------------------

  String get exportPng => 'PNG';
  String get exportJpeg => 'JPEG';
  String get exportDialogTitle =>
      _t('Экспорт изображения', 'Export image', 'Bild exportieren');
  String get exportFormat => _t('Формат', 'Format', 'Format');
  String get includeBackground =>
      _t('Включить фон', 'Include background', 'Hintergrund einbeziehen');
  String get pngTransparencyHint => _t(
    'Без фона PNG сохранит прозрачность.',
    'With background disabled the PNG keeps transparency.',
    'Ohne Hintergrund behält das PNG seine Transparenz.',
  );
  String get jpegBackgroundHint => _t(
    'JPEG не поддерживает прозрачность: прозрачные области станут белыми.',
    'JPEG has no transparency: transparent areas become white.',
    'JPEG unterstützt keine Transparenz: transparente Bereiche werden weiß.',
  );
  String get exporting => _t('Экспорт…', 'Exporting…', 'Wird exportiert…');
  String get exportComplete =>
      _t('Изображение сохранено', 'Image saved', 'Bild gespeichert');
  String get exportCancelled =>
      _t('Экспорт отменён', 'Export cancelled', 'Export abgebrochen');

  // ---------------------------------------------------------------------------
  // Gestures / hints
  // ---------------------------------------------------------------------------

  List<(String, String)> get tourSteps => [
    (
      _t('Все инструменты', 'All the tools', 'Alle Werkzeuge'),
      _t(
        'Если панель инструментов не помещается, прокрутите её пальцем: '
            'стрелка на краю показывает, что есть ещё.',
        'If the tool bar does not fit, swipe it: an arrow at the edge '
            'shows there is more.',
        'Passt die Werkzeugleiste nicht ganz, wischen Sie darin: Ein Pfeil '
            'am Rand zeigt, dass es weitergeht.',
      ),
    ),
    (
      layers,
      _t(
        'Кнопка «Слои» всегда на месте — в конце панели инструментов.',
        'The Layers button is always there, at the end of the tool bar.',
        'Die Taste „Ebenen“ ist immer da – am Ende der Werkzeugleiste.',
      ),
    ),
    (
      _t('Два пальца', 'Two fingers', 'Zwei Finger'),
      _t(
        'Двумя пальцами можно приближать, двигать и поворачивать холст.',
        'Use two fingers to zoom, move and rotate the canvas.',
        'Mit zwei Fingern zoomen, verschieben und drehen Sie die '
            'Zeichenfläche.',
      ),
    ),
    (
      _t('Отмена и повтор', 'Undo and redo', 'Rückgängig und Wiederholen'),
      _t(
        'Стрелки вверху справа отменяют и возвращают действия.',
        'The arrows at the top right undo and redo your actions.',
        'Die Pfeile oben rechts machen Schritte rückgängig und stellen sie '
            'wieder her.',
      ),
    ),
    (
      _t('Синхронизация', 'Sync', 'Synchronisierung'),
      _t(
        'По желанию: «Ещё» (⋯) → «Настройки». Без аккаунта всё работает.',
        'Optional: More (⋯) → Settings. Everything works without an account.',
        'Optional: Mehr (⋯) → Einstellungen. Alles geht auch ohne Konto.',
      ),
    ),
  ];
  String get tourNext => _t('Далее', 'Next', 'Weiter');
  String get tourSkip => _t('Пропустить', 'Skip', 'Überspringen');
  String get tips => _t('Подсказки', 'Tips', 'Tipps');
  String get showTipsAgain =>
      _t('Показать подсказки снова', 'Show tips again', 'Tipps erneut zeigen');
  String get tipsWillShow => _t(
    'Подсказки появятся в редакторе',
    'The tips will appear in the editor',
    'Die Tipps erscheinen im Editor',
  );
  String get syncFailedExplain => _t(
    'Не удалось синхронизировать. Проекты сохранены на этом устройстве, '
        'попробуйте ещё раз позже.',
    'Sync failed. Your projects are saved on this device; try again later.',
    'Synchronisierung fehlgeschlagen. Ihre Projekte sind auf diesem Gerät '
        'gespeichert; versuchen Sie es später erneut.',
  );
  String get syncOfflineExplain => _t(
    'Нет подключения к интернету. Проекты сохранены на этом устройстве.',
    'No internet connection. Your projects are saved on this device.',
    'Keine Internetverbindung. Ihre Projekte sind auf diesem Gerät '
        'gespeichert.',
  );
  String get gestures => _t('Жесты', 'Gestures', 'Gesten');
  String get gesturesExtended => _t(
    '• Один палец / стилус — рисование\n'
        '• Два пальца — масштаб и перемещение\n'
        '• Колесо мыши — масштаб вокруг курсора\n'
        '• Средняя кнопка мыши — перемещение\n'
        '• Ctrl/Cmd + Z — отмена, Shift + Ctrl/Cmd + Z — повтор\n'
        '• 1–6 — кисти, E — ластик, I — пипетка',
    '• One finger / stylus — draw\n'
        '• Two fingers — zoom and pan\n'
        '• Mouse wheel — zoom around the cursor\n'
        '• Middle mouse button — pan\n'
        '• Ctrl/Cmd + Z — undo, Shift + Ctrl/Cmd + Z — redo\n'
        '• 1–6 — brushes, E — eraser, I — eyedropper',
    '• Ein Finger / Stift — zeichnen\n'
        '• Zwei Finger — zoomen und verschieben\n'
        '• Mausrad — um den Cursor zoomen\n'
        '• Mittlere Maustaste — verschieben\n'
        '• Strg/Cmd + Z — rückgängig, Umschalt + Strg/Cmd + Z — wiederholen\n'
        '• 1–6 — Pinsel, E — Radierer, I — Pipette',
  );
  String get shortcutHint => _t(
    'Горячие клавиши: 1–6, E, I, +, −, 0',
    'Shortcuts: 1–6, E, I, +, −, 0',
    'Tastenkürzel: 1–6, E, I, +, −, 0',
  );

  // ---------------------------------------------------------------------------
  // Labels for settings enums
  // ---------------------------------------------------------------------------

  String themeLabel(AppTheme value) => switch (value) {
    AppTheme.system => themeSystem,
    AppTheme.light => themeLight,
    AppTheme.dark => themeDark,
    AppTheme.oled => themeOled,
  };

  String weightLabel(AppWeight value) => switch (value) {
    AppWeight.regular => weightRegular,
    AppWeight.bold => weightBold,
  };

  String accentLabel(AppAccent value) => switch (value) {
    AppAccent.violet => accentViolet,
    AppAccent.blue => accentBlue,
    AppAccent.teal => accentTeal,
    AppAccent.green => accentGreen,
    AppAccent.orange => accentOrange,
    AppAccent.pink => accentPink,
  };
}
