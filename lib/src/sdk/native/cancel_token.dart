/// Cancels every in-flight Native request using this token.
///
/// Use one token per request to cancel requests independently.
class LiteOneApiCancelToken {
  final _listeners = <void Function()>{};
  bool _cancelled = false;

  bool get isCancelled => _cancelled;

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    final listeners = _listeners.toList();
    _listeners.clear();
    for (final listener in listeners) {
      listener();
    }
  }
}

extension CancelTokenListeners on LiteOneApiCancelToken {
  void Function() listen(void Function() onCancel) {
    if (isCancelled) {
      onCancel();
      return () {};
    }
    _listeners.add(onCancel);
    return () => _listeners.remove(onCancel);
  }
}
