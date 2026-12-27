// coverage:ignore-file
import 'dart:js_interop';

@JS('window.open')
external JSAny? _windowOpen(JSString url, JSString target, JSString features);

/// Opens [url] in a new browser tab using `window.open`.
Future<bool> openExternalUrlImpl(String url) async {
  try {
    _windowOpen(url.toJS, '_blank'.toJS, 'noopener,noreferrer'.toJS);
    return true;
  } on Object {
    return false;
  }
}
