#include "AppleHudGlass.h"
#include "Glyphs.h"
#include "Host.h"
#include "HudGlassSurface.h"
#include <QGuiApplication>
#include <QPainter>
#include <QWindow>
#include <QtMath>
#import <QuartzCore/QuartzCore.h>

#if defined(Q_OS_MACOS)
#import <AppKit/AppKit.h>
#elif defined(Q_OS_IOS)
#import <UIKit/UIKit.h>
#endif

#if (defined(Q_OS_MACOS) && __MAC_OS_X_VERSION_MAX_ALLOWED >= 260000) ||                                     \
    (defined(Q_OS_IOS) && __IPHONE_OS_VERSION_MAX_ALLOWED >= 260000)
#define RHINE_NATIVE_GLASS 1
#endif

#if RHINE_NATIVE_GLASS && defined(Q_OS_MACOS)
@interface RhineHudGlassOverlay : NSView
@end

@implementation RhineHudGlassOverlay
- (NSView *)hitTest:(NSPoint)point {
    (void)point;
    return nil;
}
@end
#endif

#if RHINE_NATIVE_GLASS
namespace {
#ifdef Q_OS_MACOS
using NativeView = NSView;
#else
using NativeView = UIView;
#endif

struct Panel {
    NativeView *container = nil;
    NativeView *glass = nil;
    CALayer *foreground = nil;
    QJsonArray commands;
    QList<qint64> images;
    QRectF bounds;
    double radius = 0;
    double pixelScale = 0;
    bool dark = false;
};

/** 创建同窗口玻璃容器，把 HUD 前景放进系统提供的内容视图。 */
void createPanel(Panel &panel, NativeView *target) {
#ifdef Q_OS_MACOS
    if (@available(macOS 26.0, *)) {
        auto *container = [[RhineHudGlassOverlay alloc] initWithFrame:NSZeroRect];
        auto *glass = [[NSGlassEffectView alloc] initWithFrame:NSZeroRect];
        auto *foreground = [[NSView alloc] initWithFrame:NSZeroRect];
        foreground.layer = [CALayer layer];
        foreground.wantsLayer = YES;
        glass.style = NSGlassEffectViewStyleRegular;
        glass.contentView = foreground;
        [container addSubview:glass];
        [target addSubview:container positioned:NSWindowAbove relativeTo:nil];
        panel.container = container;
        panel.glass = glass;
        panel.foreground = foreground.layer;
    }
#else
    if (@available(iOS 26.0, *)) {
        UIGlassEffect *effect = [UIGlassEffect effectWithStyle:UIGlassEffectStyleRegular];
        auto *glass = [[UIVisualEffectView alloc] initWithEffect:effect];
        glass.userInteractionEnabled = NO;
        glass.accessibilityElementsHidden = YES;
        auto *foreground = [[UIView alloc] initWithFrame:glass.contentView.bounds];
        foreground.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [glass.contentView addSubview:foreground];
        [target addSubview:glass];
        panel.container = glass;
        panel.glass = glass;
        panel.foreground = foreground.layer;
    }
#endif
    panel.foreground.masksToBounds = YES;
    panel.foreground.cornerCurve = kCACornerCurveContinuous;
}

void layoutPanel(Panel &panel, const QRectF &bounds, double radius, bool dark, NativeView *target) {
#ifdef Q_OS_MACOS
    if (@available(macOS 26.0, *)) {
        const auto y = target.isFlipped ? bounds.top() : NSHeight(target.bounds) - bounds.bottom();
        panel.container.frame = NSMakeRect(bounds.x(), y, bounds.width(), bounds.height());
        auto *glass = (NSGlassEffectView *)panel.glass;
        glass.frame = panel.container.bounds;
        glass.contentView.frame = glass.bounds;
        glass.appearance =
            [NSAppearance appearanceNamed:dark ? NSAppearanceNameDarkAqua : NSAppearanceNameAqua];
        glass.cornerRadius = radius;
    }
#else
    if (@available(iOS 26.0, *)) {
        auto *glass = (UIVisualEffectView *)panel.glass;
        glass.frame = CGRectMake(bounds.x(), bounds.y(), bounds.width(), bounds.height());
        glass.overrideUserInterfaceStyle = dark ? UIUserInterfaceStyleDark : UIUserInterfaceStyleLight;
        glass.cornerConfiguration =
            [UICornerConfiguration configurationWithRadius:[UICornerRadius fixedRadius:radius]];
    }
    (void)target;
#endif
    panel.foreground.cornerRadius = radius;
}

void updatePanel(Panel &panel, const HudGlassSurface &surface, bool dark, NativeView *target, double scale,
                 double dpr, Glyphs &glyphs, Host &host) {
    if (!target || surface.bounds.isEmpty() || surface.commands.isEmpty()) {
        [panel.container removeFromSuperview];
        panel = {};
        return;
    }
    if (!panel.container) {
        createPanel(panel, target);
    }

    const QRectF bounds(surface.bounds.topLeft() * scale, surface.bounds.size() * scale);
    const double radius = surface.cornerRadius * scale;
    const double pixelScale = scale * dpr;
    QList<qint64> images;
    for (const auto &value : surface.commands) {
        const auto command = value.toArray();
        const auto op = command.at(0).toString();
        if (op == "image" || op == "rounded-image") {
            images.append(host.image(command.at(1).toString()).cacheKey());
        }
    }
    const bool geometryChanged = bounds != panel.bounds || radius != panel.radius;
    const bool appearanceChanged = dark != panel.dark;
    if (geometryChanged || appearanceChanged) {
        layoutPanel(panel, bounds, radius, dark, target);
    }
    if (geometryChanged || appearanceChanged || pixelScale != panel.pixelScale ||
        surface.commands != panel.commands || images != panel.images) {
        const QSize size(qCeil(surface.bounds.width() * pixelScale),
                         qCeil(surface.bounds.height() * pixelScale));
        QImage image(size, QImage::Format_ARGB32_Premultiplied);
        image.fill(Qt::transparent);
        QPainter painter(&image);
        painter.scale(pixelScale, pixelScale);
        painter.translate(-surface.bounds.topLeft());
        glyphs.commands(painter, surface.commands, [&host](QString key) { return host.image(key); }, true);
        painter.end();
        if (CGImageRef pixels = image.toCGImage()) {
            panel.foreground.contentsScale = dpr;
            panel.foreground.contents = (__bridge id)pixels;
            CGImageRelease(pixels);
        }
    }
    panel.bounds = bounds;
    panel.radius = radius;
    panel.dark = dark;
    panel.pixelScale = pixelScale;
    panel.commands = surface.commands;
    panel.images = std::move(images);
}
} // namespace
#endif

struct AppleHudGlass::State {
#if RHINE_NATIVE_GLASS
    __weak NativeView *target = nil;
    Panel player;
    double dpr = 1;
#endif
};

AppleHudGlass::AppleHudGlass() : m_state(std::make_unique<State>()) {
}

AppleHudGlass::~AppleHudGlass() {
    clear();
}

bool AppleHudGlass::prepare(QWindow *window) {
#if RHINE_NATIVE_GLASS
#ifdef Q_OS_MACOS
    if (!__builtin_available(macOS 26.0, *)) {
        return false;
    }
    constexpr auto platform = "cocoa";
#else
    if (!__builtin_available(iOS 26.0, *)) {
        return false;
    }
    constexpr auto platform = "ios";
#endif
    // QWindow::winId() 在对应 Qt 平台插件中才是可挂载的原生视图。
    static const bool supportsWindow = QGuiApplication::platformName() == QLatin1String(platform) &&
                                       !QCoreApplication::arguments().contains("--capture");
    if (!supportsWindow || !window || !window->isExposed() || !window->handle()) {
        clear();
        return false;
    }
    NativeView *target = (__bridge NativeView *)reinterpret_cast<void *>(window->winId());
    if (target != m_state->target) {
        clear();
        m_state->target = target;
    }
    m_state->dpr = window->devicePixelRatio();
    return target.window != nil && CGRectGetHeight(target.bounds) > 0;
#else
    Q_UNUSED(window);
    return false;
#endif
}

void AppleHudGlass::clear() {
#if RHINE_NATIVE_GLASS
    [m_state->player.container removeFromSuperview];
    m_state->player = {};
    m_state->target = nil;
#endif
}

void AppleHudGlass::update(const HudGlassSurface &surface, bool dark, Glyphs &glyphs, Host &host) {
#if RHINE_NATIVE_GLASS
    NativeView *target = m_state->target;
    const double scale = CGRectGetHeight(target.bounds) / 1080.;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    updatePanel(m_state->player, surface, dark, target, scale, m_state->dpr, glyphs, host);
    [CATransaction commit];
#else
    Q_UNUSED(surface);
    Q_UNUSED(dark);
    Q_UNUSED(glyphs);
    Q_UNUSED(host);
#endif
}
