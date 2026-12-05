#include "GlobalShortcuts.h"
#include "Host.h"
#include "PlatformFeatures.h"
#include <QCoreApplication>
#include <QEvent>
#include <QJsonDocument>
#include <QJsonObject>
#include <QKeyEvent>
#include <QScopedValueRollback>
#include <QTimer>
#include <algorithm>

#if !defined(Q_OS_WIN) && !defined(Q_OS_MACOS)
std::unique_ptr<GlobalShortcutBackend> createGlobalShortcutBackend(std::function<void(int)>) {
    return {};
}
#endif

namespace {
constexpr auto ArchivePreference = "archive-shortcuts";
constexpr auto GlobalPreference = "global-shortcuts";
constexpr auto GlobalEnabledPreference = "global-shortcuts-enabled";

bool arrowKey(Qt::Key key) {
    return key == Qt::Key_Up || key == Qt::Key_Down || key == Qt::Key_Left || key == Qt::Key_Right;
}

bool supportedKey(Qt::Key key) {
    return (key >= Qt::Key_A && key <= Qt::Key_Z) || (key >= Qt::Key_0 && key <= Qt::Key_9) ||
           (key >= Qt::Key_F1 && key <= Qt::Key_F20) || key == Qt::Key_Space || arrowKey(key) ||
           key == Qt::Key_Home || key == Qt::Key_End || key == Qt::Key_PageUp || key == Qt::Key_PageDown;
}

QKeyCombination normalizedLocalCombination(QKeyCombination combination) {
    if (combination.key() != Qt::Key_Return && combination.key() != Qt::Key_Enter) {
        return combination;
    }
    auto modifiers = combination.keyboardModifiers();
    modifiers.setFlag(Qt::KeypadModifier, false);
    return QKeyCombination(modifiers, Qt::Key_Enter);
}

QString normalizedLocalSequence(const QString &text) {
    const auto sequence = QKeySequence::fromString(text, QKeySequence::PortableText);
    if (sequence.count() != 1) {
        return {};
    }
    const auto combination = normalizedLocalCombination(sequence[0]);
    const auto key = combination.key();
    const auto modifiers = combination.keyboardModifiers();
    if ((!supportedKey(key) && key != Qt::Key_Enter) ||
        (modifiers & ~(Qt::ControlModifier | Qt::AltModifier | Qt::ShiftModifier | Qt::MetaModifier))) {
        return {};
    }
    if (modifiers == Qt::NoModifier &&
        (arrowKey(key) || key == Qt::Key_PageUp || key == Qt::Key_PageDown || key == Qt::Key_Space ||
         key == Qt::Key_F10 || key == Qt::Key_F11)) {
        return {};
    }
#ifdef Q_OS_MACOS
    if (modifiers == Qt::AltModifier && (key == Qt::Key_Up || key == Qt::Key_Down)) {
        return {};
    }
#endif
    return QKeySequence(combination).toString(QKeySequence::PortableText);
}
} // namespace

const QVector<GlobalShortcuts::Action> &GlobalShortcuts::actions() {
    static const QVector<Action> values{{"toggle", "播放 / 暂停", "Ctrl+Alt+Space"},
                                        {"prev", "上一首", "Ctrl+Alt+Left"},
                                        {"next", "下一首", "Ctrl+Alt+Right"},
                                        {"volume-up", "音量加", "Ctrl+Alt+Up"},
                                        {"volume-down", "音量减", "Ctrl+Alt+Down"},
                                        {"like", "喜欢 / 取消喜欢", "Ctrl+Alt+L"},
                                        {"lyrics", "打开 / 关闭桌面歌词", "Ctrl+Alt+R"},
                                        {"window", "显示 / 隐藏主窗口", "Ctrl+Alt+M"},
                                        {"archive-play", "播放选中歌曲", "Enter", true},
                                        {"archive-append", "追加到播放队列", "Shift+Enter", true},
                                        {"archive-next", "下一首播放", "Alt+Enter", true}};
    return values;
}
bool GlobalShortcuts::valid(const QKeySequence &sequence) {
    if (sequence.isEmpty()) {
        return true;
    }
    if (sequence.count() != 1) {
        return false;
    }
    const auto combination = sequence[0];
    const auto modifiers = combination.keyboardModifiers();
    const auto key = combination.key();
    return supportedKey(key) && (modifiers & (Qt::ControlModifier | Qt::AltModifier | Qt::MetaModifier)) &&
           !(modifiers & ~(Qt::ControlModifier | Qt::AltModifier | Qt::ShiftModifier | Qt::MetaModifier));
}
QString GlobalShortcuts::normalize(const QString &text) {
    if (text.isEmpty()) {
        return {};
    }
    const auto sequence = QKeySequence::fromString(text, QKeySequence::PortableText);
    return valid(sequence) && !sequence.isEmpty() ? sequence.toString(QKeySequence::PortableText) : QString();
}
GlobalShortcuts::GlobalShortcuts(Host *host, QObject *parent, std::unique_ptr<GlobalShortcutBackend> backend)
    : QObject(parent), m_host(host), m_backend(std::move(backend)) {
    if (!m_backend && PlatformFeatures::GlobalShortcuts && !host->offline) {
        m_backend = createGlobalShortcutBackend([this](int id) {
            QMetaObject::invokeMethod(
                this,
                [this, id] {
                    if (m_enabled && m_recording.isEmpty() && !m_waitingRelease && id >= 0 &&
                        id < actions().size() && !actions()[id].local) {
                        emit activated(actions()[id].id);
                    }
                },
                Qt::QueuedConnection);
        });
    }
    reload();
    QCoreApplication::instance()->installEventFilter(this);
    connect(host, &Host::preferenceChanged, this, [this](const QString &key, const QString &) {
        if (!m_writing && (key == GlobalPreference || key == GlobalEnabledPreference || key == ArchivePreference)) {
            reload();
        }
    });
}
GlobalShortcuts::~GlobalShortcuts() {
    QCoreApplication::instance()->removeEventFilter(this);
}
void GlobalShortcuts::reload() {
    const auto global = QJsonDocument::fromJson(m_host->preference(GlobalPreference).toUtf8()).object();
    const auto local = QJsonDocument::fromJson(m_host->preference(ArchivePreference).toUtf8()).object();
    m_bindings.clear();
    for (const auto &action : actions()) {
        const auto value = (action.local ? local : global).value(action.id);
        const auto text = value.toString();
        const auto normalized = action.local ? normalizedLocalSequence(text) : normalize(text);
        m_bindings[action.id] = value.isString() && (text.isEmpty() || !normalized.isEmpty())
                                    ? normalized : action.defaultSequence;
    }
    m_enabled = PlatformFeatures::GlobalShortcuts && m_host->preference(GlobalEnabledPreference) == "on";
    apply();
    emit changed();
}
void GlobalShortcuts::apply() {
    m_errors.clear();
    if (!m_backend) {
        return;
    }
    m_backend->clear();
    if (!m_enabled || !m_recording.isEmpty() || m_waitingRelease) {
        return;
    }
    QMap<QString, QString> used;
    for (const auto &action : actions()) {
        const auto value = m_bindings.value(action.id);
        if (action.local && !value.isEmpty()) {
            used.insert(value, action.label);
        }
    }
    for (int i = 0; i < actions().size(); ++i) {
        const auto &action = actions()[i];
        const auto value = m_bindings.value(action.id);
        if (action.local || value.isEmpty()) {
            continue;
        }
        if (used.contains(value)) {
            m_errors[action.id] = "与“" + used.value(value) + "”重复";
        } else {
            used.insert(value, action.label);
            const auto result =
                m_backend->add(i, QKeySequence::fromString(value, QKeySequence::PortableText));
            if (!result.isEmpty()) {
                m_errors[action.id] = result;
            }
        }
    }
}
QString GlobalShortcuts::binding(const QString &id, QKeySequence::SequenceFormat format) const {
    return QKeySequence::fromString(m_bindings.value(id), QKeySequence::PortableText).toString(format);
}
bool GlobalShortcuts::archivePlayUsesEnter() const {
    return m_bindings.value("archive-play") == "Enter";
}
QString GlobalShortcuts::localAction(QKeyCombination combination) const {
    if (!m_recording.isEmpty() || m_waitingRelease) {
        return {};
    }
    const auto sequence = QKeySequence(normalizedLocalCombination(combination)).toString(QKeySequence::PortableText);
    if (sequence.isEmpty()) {
        return {};
    }
    for (const auto &action : actions()) {
        if (action.local && m_bindings.value(action.id) == sequence) {
            return action.id;
        }
    }
    return {};
}
void GlobalShortcuts::save(std::optional<bool> local) {
    QScopedValueRollback writing(m_writing, true);
    QJsonObject globalBindings, localBindings;
    for (const auto &action : actions()) {
        (action.local ? localBindings : globalBindings)[action.id] = m_bindings.value(action.id);
    }
    if (local != true) {
        m_host->setPreference(GlobalPreference,
                              QString::fromUtf8(QJsonDocument(globalBindings).toJson(QJsonDocument::Compact)));
        m_host->setPreference(GlobalEnabledPreference, m_enabled ? "on" : "off");
    }
    if (local != false) {
        m_host->setPreference(ArchivePreference,
                              QString::fromUtf8(QJsonDocument(localBindings).toJson(QJsonDocument::Compact)));
    }
    emit changed();
}
void GlobalShortcuts::setEnabled(bool enabled) {
    cancelRecording();
    m_enabled = PlatformFeatures::GlobalShortcuts && enabled;
    apply();
    save(false);
}
bool GlobalShortcuts::setBinding(const QString &id, const QString &text) {
    const auto &available = actions();
    const auto setting = std::find_if(available.cbegin(), available.cend(), [&id](const auto &action) {
        return action.id == id;
    });
    if (setting == available.cend()) {
        return false;
    }
    const auto normalized = setting->local ? normalizedLocalSequence(text) : normalize(text);
    if (!text.isEmpty() && normalized.isEmpty()) {
        const auto sequence = QKeySequence::fromString(text, QKeySequence::PortableText);
        if (sequence.count() == 1 && sequence[0].keyboardModifiers() == Qt::NoModifier &&
            arrowKey(sequence[0].key())) {
            m_message = QStringLiteral("方向键用于切歌和切换专辑，可在播放设置中调整操作");
        } else if (setting->local) {
            m_message = QStringLiteral("请选择 Enter、字母、数字或其他未保留的按键");
        } else {
            m_message = "请组合 Ctrl / Alt / Command 等修饰键与字母、数字、方向键、空格或 F1–F20";
        }
        emit changed();
        return false;
    }
    for (const auto &action : actions()) {
        if (action.id != id && !normalized.isEmpty() && m_bindings.value(action.id) == normalized) {
            m_message = "此快捷键已用于“" + action.label + "”";
            emit changed();
            return false;
        }
    }
    const auto previous = m_bindings.value(id);
    m_bindings[id] = normalized;
    const auto recording = m_recording;
    m_recording.clear();
    apply();
    const auto registrationError = m_errors.value(id);
    if (!registrationError.isEmpty()) {
        m_bindings[id] = previous;
        m_recording = recording;
        apply();
        m_message = registrationError + "；原绑定已保留";
        emit changed();
        return false;
    }
    m_message.clear();
    save(setting->local);
    return true;
}
void GlobalShortcuts::beginRecording(const QString &id) {
    if (!m_bindings.contains(id)) {
        return;
    }
    m_waitingRelease = false;
    m_recording = id;
    m_message.clear();
    apply();
    emit changed();
}
void GlobalShortcuts::cancelRecording() {
    m_recording.clear();
    m_message.clear();
    m_waitingRelease = false;
    apply();
    emit changed();
}
void GlobalShortcuts::restoreDefaults(std::optional<bool> local) {
    cancelRecording();
    for (const auto &action : actions()) {
        if (!local || action.local == *local) {
            m_bindings[action.id] = action.defaultSequence;
        }
    }
    apply();
    save(local);
}
bool GlobalShortcuts::eventFilter(QObject *, QEvent *event) {
    if (event->type() == QEvent::ApplicationDeactivate && (!m_recording.isEmpty() || m_waitingRelease)) {
        cancelRecording();
        return false;
    }
    if (m_waitingRelease && event->type() == QEvent::KeyRelease) {
        m_waitingRelease = false;
        apply();
        emit changed();
        return true;
    }
    if (m_recording.isEmpty()) {
        return false;
    }
    if (event->type() == QEvent::ShortcutOverride) {
        event->accept();
        return true;
    }
    if (event->type() != QEvent::KeyPress && event->type() != QEvent::KeyRelease) {
        return false;
    }
    const auto *key = static_cast<QKeyEvent *>(event);
    if (event->type() == QEvent::KeyRelease || key->isAutoRepeat()) {
        return true;
    }
    if (key->key() == Qt::Key_Escape) {
        cancelRecording();
        return true;
    }
    if (key->key() == Qt::Key_Control || key->key() == Qt::Key_Shift || key->key() == Qt::Key_Alt ||
        key->key() == Qt::Key_Meta) {
        return true;
    }
    const bool clear = (key->key() == Qt::Key_Backspace || key->key() == Qt::Key_Delete) &&
                       key->modifiers() == Qt::NoModifier;
    const auto sequence = clear ? QString()
                                : QKeySequence(QKeyCombination(key->modifiers(), Qt::Key(key->key())))
                                      .toString(QKeySequence::PortableText);
    const auto action = m_recording;
    if (setBinding(action, sequence)) {
        m_waitingRelease = true;
        if (m_backend) {
            m_backend->clear();
        }
    }
    return true;
}
