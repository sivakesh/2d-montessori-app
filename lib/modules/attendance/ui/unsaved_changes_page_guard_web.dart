import 'dart:js_interop';
import 'dart:js_interop_unsafe';

JSFunction? _handler;

/// While [active], closing or reloading the browser tab asks for
/// confirmation (the browser's own `beforeunload` prompt).
void setUnsavedChangesPageGuard(bool active) {
  if (active && _handler == null) {
    final handler = ((JSObject event) {
      event.callMethod('preventDefault'.toJS);
      event['returnValue'] = ''.toJS;
    }).toJS;
    _handler = handler;
    globalContext.callMethod('addEventListener'.toJS, 'beforeunload'.toJS, handler);
  } else if (!active && _handler != null) {
    globalContext.callMethod('removeEventListener'.toJS, 'beforeunload'.toJS, _handler);
    _handler = null;
  }
}
