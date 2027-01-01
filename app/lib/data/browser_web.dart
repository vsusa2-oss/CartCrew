import 'dart:js_interop';

@JS('Intl.DateTimeFormat')
external _Format _format();
extension type _Format(JSObject _) implements JSObject {
  external _Options resolvedOptions();
}
extension type _Options(JSObject _) implements JSObject {
  external String get timeZone;
}
@JS('history.replaceState')
external void _replaceState(JSAny? state, String title, String url);

String browserTimeZone() => _format().resolvedOptions().timeZone;

/// An invite or sign-in link works once, so reloading the page must not open it again.
void clearAddress() => _replaceState(null, '', '/');
