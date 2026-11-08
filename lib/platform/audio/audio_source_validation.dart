/// Validation helpers for audio URLs received from providers.
///
/// The engine only accepts absolute HTTP(S) URLs. Anything else (empty input,
/// relative paths, `file:`, `content:`, `ftp:`, hostless URLs) is rejected
/// before it reaches `just_audio`, so the caller gets a deterministic
/// [ArgumentError] instead of an opaque platform exception.
Uri? parseHttpAudioUri(String url) {
  final trimmed = url.trim();
  if (trimmed.isEmpty) {
    return null;
  }
  final uri = Uri.tryParse(trimmed);
  if (uri == null || !uri.hasScheme) {
    return null;
  }
  final scheme = uri.scheme.toLowerCase();
  if (scheme != 'http' && scheme != 'https') {
    return null;
  }
  if (uri.host.isEmpty) {
    return null;
  }
  return uri;
}
