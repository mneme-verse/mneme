/// High-level category of a download or network failure shown to users.
enum DownloadErrorKind {
  /// The user canceled the download.
  canceled,

  /// Missing, interrupted, or unreachable network connection (DNS, socket,
  /// TLS, or fetch failure).
  network,

  /// The request or stream timed out.
  timeout,

  /// The server returned an error status or refused the request.
  server,

  /// Downloaded bytes failed SHA-256 verification or were truncated.
  integrity,

  /// Insufficient free storage space or browser quota exceeded.
  storage,

  /// Unrecognized failure.
  unknown,
}
