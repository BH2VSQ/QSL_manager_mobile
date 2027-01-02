/// Extracts the QSL number from either a plain-text QR payload or a QSL
/// lookup URL. Printed labels may encode a URL such as
/// `https://example.com/?q=<qslId>` instead of the bare identifier.
///
/// Returns `null` for an empty payload or a URL that does not contain a
/// recognized QSL-number query parameter. Plain-text payloads are returned
/// unchanged (apart from surrounding whitespace) for backwards compatibility.
String? extractQslIdFromQrPayload(String? payload) {
  final value = payload?.trim() ?? '';
  if (value.isEmpty) return null;

  final uri = Uri.tryParse(value);
  if (uri == null) return value;

  final hasUrlPrefix = RegExp(r'^[a-z][a-z0-9+.-]*://', caseSensitive: false).hasMatch(value) ||
      value.startsWith('//') ||
      value.startsWith('/') ||
      (value.contains('?') && uri.queryParameters.isNotEmpty);

  if (!hasUrlPrefix) return value;

  // `q` is the canonical parameter used by the web label generator and NFC
  // tags. The aliases make older/custom lookup links usable as well.
  const acceptedKeys = {'q', 'qsl_id', 'qslid'};
  for (final entry in uri.queryParameters.entries) {
    if (acceptedKeys.contains(entry.key.toLowerCase())) {
      final qslId = entry.value.trim();
      return qslId.isEmpty ? null : qslId;
    }
  }

  return null;
}
