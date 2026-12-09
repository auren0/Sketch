int _idCounter = 0;

/// Monotonic, process-local identifier. Includes microseconds so ids remain
/// unique across restarts and a counter so ids created in the same microsecond
/// (duplicate layer, rapid strokes) never collide.
String newId() {
  _idCounter = (_idCounter + 1) & 0x7fffffff;
  return '${DateTime.now().microsecondsSinceEpoch}-$_idCounter';
}
