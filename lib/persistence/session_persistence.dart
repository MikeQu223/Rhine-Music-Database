import 'dart:async';

import '../data/session_store.dart';
import '../domain/domain.dart';
import '../features/accounts/domain/account_scope.dart';

/// 会话文件归属：平台 + 酷狗版本 + 账号 uid。
///
/// 非酷狗平台的 edition 统一按标准版处理。uid 为空表示游客；恢复时游客档
/// 不会被登录账号沿用，登录档也不会被游客或另一个 uid 沿用。
class SessionScope {
  const SessionScope({
    required this.provider,
    required this.edition,
    required this.uid,
  });

  factory SessionScope.fromAccountScope(
    AccountScope scope, {
    required String uid,
  }) =>
      SessionScope(
        provider: scope.provider,
        edition: scope.provider == MusicProvider.kugou
            ? scope.edition
            : KugouEdition.standard,
        uid: uid.trim(),
      );

  final MusicProvider provider;
  final KugouEdition edition;
  final String uid;

  /// 非酷狗平台不区分版本，避免调用方传入概念版造成假隔离。
  KugouEdition get effectiveEdition =>
      provider == MusicProvider.kugou ? edition : KugouEdition.standard;

  bool sameOwner(SessionScope other) =>
      provider == other.provider &&
      effectiveEdition == other.effectiveEdition &&
      uid.trim() == other.uid.trim();

  @override
  bool operator ==(Object other) => other is SessionScope && sameOwner(other);

  @override
  int get hashCode => Object.hash(provider, effectiveEdition, uid.trim());

  @override
  String toString() =>
      'SessionScope(' + provider.wire + ', ' + effectiveEdition.wire + ', ' +
      (uid.isEmpty ? 'guest' : uid) + ')';
}

/// 持久化层错误。保存链只上报，不向调用方抛异常，因此一次失败不会毒化后续写。
class SessionPersistenceError {
  const SessionPersistenceError(
    this.message, {
    this.cause,
    this.stackTrace,
  });

  final String message;
  final Object? cause;
  final StackTrace? stackTrace;

  @override
  String toString() => 'SessionPersistenceError(' + message + ')';
}

enum SessionRestoreOutcome {
  restored,
  noSnapshot,
  rejectedProvider,
  rejectedEdition,
  rejectedAccount,
  staleScope,
  staleUserIntent,
  readFailed,
  applyFailed,
  disposed,
}

class SessionRestoreResult {
  const SessionRestoreResult(
    this.outcome, {
    this.snapshot,
    this.error,
  });

  final SessionRestoreOutcome outcome;
  final SessionSnapshot? snapshot;
  final SessionPersistenceError? error;

  bool get restored => outcome == SessionRestoreOutcome.restored;
}

/// 进程重启会话持久化 helper。
///
/// app 组合根只需要在账号 initialize 之后调用 [restore]，并在播放/浏览状态变化
/// 或生命周期暂停时调用 [requestSave]；账号或播放意图变化时调用 [noteUserIntent]。
/// 本类不持有 SessionController，也不会自动切换账号。
class SessionPersistenceController {
  SessionPersistenceController({
    required SessionStore store,
    required SessionSnapshot Function() capturePlayback,
    required SessionScope Function() readScope,
    BrowseSnapshot Function()? readBrowse,
    void Function(SessionPersistenceError error)? onError,
  })  : _store = store,
        _capturePlayback = capturePlayback,
        _readScope = readScope,
        _readBrowse = readBrowse,
        _onError = onError;

  final SessionStore _store;
  final SessionSnapshot Function() _capturePlayback;
  final SessionScope Function() _readScope;
  final BrowseSnapshot Function()? _readBrowse;
  final void Function(SessionPersistenceError error)? _onError;

  SessionSnapshot? _pending;
  final List<Completer<void>> _waiters = <Completer<void>>[];
  Completer<void>? _idle;
  bool _draining = false;
  bool _disposed = false;
  SessionPersistenceError? _lastError;
  int _userIntentGeneration = 0;
  SessionScope? _lastCaptureScope;
  String? _discardedPlaybackKey;
  bool _playbackPoisoned = false;
  bool _restoring = false;
  bool _applying = false;

  /// 标记 apply 执行所在的 Zone；只有 apply 内部调用 requestSave 才能立即
  /// 返回，外部调用者仍须等待 restore 结束后的真实保存。
  static final Object _applyZoneKey = Object();
  bool _saveDeferredDuringRestore = false;
  final List<Completer<void>> _deferredSaveWaiters = <Completer<void>>[];
  Future<SessionRestoreResult>? _restoreInFlight;
  Future<void> Function(SessionSnapshot snapshot)? _restoreApply;
  SessionScope? _restoreEntryScope;

  SessionPersistenceError? get lastError => _lastError;

  bool get isDisposed => _disposed;

  bool get isSaving => _draining || _pending != null;

  /// 读取当前 scope、播放快照与浏览快照，补上归属字段。
  ///
  /// 若 scope 在两次 capture 之间变化，而播放器仍是旧账号/旧版本的内容，则
  /// 本次快照丢弃播放部分，避免把旧队列写到新账号名下。一旦进入保守丢弃，
  /// 该状态会粘滞到 noteUserIntent(playbackChanged: true) 或 restore 成功，
  /// 避免旧队列自动切歌后因内容指纹变化被误放行。
  SessionSnapshot capture() {
    final scope = _readScope();
    final playback = _capturePlayback();
    final changed =
        _lastCaptureScope != null && !_lastCaptureScope!.sameOwner(scope);
    final playbackKey = playback.hasPlayback ? _playbackKey(playback) : null;
    final providerMismatch = playback.provider != scope.provider;
    final restoreRejected = _discardedPlaybackKey == _discardRestoreKey;
    final stalePlayback =
        _discardedPlaybackKey != null && _discardedPlaybackKey == playbackKey;
    final discard = _playbackPoisoned ||
        changed ||
        providerMismatch ||
        restoreRejected ||
        stalePlayback;

    SessionSnapshot snapshot;
    if (discard) {
      // 一旦无法证明播放内容属于当前 scope，就保持保守丢弃，直到用户显式
      // 切歌（noteUserIntent(playbackChanged: true)）或 restore 成功。旧队列
      // 自动切歌/恢复时内容指纹会变化，不能仅凭指纹变化就放行。
      snapshot = SessionSnapshot.empty(scope.provider);
      _playbackPoisoned = true;
      _discardedPlaybackKey = playbackKey;
    } else {
      snapshot = playback;
      _playbackPoisoned = false;
      _discardedPlaybackKey = null;
    }

    snapshot = snapshot.copyWith(
      edition: scope.effectiveEdition.wire,
      uid: scope.uid.trim(),
    );

    final BrowseSnapshot? browse = discard ? null : _readBrowse?.call();
    if (browse != null) {
      snapshot = snapshot.copyWith(
        browse: browse.provider == scope.provider
            ? browse
            : BrowseSnapshot(provider: scope.provider),
      );
    } else if (discard || snapshot.browse.provider != scope.provider) {
      snapshot = snapshot.copyWith(
        browse: BrowseSnapshot(provider: scope.provider),
      );
    }

    snapshot = _sanitizeSnapshot(snapshot);
    _lastCaptureScope = scope;
    return snapshot;
  }

  /// 请求保存当前快照。多次请求会合并为最后一次；保存严格串行。
  ///
  /// restore 执行期间不抓取半应用状态：请求会合并为 restore 结束后的一次
  /// 保存，返回的 future 在该保存完成后结束。若请求来自 apply 内部（同一
  /// Zone），则立即返回，避免等待一个只能等 apply 返回后才执行的保存而
  /// 死锁；外部调用仍等待 restore 结束后的实际保存。实际保存会在 restore
  /// 结束后进行。
  Future<void> requestSave() {
    if (_disposed) {
      return Future<void>.value();
    }
    if (_restoring) {
      _saveDeferredDuringRestore = true;
      if (_applying && Zone.current[_applyZoneKey] == true) {
        return Future<void>.value();
      }
      final Completer<void> waiter = Completer<void>();
      _deferredSaveWaiters.add(waiter);
      return waiter.future;
    }
    return _requestSaveNow();
  }

  Future<void> _requestSaveNow() {
    if (_disposed) {
      return Future<void>.value();
    }

    final SessionSnapshot snapshot;
    try {
      snapshot = capture();
    } catch (error, stackTrace) {
      _report(SessionPersistenceError(
        'session.capture-failed',
        cause: error,
        stackTrace: stackTrace,
      ));
      return Future<void>.value();
    }

    _pending = snapshot;
    final waiter = Completer<void>();
    _waiters.add(waiter);
    _kickDrain();
    return waiter.future;
  }

  /// 等待当前保存链彻底空闲；不会主动产生新快照。
  Future<void> flush() {
    if (!_draining && _pending == null) {
      return Future<void>.value();
    }
    final idle = _idle ??= Completer<void>();
    return idle.future;
  }

  /// 停止接收新保存，等待已排队快照落盘；可重复调用。
  Future<void> dispose() {
    if (_disposed) {
      return flush();
    }
    _disposed = true;
    return flush();
  }

  /// 通知 helper 用户已经产生新的播放/账号意图，使迟到 restore 失效。
  ///
  /// [playbackChanged] 为 true 表示用户实际切换了播放内容（而不仅是账号/版本），
  /// 用于解除对旧内容指纹的保守丢弃；切号时应保持 false。该调用也会刷新
  /// 最后一次作用域标记，因此在切号后、首次 capture 前调用同样有效。
  void noteUserIntent({bool playbackChanged = false}) {
    _userIntentGeneration++;
    if (playbackChanged) {
      _discardedPlaybackKey = null;
      _playbackPoisoned = false;
      try {
        _lastCaptureScope = _readScope();
      } catch (_) {
        // 读不到当前作用域时保留旧标记，capture 会按 changed 保守丢弃。
      }
    }
  }

  /// 先 load，再核对当前 scope 与用户意图，最后才调用 [apply]。
  ///
  /// [apply] 应同时恢复播放与浏览状态，例如先 await playback.restoreSessionState(snapshot)，
  /// 若 app 有自己的 browse 恢复入口，再在那里应用 snapshot.browse。
  /// 本方法不会切换账号；跨账号、跨酷狗版本或 scope 已变化的快照一律拒绝。
  ///
  /// 真实的异步边界：helper 在调用 [apply] 前后检查 [noteUserIntent] 代次，
  /// 但 [apply] 内部若已有同步写入（PlaybackController.restoreSessionState 会先
  /// 同步替换 provider/queue，再 await play），helper 无法回滚。调用方应把
  /// restore 与用户播放操作串行化；否则依赖 PlaybackController 自己的 generation
  /// 让迟到的异步加载失效，并在 restore 返回 staleUserIntent 时清理/重放用户意图。
  ///
  /// restore 开始时会 flush 既有保存链；执行期间 requestSave 不会抓取半应用
  /// 状态，而是合并为 restore 结束后的一次保存。用户新播放意图应在 apply 之后
  /// 保存。并发 restore 只有在同一个 apply 实例且当前 scope 未变时才共享同一个
  /// future；不同 apply 或不同 scope 的请求会串行执行，避免后到的 apply 被
  /// 静默丢弃。
  Future<SessionRestoreResult> restore({
    required Future<void> Function(SessionSnapshot snapshot) apply,
  }) async {
    final Future<SessionRestoreResult>? pending = _restoreInFlight;
    if (pending != null) {
      if (_isSameRestoreRequest(apply)) {
        return pending;
      }
      // 不同作用域或不同 apply 的恢复不能共用 future，否则后到的 apply 会被
      // 静默丢弃。等当前恢复结束后再按自己的作用域重新执行。
      try {
        await pending;
      } catch (_) {
        // 当前恢复的异常由它的调用方处理；后到请求仍需按自己的作用域执行。
      }
      return restore(apply: apply);
    }
    final SessionScope? entryScope = _tryReadScope();
    _restoreApply = apply;
    _restoreEntryScope = entryScope;
    final Future<SessionRestoreResult> future =
        _restoreOnce(apply: apply, entryScope: entryScope);
    _restoreInFlight = future;
    try {
      return await future;
    } finally {
      if (identical(_restoreInFlight, future)) {
        _restoreInFlight = null;
        _restoreApply = null;
        _restoreEntryScope = null;
      }
    }
  }

  bool _isSameRestoreRequest(Future<void> Function(SessionSnapshot) apply) {
    if (!identical(_restoreApply, apply)) {
      return false;
    }
    final SessionScope? entryScope = _restoreEntryScope;
    final SessionScope? currentScope = _tryReadScope();
    return entryScope != null &&
        currentScope != null &&
        currentScope.sameOwner(entryScope);
  }

  SessionScope? _tryReadScope() {
    try {
      return _readScope();
    } catch (_) {
      return null;
    }
  }

  Future<SessionRestoreResult> _restoreOnce({
    required Future<void> Function(SessionSnapshot snapshot) apply,
    SessionScope? entryScope,
  }) async {
    if (_disposed) {
      return const SessionRestoreResult(SessionRestoreOutcome.disposed);
    }
    _restoring = true;
    try {
      return await _restoreCore(apply: apply, entryScope: entryScope);
    } finally {
      _restoring = false;
      unawaited(_flushDeferredSave());
    }
  }

  Future<SessionRestoreResult> _restoreCore({
    required Future<void> Function(SessionSnapshot snapshot) apply,
    SessionScope? entryScope,
  }) async {
    if (_disposed) {
      return const SessionRestoreResult(SessionRestoreOutcome.disposed);
    }

    final int intent = _userIntentGeneration;
    // 先让恢复前的保存链落盘；否则旧快照可能在 apply 之后才写出，覆盖恢复状态。
    await flush();
    if (_disposed) {
      return const SessionRestoreResult(SessionRestoreOutcome.disposed);
    }
    if (_userIntentGeneration != intent) {
      return const SessionRestoreResult(SessionRestoreOutcome.staleUserIntent);
    }

    final SessionScope expected;
    if (entryScope != null) {
      expected = entryScope;
    } else {
      try {
        expected = _readScope();
      } catch (error, stackTrace) {
        return SessionRestoreResult(
          SessionRestoreOutcome.readFailed,
          error: SessionPersistenceError(
            'session.restore-scope-failed',
            cause: error,
            stackTrace: stackTrace,
          ),
        );
      }
    }
    _restoreEntryScope ??= expected;
    // 不预写 _lastCaptureScope：restore 被拒绝时播放器仍可能属于旧 scope，
    // 预写会让后续 capture 把旧播放错误归到新账号。
    final SessionSnapshot? snapshot;
    try {
      snapshot = await _store.load();
    } catch (error, stackTrace) {
      return SessionRestoreResult(
        SessionRestoreOutcome.readFailed,
        error: SessionPersistenceError(
          'session.restore-read-failed',
          cause: error,
          stackTrace: stackTrace,
        ),
      );
    }

    if (_disposed) {
      return const SessionRestoreResult(SessionRestoreOutcome.disposed);
    }

    final SessionScope current;
    try {
      current = _readScope();
    } catch (error, stackTrace) {
      return SessionRestoreResult(
        SessionRestoreOutcome.readFailed,
        error: SessionPersistenceError(
          'session.restore-scope-failed',
          cause: error,
          stackTrace: stackTrace,
        ),
      );
    }

    if (!current.sameOwner(expected)) {
      _markPlaybackForDiscard(current);
      return const SessionRestoreResult(SessionRestoreOutcome.staleScope);
    }
    if (_userIntentGeneration != intent) {
      return const SessionRestoreResult(SessionRestoreOutcome.staleUserIntent);
    }
    if (snapshot == null) {
      return const SessionRestoreResult(SessionRestoreOutcome.noSnapshot);
    }

    final SessionRestoreOutcome? rejection = _ownerRejection(snapshot, current);
    if (rejection != null) {
      _markPlaybackForDiscard(current);
      return SessionRestoreResult(rejection, snapshot: snapshot);
    }

    // 最后一个无 await 的窗口：从这里到 apply 同步入口之间不能再有用户意图插入。
    if (_userIntentGeneration != intent) {
      return const SessionRestoreResult(SessionRestoreOutcome.staleUserIntent);
    }

    _applying = true;
    try {
      await runZoned(
        () => apply(snapshot!),
        zoneValues: <Object?, Object?>{_applyZoneKey: true},
      );
    } catch (error, stackTrace) {
      // apply 可能已同步替换 provider/queue 后才抛错；下一次 capture 不能把
      // 半应用状态归到当前账号。
      _markPlaybackForDiscard(current);
      return SessionRestoreResult(
        SessionRestoreOutcome.applyFailed,
        snapshot: snapshot,
        error: SessionPersistenceError(
          'session.restore-apply-failed',
          cause: error,
          stackTrace: stackTrace,
        ),
      );
    } finally {
      _applying = false;
    }

    final SessionScope appliedScope;
    try {
      appliedScope = _readScope();
    } catch (error, stackTrace) {
      _markPlaybackForDiscard(current);
      return SessionRestoreResult(
        SessionRestoreOutcome.readFailed,
        snapshot: snapshot,
        error: SessionPersistenceError(
          'session.restore-scope-failed',
          cause: error,
          stackTrace: stackTrace,
        ),
      );
    }
    if (!appliedScope.sameOwner(current)) {
      _markPlaybackForDiscard(appliedScope);
      return SessionRestoreResult(
        SessionRestoreOutcome.staleScope,
        snapshot: snapshot,
      );
    }
    _lastCaptureScope = appliedScope;
    _discardedPlaybackKey = null;
    _playbackPoisoned = false;

    if (_userIntentGeneration != intent) {
      return SessionRestoreResult(
        SessionRestoreOutcome.staleUserIntent,
        snapshot: snapshot,
      );
    }
    return SessionRestoreResult(
      SessionRestoreOutcome.restored,
      snapshot: snapshot,
    );
  }

  void _kickDrain() {
    if (_draining) {
      return;
    }
    _draining = true;
    unawaited(_drain());
  }

  Future<void> _drain() async {
    try {
      while (true) {
        final SessionSnapshot? snapshot = _pending;
        if (snapshot == null) {
          break;
        }
        _pending = null;

        final List<Completer<void>> waiters =
            List<Completer<void>>.of(_waiters);
        _waiters.clear();

        try {
          final bool saved = await _store.save(snapshot);
          if (!saved) {
            _report(const SessionPersistenceError('session.too-large'));
          }
        } catch (error, stackTrace) {
          _report(SessionPersistenceError(
            'session.write-failed',
            cause: error,
            stackTrace: stackTrace,
          ));
        }

        for (final waiter in waiters) {
          if (!waiter.isCompleted) {
            waiter.complete();
          }
        }
      }
    } finally {
      _draining = false;
      _settleIdle();
    }
  }

  void _settleIdle() {
    if (_draining) {
      return;
    }
    if (_pending != null) {
      _kickDrain();
      return;
    }
    final Completer<void>? idle = _idle;
    _idle = null;
    if (idle != null && !idle.isCompleted) {
      idle.complete();
    }
    final List<Completer<void>> waiters =
        List<Completer<void>>.of(_waiters);
    _waiters.clear();
    for (final waiter in waiters) {
      if (!waiter.isCompleted) {
        waiter.complete();
      }
    }
  }

  /// restore 期间收到的保存请求在 restore 结束后合并为一次保存；调用方的
  /// future 等这次保存真正完成后再结束。
  Future<void> _flushDeferredSave() async {
    if (!_saveDeferredDuringRestore) {
      return;
    }
    _saveDeferredDuringRestore = false;
    final List<Completer<void>> waiters =
        List<Completer<void>>.of(_deferredSaveWaiters);
    _deferredSaveWaiters.clear();
    try {
      await _requestSaveNow();
    } finally {
      for (final Completer<void> waiter in waiters) {
        if (!waiter.isCompleted) {
          waiter.complete();
        }
      }
    }
  }

  static const String _discardRestoreKey = '!restore-rejected!';

  /// 恢复被拒绝或作用域变化时，下一次 capture 必须丢弃当前播放，避免旧账号
  /// 或旧版本内容被归到新 scope。使用哨兵键，不依赖 capturePlayback 成败。
  void _markPlaybackForDiscard(SessionScope scope) {
    _lastCaptureScope = scope;
    _playbackPoisoned = true;
    _discardedPlaybackKey = _discardRestoreKey;
  }

  SessionRestoreOutcome? _ownerRejection(
    SessionSnapshot snapshot,
    SessionScope scope,
  ) {
    if (snapshot.provider != scope.provider) {
      return SessionRestoreOutcome.rejectedProvider;
    }

    final KugouEdition savedEdition =
        KugouEdition.tryParse(snapshot.edition) ?? KugouEdition.standard;
    if (scope.provider == MusicProvider.kugou) {
      if (savedEdition != scope.effectiveEdition) {
        return SessionRestoreOutcome.rejectedEdition;
      }
    } else if (savedEdition != KugouEdition.standard) {
      return SessionRestoreOutcome.rejectedEdition;
    }

    if (snapshot.uid.trim() != scope.uid.trim()) {
      return SessionRestoreOutcome.rejectedAccount;
    }
    return null;
  }

  void _report(SessionPersistenceError error) {
    _lastError = error;
    final void Function(SessionPersistenceError error)? sink = _onError;
    if (sink == null) {
      return;
    }
    try {
      sink(error);
    } catch (_) {
      // 日志 sink 自身异常不能影响保存链。
    }
  }

  String _playbackKey(SessionSnapshot snapshot) {
    final StringBuffer buffer = StringBuffer()
      ..write(snapshot.provider.wire)
      ..write('|')
      ..write(snapshot.current?.key ?? '')
      ..write('|');
    for (final QueueItem item in snapshot.queue) {
      buffer
        ..write(item.id)
        ..write('|');
    }
    return buffer.toString();
  }

  /// 会话文件不应携带凭据；Track.extra 是平台私有字段，必须过滤敏感键。
  SessionSnapshot _sanitizeSnapshot(SessionSnapshot snapshot) {
    final Track? current = snapshot.current == null
        ? null
        : _sanitizeTrack(snapshot.current!);
    final List<QueueItem> queue = <QueueItem>[];
    bool queueChanged = false;
    for (final QueueItem item in snapshot.queue) {
      final Track track = _sanitizeTrack(item.track);
      if (!identical(track, item.track)) {
        queueChanged = true;
      }
      queue.add(queueChanged ? QueueItem(track: track) : item);
    }
    final BrowseSnapshot browse = _sanitizeBrowse(snapshot.browse);
    if (identical(current, snapshot.current) &&
        !queueChanged &&
        identical(browse, snapshot.browse)) {
      return snapshot;
    }
    return snapshot.copyWith(
      current: current,
      queue: queue,
      browse: browse,
    );
  }

  Track _sanitizeTrack(Track track) {
    final Map<String, Object?> extra = _sanitizeExtra(track.extra);
    if (identical(extra, track.extra)) {
      return track;
    }
    return track.copyWith(extra: extra);
  }

  MediaItem _sanitizeMediaItem(MediaItem item) {
    final Map<String, Object?> extra = _sanitizeExtra(item.extra);
    if (identical(extra, item.extra)) {
      return item;
    }
    return item.copyWith(extra: extra);
  }

  BrowseSnapshot _sanitizeBrowse(BrowseSnapshot browse) {
    final MediaItem? current = browse.current == null
        ? null
        : _sanitizeMediaItem(browse.current!);
    if (identical(current, browse.current)) {
      return browse;
    }
    return BrowseSnapshot(
      provider: browse.provider,
      tab: browse.tab,
      keyword: browse.keyword,
      searchKind: browse.searchKind,
      selectedLane: browse.selectedLane,
      laneOffsets: browse.laneOffsets,
      discoverTab: browse.discoverTab,
      discoverOffset: browse.discoverOffset,
      discoverCategory: browse.discoverCategory,
      newSongArea: browse.newSongArea,
      current: current,
    );
  }

  Map<String, Object?> _sanitizeExtra(Map<String, Object?> extra) {
    if (extra.isEmpty) {
      return extra;
    }
    final Object? sanitized = _sanitizeValue(extra);
    if (identical(sanitized, extra)) {
      return extra;
    }
    return sanitized as Map<String, Object?>;
  }

  /// 凭据可能藏在平台 extra 的嵌套 map/list 里，递归按 key 名过滤。
  Object? _sanitizeValue(Object? value) {
    if (value is Map) {
      final Map<Object?, Object?> cleaned = <Object?, Object?>{};
      bool changed = false;
      for (final MapEntry<Object?, Object?> entry in value.entries) {
        final Object? key = entry.key;
        if (key is String && _isSensitiveKey(key)) {
          changed = true;
          continue;
        }
        final Object? child = _sanitizeValue(entry.value);
        if (!identical(child, entry.value)) {
          changed = true;
        }
        cleaned[key] = child;
      }
      if (!changed) {
        return value;
      }
      return Map<String, Object?>.unmodifiable(
        cleaned.map<String, Object?>(
          (Object? key, Object? child) =>
              MapEntry<String, Object?>(key.toString(), child),
        ),
      );
    }
    if (value is List) {
      final List<Object?> cleaned = <Object?>[];
      bool changed = false;
      for (final Object? item in value) {
        final Object? child = _sanitizeValue(item);
        if (!identical(child, item)) {
          changed = true;
        }
        cleaned.add(child);
      }
      if (!changed) {
        return value;
      }
      return List<Object?>.unmodifiable(cleaned);
    }
    return value;
  }

  bool _isSensitiveKey(String key) {
    final String normalized = key.toLowerCase();
    for (final String fragment in _sensitiveKeyFragments) {
      if (normalized.contains(fragment)) {
        return true;
      }
    }
    return false;
  }
}

const List<String> _sensitiveKeyFragments = <String>[
  'cookie',
  'token',
  'password',
  'passwd',
  'authorization',
  'credential',
  'secret',
];
