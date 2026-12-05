#pragma once

#include <QHash>
#include <QString>
#include <algorithm>
#include <utility>

namespace RhineRender {

// A reusable atlas tile and a visible label have independent lifetimes.
class ArchiveTextReveal {
  public:
    static constexpr qint64 FadeMs = 240;
    static constexpr qint64 SpineBlankMs = 100;

    float update(quint64 id, const QString &text, quint64 frame, qint64 now, qint64 blankMs,
                 bool ready, int &startBudget) {
        auto it = m_visible.find({id, text});
        if (it == m_visible.end()) {
            it = m_visible.insert({id, text}, {frame, now, -1});
        }
        auto &label = it.value();
        label.lastSeen = frame;
        if (!ready) {
            return 0.f;
        }
        if (label.started < 0) {
            if (now - label.seen < blankMs || startBudget <= 0) {
                return 0.f;
            }
            label.started = now;
            --startBudget;
        }
        return std::clamp(float(now - label.started) / float(FadeMs), 0.f, 1.f);
    }

    void finishFrame(quint64 frame) {
        m_visible.removeIf([frame](const auto &entry) { return entry.value().lastSeen != frame; });
    }

    void clear() { m_visible.clear(); }

  private:
    struct Label {
        quint64 lastSeen;
        qint64 seen;
        qint64 started;
    };
    QHash<std::pair<quint64, QString>, Label> m_visible;
};

} // namespace RhineRender
