/// Normalize ADIF UTC time to HHmmss. Four digits are HHmm (seconds = 00).
String normalizeUtcTime(String value) {
  final raw = value.trim();
  if (RegExp(r'^\d{4}$').hasMatch(raw)) return '${raw}00';
  if (RegExp(r'^\d{6}$').hasMatch(raw)) return raw;
  return raw;
}

bool isValidUtcTime(String value) {
  final normalized = normalizeUtcTime(value);
  if (!RegExp(r'^\d{6}$').hasMatch(normalized)) return false;
  final hour = int.parse(normalized.substring(0, 2));
  final minute = int.parse(normalized.substring(2, 4));
  final second = int.parse(normalized.substring(4, 6));
  return hour <= 23 && minute <= 59 && second <= 59;
}
