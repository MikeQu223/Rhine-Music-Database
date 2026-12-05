#include "AudioCacheDevice.h"

#include <utility>

AudioCacheDevice::AudioCacheDevice(std::shared_ptr<AudioCacheSession> session, QObject *parent)
    : QIODevice(parent), m_session(std::move(session)) {
    open(QIODevice::ReadOnly | QIODevice::Unbuffered);
}

AudioCacheDevice::~AudioCacheDevice() {
    cancel();
    close();
}

void AudioCacheDevice::cancel() {
    m_aborted.store(true);
}

bool AudioCacheDevice::isSequential() const {
    return !m_session || m_session->totalSize() < 0;
}

qint64 AudioCacheDevice::size() const {
    if (!m_session) {
        return 0;
    }
    return std::max<qint64>(0, m_session->totalSize());
}

qint64 AudioCacheDevice::pos() const {
    return m_cursor;
}

bool AudioCacheDevice::seek(qint64 position) {
    if (!m_session || position < 0) {
        return false;
    }
    const auto total = m_session->totalSize();
    if (total < 0 || position > total) {
        return false;
    }
    QIODevice::seek(position);
    m_cursor = position;
#ifdef Q_OS_LINUX
    // position == total 表示 EOF，不能再向源站请求这个偏移。
    if (position < total) {
        m_session->requestOffset(position);
    }
#else
    m_session->requestOffset(position);
#endif
    return true;
}

bool AudioCacheDevice::atEnd() const {
    if (!m_session) {
        return true;
    }
    const auto total = m_session->totalSize();
    return total >= 0 && m_cursor >= total;
}

qint64 AudioCacheDevice::bytesAvailable() const {
    if (!m_session) {
        return 0;
    }
    const auto total = m_session->totalSize();
    if (total >= 0) {
        return std::max<qint64>(0, total - m_cursor);
    }
    return QIODevice::bytesAvailable();
}

qint64 AudioCacheDevice::readData(char *data, qint64 maximum) {
    if (!m_session || m_aborted.load()) {
        return -1;
    }
    const auto count = m_session->readBlocking(m_cursor, data, maximum, &m_aborted);
    if (count > 0) {
        m_cursor += count;
    }
    return count;
}

qint64 AudioCacheDevice::writeData(const char *, qint64) {
    return -1;
}
