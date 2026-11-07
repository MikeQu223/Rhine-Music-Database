/// 可注入时钟：二维码每秒轮询与短信 60 秒冷却都必须能在 fixture 中精确推进。
library;

import 'dart:async';

abstract class LoginTimer {
  void cancel();
}

abstract class LoginClock {
  DateTime now();

  LoginTimer schedule(Duration delay, void Function() callback);
}

class SystemLoginClock implements LoginClock {
  const SystemLoginClock();

  @override
  DateTime now() => DateTime.now();

  @override
  LoginTimer schedule(Duration delay, void Function() callback) =>
      _SystemLoginTimer(Timer(delay, callback));
}

class _SystemLoginTimer implements LoginTimer {
  _SystemLoginTimer(this._timer);

  final Timer _timer;

  @override
  void cancel() => _timer.cancel();
}
