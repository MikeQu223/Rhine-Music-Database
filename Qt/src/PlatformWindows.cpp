#include "Host.h"
#include "AppIdentity.h"
#include "AppStorage.h"
#include <QDateTime>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QGuiApplication>
#include <QSaveFile>
#include <QScopeGuard>
#include <QUrl>
#include <QWindow>
#include <mutex>
#include <array>
#ifndef NOMINMAX
#define NOMINMAX
#endif
// Windows SDK 扩展头依赖基础类型；保留分组，避免格式化重新按字母排序。
#include <windows.h>

#include <shcore.h>
#include <shellapi.h>
#include <shlobj.h>
#include <propkey.h>
#include <propvarutil.h>
#include <roapi.h>
#include <systemmediatransportcontrolsinterop.h>
#include <wincrypt.h>
#include <winrt/Windows.Foundation.h>
#include <winrt/Windows.Media.h>
#include <winrt/Windows.Storage.Streams.h>

static QString credentialPath() {
    return AppStorage::dataDirectory() + "/account.dpapi";
}
QByteArray platformCredential() {
    QFile file(credentialPath());
    if (!file.open(QIODevice::ReadOnly)) {
        return {};
    }
    auto bytes = file.readAll();
    DATA_BLOB encrypted{DWORD(bytes.size()), reinterpret_cast<BYTE *>(bytes.data())}, plain{};
    // DPAPI 绑定当前 Windows 用户；账号文件不会以明文保存在项目或资源目录。
    if (!CryptUnprotectData(&encrypted, nullptr, nullptr, nullptr, nullptr, CRYPTPROTECT_UI_FORBIDDEN,
                            &plain)) {
        return {};
    }
    QByteArray result(reinterpret_cast<char *>(plain.pbData), plain.cbData);
    SecureZeroMemory(plain.pbData, plain.cbData);
    LocalFree(plain.pbData);
    return result;
}
QString platformSaveCredential(const QByteArray &bytes) {
    DATA_BLOB plain{DWORD(bytes.size()), reinterpret_cast<BYTE *>(const_cast<char *>(bytes.constData()))},
        encrypted{};
    if (!CryptProtectData(&plain, L"RHINE MUSIC DATABASE account", nullptr, nullptr, nullptr,
                          CRYPTPROTECT_UI_FORBIDDEN, &encrypted)) {
        return QStringLiteral("登录成功，但 Windows 凭据当前不可写");
    }
    QDir().mkpath(QFileInfo(credentialPath()).absolutePath());
    QSaveFile file(credentialPath());
    const bool saved =
        file.open(QIODevice::WriteOnly) &&
        file.write(reinterpret_cast<char *>(encrypted.pbData), encrypted.cbData) == encrypted.cbData &&
        file.commit();
    LocalFree(encrypted.pbData);
    return saved ? QString() : QStringLiteral("登录成功，但 Windows 凭据当前不可写");
}
void platformDeleteCredential() {
    QFile::remove(credentialPath());
}
void platformPlay(const QString &id, const QJsonObject &config, bool activate,
                  std::function<void(QString)> done) {
    auto payload = config["payload"].toString();
    payload.replace("{id}", id);
    const auto encoding = config["encoding"].toString();
    if (encoding == "base64") {
        payload = QString::fromLatin1(payload.toUtf8().toBase64());
    } else if (encoding == "percent") {
        payload = QString::fromLatin1(QUrl::toPercentEncoding(payload));
    }
    // 将协议交给 Windows Shell，不直接读取或修改注册表，也不自行解析启动命令。
    const auto url = config["scheme"].toString() + "://" + payload;
    SHELLEXECUTEINFOW info{};
    info.cbSize = sizeof(info);
    info.fMask = SEE_MASK_FLAG_NO_UI;
    info.lpVerb = L"open";
    info.lpFile = reinterpret_cast<LPCWSTR>(url.utf16());
    info.nShow = activate ? SW_SHOWNORMAL : SW_SHOWNOACTIVATE;
    if (ShellExecuteExW(&info)) {
        done(config["successMessage"].toString(QStringLiteral("已交给官方客户端")));
    } else if (GetLastError() == ERROR_NO_ASSOCIATION) {
        done(config["application"].toObject()["missingMessage"].toString(
            QStringLiteral("未安装或未注册官方客户端")));
    } else {
        done(config["failureMessage"].toString(QStringLiteral("交付失败")));
    }
}

namespace {
const std::wstring &applicationId() {
    static const auto id = QString::fromLatin1(AppIdentity::Id).toStdWString();
    return id;
}

void setApplicationId(IPropertyStore &store) {
    PROPVARIANT value{};
    winrt::check_hresult(InitPropVariantFromString(applicationId().c_str(), &value));
    const auto clear = qScopeGuard([&] { PropVariantClear(&value); });
    winrt::check_hresult(store.SetValue(PKEY_AppUserModel_ID, value));
}

using namespace winrt::Windows::Media;
using winrt::Windows::Storage::Streams::IRandomAccessStream;
using winrt::Windows::Storage::Streams::RandomAccessStreamReference;
SystemMediaTransportControls transport{nullptr};
winrt::event_token transportToken{};
bool transportApartment = false;
HWND transportWindow = nullptr;
std::mutex transportMutex;
std::function<void(QString, double)> transportAction;
QString transportCoverPath;
QDateTime transportCoverModified;
qint64 transportCoverSize = 0;

RandomAccessStreamReference mediaThumbnail(const QFileInfo &info) {
    // Host 会把封面缩放到 512 像素并编码为 PNG。
    constexpr qint64 maximumBytes = 4 * 1024 * 1024;
    if (info.size() <= 0 || info.size() > maximumBytes) {
        return nullptr;
    }
    QFile file(info.filePath());
    if (!file.open(QIODevice::ReadOnly)) {
        return nullptr;
    }
    const auto bytes = file.read(maximumBytes + 1);
    if (bytes.size() != info.size()) {
        return nullptr;
    }

    // 独立保存这一首的封面，系统可以在文件被下一首覆盖之后读取。
    winrt::com_ptr<IStream> copy;
    winrt::check_hresult(CreateStreamOnHGlobal(nullptr, TRUE, copy.put()));
    winrt::check_hresult(copy->Write(bytes.constData(), ULONG(bytes.size()), nullptr));
    winrt::check_hresult(copy->Seek({}, STREAM_SEEK_SET, nullptr));
    IRandomAccessStream stream{nullptr};
    winrt::check_hresult(CreateRandomAccessStreamOverStream(
        copy.get(), BSOS_DEFAULT, winrt::guid_of<IRandomAccessStream>(), winrt::put_abi(stream)));
    return RandomAccessStreamReference::CreateFromStream(stream);
}

void updateMediaThumbnail(const SystemMediaTransportControlsDisplayUpdater &display, const QString &path) {
    if (path.isEmpty() && transportCoverPath.isEmpty()) {
        return;
    }
    const QFileInfo info(path);
    const auto modified = info.lastModified();
    const auto size = info.size();
    if (path == transportCoverPath && modified == transportCoverModified && size == transportCoverSize) {
        return;
    }
    try {
        display.Thumbnail(nullptr);
        if (const auto thumbnail = mediaThumbnail(info)) {
            display.Thumbnail(thumbnail);
        }
        transportCoverPath = path;
        transportCoverModified = modified;
        transportCoverSize = size;
    } catch (const winrt::hresult_error &) {
        // 封面失败时仍上报曲目信息和播放进度。
    }
}
}
void platformSetApplicationIdentity() {
    SetCurrentProcessExplicitAppUserModelID(applicationId().c_str());
}

void platformRegisterMediaApplication(const QString &guiExecutable) {
    const QFileInfo gui(guiExecutable);
    if (!gui.isFile()) {
        return;
    }
    const auto apartment = CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
    if (FAILED(apartment) && apartment != RPC_E_CHANGED_MODE) {
        return;
    }
    const auto uninitialize = qScopeGuard([apartment] {
        if (SUCCEEDED(apartment)) {
            CoUninitialize();
        }
    });

    try {
        winrt::com_ptr<IShellItem> registered;
        if (SUCCEEDED(SHCreateItemInKnownFolder(FOLDERID_AppsFolder, 0, applicationId().c_str(),
                                                IID_PPV_ARGS(registered.put())))) {
            return;
        }
        PWSTR programs = nullptr;
        winrt::check_hresult(SHGetKnownFolderPath(FOLDERID_Programs, 0, nullptr, &programs));
        const auto freePrograms = qScopeGuard([programs] { CoTaskMemFree(programs); });
        const auto name = QString::fromLatin1(AppIdentity::DisplayName);
        const auto path = QDir(QString::fromWCharArray(programs)).filePath(name + ".lnk");
        const auto shortcut = QDir::toNativeSeparators(path).toStdWString();
        const bool exists = QFileInfo::exists(path);
        winrt::com_ptr<IShellLinkW> link;
        winrt::check_hresult(
            CoCreateInstance(CLSID_ShellLink, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(link.put())));
        const auto file = link.as<IPersistFile>();
        const auto store = link.as<IPropertyStore>();
        bool setTarget = true;
        if (exists) {
            winrt::check_hresult(file->Load(shortcut.c_str(), STGM_READWRITE));
            std::array<wchar_t, 32768> target{};
            winrt::check_hresult(link->GetPath(target.data(), int(target.size()), nullptr, 0));
            const QFileInfo current(QString::fromWCharArray(target.data()));
            PROPVARIANT id{};
            const auto clear = qScopeGuard([&] { PropVariantClear(&id); });
            winrt::check_hresult(store->GetValue(PKEY_AppUserModel_ID, &id));
            const bool ours = id.vt == VT_LPWSTR && id.pwszVal && applicationId() == id.pwszVal;
            if (ours && current.isFile()) {
                return;
            }
            if (!ours && current.fileName().compare(name + ".exe", Qt::CaseInsensitive) != 0 &&
                current.absoluteFilePath().compare(gui.absoluteFilePath(), Qt::CaseInsensitive) != 0) {
                return;
            }
            setTarget = !current.isFile();
        }
        if (setTarget) {
            const auto target = QDir::toNativeSeparators(gui.absoluteFilePath()).toStdWString();
            const auto directory = QDir::toNativeSeparators(gui.absolutePath()).toStdWString();
            winrt::check_hresult(link->SetPath(target.c_str()));
            winrt::check_hresult(link->SetWorkingDirectory(directory.c_str()));
            winrt::check_hresult(link->SetIconLocation(target.c_str(), 0));
        }
        setApplicationId(*store.get());
        winrt::check_hresult(store->Commit());
        winrt::check_hresult(file->Save(shortcut.c_str(), TRUE));
        // 开始菜单索引可能异步刷新，主动通知 Shell 重新读取快捷方式。
        SHChangeNotify(exists ? SHCNE_UPDATEITEM : SHCNE_CREATE, SHCNF_PATHW | SHCNF_FLUSH, shortcut.c_str(),
                       nullptr);
    } catch (const winrt::hresult_error &error) {
        qWarning() << "Windows media app registration failed:" << Qt::hex << uint32_t(error.code());
    }
}

void platformMediaCommands(std::function<void(QString, double)> callback) {
    {
        std::lock_guard guard(transportMutex);
        transportAction = std::move(callback);
    }
    if (transport && !transportAction) {
        try {
            transport.ButtonPressed(transportToken);
            transport.IsEnabled(false);
        } catch (const winrt::hresult_error &) {
            // 系统媒体服务可能已经断开，仍需清理本地会话。
        }
        transport = nullptr;
        transportCoverPath.clear();
    }
    if (!transportAction && transportWindow) {
        DestroyWindow(transportWindow);
        transportWindow = nullptr;
    }
    if (!transportAction && transportApartment) {
        RoUninitialize();
        transportApartment = false;
    }
}
void platformMediaInfo(QString title, QString artist, QString album, QVariantMap state,
                       const QString &coverPath) {
    // SMTC 要求本进程的顶层 HWND；后台使用不显示的原生窗口，不创建 Qt 场景或交换链。
    try {
        if (!transport) {
            if (title.isEmpty()) {
                return;
            }
            if (!transportApartment) {
                auto result = RoInitialize(RO_INIT_SINGLETHREADED);
                if (result == RPC_E_CHANGED_MODE) {
                    result = RoInitialize(RO_INIT_MULTITHREADED);
                }
                winrt::check_hresult(result);
                transportApartment = true;
            }
            if (!transportWindow) {
                transportWindow =
                    CreateWindowExW(WS_EX_TOOLWINDOW, L"STATIC", L"RHINE MUSIC DATABASE", WS_POPUP, 0, 0, 0,
                                    0, nullptr, nullptr, GetModuleHandleW(nullptr), nullptr);
            }
            if (!transportWindow) {
                return;
            }
            auto factory = winrt::get_activation_factory<SystemMediaTransportControls,
                                                         ISystemMediaTransportControlsInterop>();
            winrt::check_hresult(factory->GetForWindow(
                transportWindow, winrt::guid_of<SystemMediaTransportControls>(), winrt::put_abi(transport)));
            transport.IsPlayEnabled(true);
            transport.IsPauseEnabled(true);
            transport.IsNextEnabled(true);
            transport.IsPreviousEnabled(true);
            transportToken = transport.ButtonPressed(
                [](auto const &, SystemMediaTransportControlsButtonPressedEventArgs const &event) {
                    QString action;
                    switch (event.Button()) {
                    case SystemMediaTransportControlsButton::Play:
                        action = "resume";
                        break;
                    case SystemMediaTransportControlsButton::Pause:
                        action = "pause";
                        break;
                    case SystemMediaTransportControlsButton::Next:
                        action = "next";
                        break;
                    case SystemMediaTransportControlsButton::Previous:
                        action = "prev";
                        break;
                    default:
                        return;
                    }
                    std::function<void(QString, double)> callback;
                    {
                        std::lock_guard guard(transportMutex);
                        callback = transportAction;
                    }
                    if (callback) {
                        callback(action, 0.0);
                    }
                });
        }
        transport.IsEnabled(!title.isEmpty() && state.value("duration").toLongLong() > 0);
        transport.PlaybackStatus(title.isEmpty()                   ? MediaPlaybackStatus::Stopped
                                 : state.value("playing").toBool() ? MediaPlaybackStatus::Playing
                                                                   : MediaPlaybackStatus::Paused);
        auto display = transport.DisplayUpdater();
        display.Type(MediaPlaybackType::Music);
        auto music = display.MusicProperties();
        music.Title(winrt::hstring(title.toStdWString()));
        music.Artist(winrt::hstring(artist.toStdWString()));
        music.AlbumTitle(winrt::hstring(album.toStdWString()));
        updateMediaThumbnail(display, title.isEmpty() ? QString() : coverPath);
        display.Update();
        SystemMediaTransportControlsTimelineProperties timeline;
        timeline.StartTime(winrt::Windows::Foundation::TimeSpan{0});
        timeline.MinSeekTime(winrt::Windows::Foundation::TimeSpan{0});
        timeline.EndTime(winrt::Windows::Foundation::TimeSpan{state.value("duration").toLongLong() * 10000});
        timeline.MaxSeekTime(timeline.EndTime());
        timeline.Position(winrt::Windows::Foundation::TimeSpan{state.value("position").toLongLong() * 10000});
        transport.UpdateTimelineProperties(timeline);
    } catch (const winrt::hresult_error &) {
        // 系统媒体服务不可用时仍保留面板内播放。
    }
}
