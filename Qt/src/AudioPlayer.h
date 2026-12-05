#pragma once
#include <QAudioDevice>
#include <QAudioBufferOutput>
#include <QAudioOutput>
#include <QByteArray>
#include <QMediaPlayer>
#include <QMediaDevices>
#include <QUrl>
#include <QJsonObject>
#include <QElapsedTimer>
#include <QTimer>
#include <QVariantMap>
#include <functional>
#include <memory>
#include <mutex>
#include "HttpAudioStream.h"
#include "AudioCacheDevice.h"
#include "AudioCacheSession.h"
#include "AudioSpectrum.h"
#include "AudioPcmOutput.h"
#include "LocalAudioCacheProxy.h"
#include "storage/AudioCacheStore.h"

#if defined(Q_OS_MACOS) || defined(Q_OS_IOS)
class AppleAudioPlayer;
using NativeTransitionPlayer = AppleAudioPlayer;
#elif defined(Q_OS_WIN)
class WindowsTransitionPlayer;
using NativeTransitionPlayer = WindowsTransitionPlayer;
#endif

struct AudioPlayerCacheOptions {
    bool allowCache = false;
    AudioCacheMeta meta;
    AudioCachePin pin;
};

// 在线模式只接收锁定上游的播放链接；本地模式只接收文件 URL
class AudioPlayer {
  public:
    using CacheOptions = AudioPlayerCacheOptions;

    explicit AudioPlayer(std::function<void()> changed = {}, bool allowSmartPlayback = true);
    ~AudioPlayer();
    void setAudioCache(std::shared_ptr<AudioCacheStore> store, LocalAudioCacheProxy *proxy);
    bool load(QString input, bool offline, bool alternative = false, QString provider = {},
              double position = 0, bool paused = false, CacheOptions cacheOptions = {});
    void control(QString action, double value = 0);
    QVariantMap state() const;
    bool isPlaybackRequested() const {
        return playbackRequested;
    }
    bool isStreamingCacheActive() const;
    QJsonObject diagnosticState() const;
    void enableDiagnostics(bool enabled);
    void enableSpectrum(bool enabled);
    void setOutputPolicy(AudioOutputFormat::Policy policy);
    std::function<void(QJsonArray)> spectrumChanged;
    std::function<void(const QString &, const QJsonObject &)> diagnosticEvent;
#if defined(Q_OS_MACOS) || defined(Q_OS_IOS) || defined(Q_OS_WIN)
    bool prepareAppleTransition(const QUrl &next, bool offline, bool alternative, const QString &provider,
                                CacheOptions nextCacheOptions = {});
    void cancelAppleTransition();
    std::function<void()> appleTransitionCommitted;
#endif

  private:
    friend class AudioPlayerRegression;
#ifdef Q_OS_WIN
    friend class WindowsTransitionPlayer;
    bool allowWindowsTransitions = true;
    QString windowsProvider;
    bool windowsAlternative = false;
    void stopWindowsDecoder();
#endif
    class OutputFormatProbe;
    QMediaDevices devices;
    QAudioOutput output;
    AudioPcmOutput pcm;
    AudioOutputFormat::Policy outputPolicy = AudioOutputFormat::Policy::System;
    bool pcmEnabled = true; // 解码器直通回归开关；非 FFmpeg 后端也回退到原生 QAudioOutput。
    bool decoderThrottled = false;
    bool decoderEnded = false;
    QAudioFormat devicePreferred;
    void completePlayback();
    qint64 playbackPosition() const;
    std::unique_ptr<QMediaPlayer> player;
    std::unique_ptr<QAudioBufferOutput> decodedOutput;
    std::unique_ptr<HttpAudioStream> stream;
    std::shared_ptr<AudioCacheStore> audioCacheStore;
    LocalAudioCacheProxy *audioCacheProxy = nullptr;
    std::shared_ptr<AudioCacheSession> cacheSession;
    std::unique_ptr<AudioCacheDevice> cacheDevice;
    QString cacheProxyToken;
    AudioCachePin activeCachePin;
    struct PersistTaskGuard {
        std::mutex mutex;
        bool cancelled = false;
        QObject *receiver = nullptr;
        AudioPlayer *player = nullptr;
    };
    std::shared_ptr<PersistTaskGuard> persistGuard;
    void releaseAudioCacheSession();
    void startMediaSource(const QUrl &url, const CacheOptions &cacheOptions = {}, bool playlist = false);
    void releasePlayer();
    bool diagnosticsEnabled = false;
    QMetaObject::Connection decoderConnection;
    quint64 decoderObservation = 0;
    void observeDecodedBuffers();
    void clearSpectrum();
    AudioSpectrum spectrum;
    bool spectrumEnabled = false;
    QElapsedTimer spectrumClock;
    int sourceSerial = 0;
    int sourceKind = 0;
    int sourceProvider = 0;
    // 当前音源所属平台，用于按插件声明补齐媒体请求的 User-Agent。
    QString mediaProvider;
    int errorCode = 0;
    int backendFailureCategory = 0;
    int reportedHttpStatus = 0;
    qint64 decodedBuffers = 0;
    qint64 decodedBytes = 0;
    qint64 decodedFrames = 0;
    qint64 lastDecodedElapsedMs = -1;
    qint64 lastDecodedEndMs = -1;
    QAudioFormat decodedFormat;
    QElapsedTimer decodeClock;
    void diagnose(const QString &event);
    void diagnoseError(QMediaPlayer::Error code, const QString &message);
    std::function<void()> playbackChanged;
    std::function<QAudioDevice()> defaultOutput = QMediaDevices::defaultAudioOutput;
    // 探测函数的注入点：工作线程拿到的是副本，只接收设备 id 与默认标记。
    std::function<AudioOutputFormat::SystemFormat(const QByteArray &, bool)> readSystemOutputFormat =
        [](const QByteArray &deviceId, bool isDefault) {
            return AudioOutputFormat::systemFormat(deviceId, isDefault);
        };
    bool playbackRequested = false;
    bool outputUnavailable = false;
    qint64 lastPosition = 0;
    qint64 recoveryPosition = -1;
    QUrl pendingSource;
    int ended = 0;
    QString error;
    static void normalizeOutputLayout(const QAudioDevice &device);
    void restorePlaybackPosition();
    void createPlayer();
    void followDefaultOutput(bool refresh = false,
                             const AudioOutputFormat::SystemFormat *observedSystem = nullptr);
    void requestOutputFormatProbe();
    bool applyPendingOutputFormatObservation();
    QTimer playbackWatchdog;
    std::unique_ptr<OutputFormatProbe> outputFormatProbe;
    QElapsedTimer progressClock;
    QElapsedTimer outputFormatClock;
    bool pendingFailure = false;
    bool failureRecoverable = false;
    bool sourceEnded = false;
    void handleStreamFailure();
    void checkPlaybackHealth();
#if defined(Q_OS_MACOS) || defined(Q_OS_IOS) || defined(Q_OS_WIN)
    bool useApplePlayback = true; // Qt 输出回归使用独立的测试路径。
    bool hasNativePlayback() const;
    QUrl appleSource;
    std::unique_ptr<NativeTransitionPlayer> applePlayer;
    std::shared_ptr<const QString> appleAnalysisFile;
    struct AppleTransition;
    std::unique_ptr<AppleTransition> appleTransition;
    AudioOutputFormat::SystemFormat appleSystemFormat;
    void closeApplePlayback();
#ifndef Q_OS_WIN
    QUrl startAppleCachedSession(const QUrl &source, const CacheOptions &cacheOptions, const QString &provider,
                                 bool forTransition,
                                 std::shared_ptr<AudioCacheSession> &outSession, QString &outProxyToken);
#endif
    bool startApplePlayback(const QUrl &source, bool paused, CacheOptions cacheOptions = {});
    void checkApplePlayback();
    bool isApplePlaybackStoppedAtEnd() const;
    void resetAppleTransitionSchedule();
    void advanceAppleTransition();
    void updateAppleTransitionMix();
    void setAppleTransitionMix(double progress);
    void abandonAppleTransitionMix(bool outgoingEnded);
    void commitAppleTransition();
    void failApplePlayback();
    void controlApplePlayback(const QString &action, double value);
#endif
};
