#include "AppleHudGlass.h"
#include "Glyphs.h"
#include "Host.h"
#include "HudGlassSurface.h"
#include <QGuiApplication>
#include <QJsonObject>
#include <QPainter>
#include <QWindow>
#include <QtMath>
#import <QuartzCore/QuartzCore.h>
#if defined(Q_OS_MACOS)
#import <AppKit/AppKit.h>
#elif defined(Q_OS_IOS)
#import <UIKit/UIKit.h>
#endif

#if (defined(Q_OS_MACOS) && __MAC_OS_X_VERSION_MAX_ALLOWED >= 260000) || \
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
    CALayer *progress = nil;
    QRectF progressBounds;
    QJsonArray progressCommands;
    QJsonArray commands;
    QList<qint64> images;
    QList<QRectF> inputRegions;
    QRectF bounds;
    double radius = 0;
    double pixelScale = 0;
    double inputMaskScale = 0;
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
        auto *effect = [UIGlassEffect effectWithStyle:UIGlassEffectStyleRegular];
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
    Q_UNUSED(target);
#endif
    panel.foreground.cornerRadius = radius;
}

// QML 保留文本输入、系统输入法和焦点。遮罩只为这些前景控件让出显示区域。
QList<QRectF> pageInputRegions(const QJsonObject &state, const QRectF &bounds) {
    QList<QRectF> regions;
    const auto add = [&](QRectF area) {
        area = area.intersected(bounds);
        if (!area.isEmpty()) {
            regions.append(area.translated(-bounds.topLeft()));
        }
    };
    const auto modal = state["modal"].toString();
    const auto settings = state["settingsSearchRect"].toObject();
    add({settings["x"].toDouble(), settings["y"].toDouble(), settings["width"].toDouble(),
         settings["height"].toDouble()});
    const bool playlistSearch = state["playlistSearchActive"].toBool();
    const double x = state["inputX"].toDouble();
    const double width = state["inputWidth"].toDouble();
    const double offset = state["modalOffset"].toDouble();
    if (modal == "search" || modal == "saved" || playlistSearch) {
        // 横屏搜索条左侧刻度和顶部说明仍由面板绘制。
        const double left = playlistSearch ? 0. : 3.;
        const double top = playlistSearch ? 0. : 12.;
        add({x + left, state["inputY"].toDouble(302.) + (playlistSearch ? 0. : offset) + top,
             width - left, state["inputHeight"].toDouble(54.) - top});
    }
    const bool phoneLogin = modal == "login" && state["loginMethod"] == "phone";
    if (phoneLogin || modal == "playlist-form") {
        const double accountTop = 430. + offset;
        const double buttonWidth = 170.;
        // 与 Overlay.qml 的手机号输入框和验证码按钮对齐，保留两者之间的玻璃。
        add({x, accountTop, phoneLogin ? width - 180. : width, 55.});
        if (phoneLogin) {
            add({x + width - buttonWidth, accountTop, buttonWidth, 55.});
            add({x, 541. + offset, width, 55.});
        }
        add({x + width - buttonWidth, (phoneLogin ? 611. : 530.) + offset, buttonWidth, 36.});
    }
    return regions;
}

void layoutInputMask(Panel &panel, const QSizeF &size, double scale, const QList<QRectF> &regions) {
#ifdef Q_OS_MACOS
    if (regions.isEmpty()) {
        panel.container.layer.mask = nil;
        return;
    }
    panel.container.wantsLayer = YES;
    const CGRect frame = CGRectMake(0, 0, size.width(), size.height());
    const auto path = CGPathCreateMutable();
    CGPathAddRect(path, nullptr, frame);
    for (const auto &r : regions) {
        const double y = panel.container.isFlipped ? r.y() * scale : size.height() - r.bottom() * scale;
        CGPathAddRect(path, nullptr, CGRectMake(r.x() * scale, y, r.width() * scale, r.height() * scale));
    }
    auto *mask = [CAShapeLayer layer];
    mask.frame = frame;
    mask.fillRule = kCAFillRuleEvenOdd;
    mask.path = path;
    CGPathRelease(path);
    panel.container.layer.mask = mask;
#else
    if (regions.isEmpty()) {
        panel.glass.maskView = nil;
        return;
    }
    const CGRect frame = CGRectMake(0, 0, size.width(), size.height());
    auto *format = [UIGraphicsImageRendererFormat defaultFormat];
    format.scale = 1.;
    auto *renderer = [[UIGraphicsImageRenderer alloc] initWithBounds:frame format:format];
    UIImage *image = [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
        [UIColor.whiteColor setFill];
        [context fillRect:frame];
        for (const auto &region : regions) {
            CGContextClearRect(context.CGContext, CGRectMake(region.x() * scale, region.y() * scale,
                                                            region.width() * scale, region.height() * scale));
        }
    }];
    panel.glass.maskView = [[UIImageView alloc] initWithImage:image];
#endif
}

void paintContent(CALayer *layer, const QRectF &bounds, const QJsonArray &commands, double pixelScale,
                  double dpr, Glyphs &glyphs, Host &host) {
    const QSize size(qCeil(bounds.width() * pixelScale), qCeil(bounds.height() * pixelScale));
    QImage image(size, QImage::Format_ARGB32_Premultiplied);
    image.fill(Qt::transparent);
    QPainter painter(&image);
    painter.scale(pixelScale, pixelScale);
    painter.translate(-bounds.topLeft());
    glyphs.commands(painter, commands, [&host](QString key) { return host.image(key); }, true);
    painter.end();
    if (CGImageRef pixels = image.toCGImage()) {
        layer.contentsScale = dpr;
        layer.contents = (__bridge id)pixels;
        CGImageRelease(pixels);
    }
}

void updatePanel(Panel &panel, const HudGlassSurface &surface, bool dark, NativeView *target, double scale,
                 double dpr, Glyphs &glyphs, Host &host, const QList<QRectF> &inputRegions = {}) {
    if (!target || surface.bounds.isEmpty() || surface.commands.isEmpty()) {
        [panel.container removeFromSuperview];
        panel = {};
        return;
    }
    if (!panel.container) {
        createPanel(panel, target);
    }
#ifdef Q_OS_MACOS
    if (panel.container.alphaValue != surface.opacity) {
        panel.container.alphaValue = surface.opacity;
    }
#else
    if (panel.container.alpha != surface.opacity) {
        panel.container.alpha = surface.opacity;
    }
#endif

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
    if (inputRegions != panel.inputRegions ||
        (!inputRegions.isEmpty() && (bounds.size() != panel.bounds.size() || scale != panel.inputMaskScale))) {
        layoutInputMask(panel, bounds.size(), scale, inputRegions);
        panel.inputRegions = inputRegions;
        panel.inputMaskScale = scale;
    }
    if (geometryChanged || appearanceChanged || pixelScale != panel.pixelScale ||
        surface.commands != panel.commands || images != panel.images) {
        paintContent(panel.foreground, surface.bounds, surface.commands, pixelScale, dpr, glyphs, host);
    }
    if (surface.progressBounds.isEmpty()) {
        [panel.progress removeFromSuperlayer];
        panel.progress = nil;
    } else if (!panel.progress || geometryChanged || pixelScale != panel.pixelScale ||
               surface.progressBounds != panel.progressBounds || surface.progressCommands != panel.progressCommands) {
        if (!panel.progress) {
            panel.progress = [CALayer layer];
            [panel.foreground addSublayer:panel.progress];
        }
        // 进度子层与主前景等高，macOS 和 iOS 使用同一个原点。
        const auto &area = surface.progressBounds;
        panel.progress.frame = CGRectMake((area.left() - surface.bounds.left()) * scale, 0.,
                                          area.width() * scale, area.height() * scale);
        paintContent(panel.progress, area, surface.progressCommands, pixelScale, dpr, glyphs, host);
    }
    panel.progressBounds = surface.progressBounds;
    panel.progressCommands = surface.progressCommands;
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
    Panel page;
    Panel player;
    Panel feedback;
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
    const auto bounds = target.bounds;
    return target.window != nil && CGRectGetHeight(bounds) > 0 &&
           CGRectGetWidth(bounds) > CGRectGetHeight(bounds);
#else
    Q_UNUSED(window);
    return false;
#endif
}

void AppleHudGlass::clear() {
#if RHINE_NATIVE_GLASS
    [m_state->page.container removeFromSuperview];
    [m_state->player.container removeFromSuperview];
    [m_state->feedback.container removeFromSuperview];
    m_state->page = {};
    m_state->player = {};
    m_state->feedback = {};
    m_state->target = nil;
#endif
}

void AppleHudGlass::update(const HudGlassSurface &page, const HudGlassSurface &player,
                           const HudGlassSurface &feedback, const QJsonObject &state, Glyphs &glyphs,
                           Host &host) {
#if RHINE_NATIVE_GLASS
    NativeView *target = m_state->target;
    const double scale = CGRectGetHeight(target.bounds) / 1080.;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    const bool dark = state["dark"].toBool();
    updatePanel(m_state->page, page, dark, target, scale, m_state->dpr, glyphs, host,
                page.bounds.isEmpty() ? QList<QRectF>{} : pageInputRegions(state, page.bounds));
    updatePanel(m_state->player, player, dark, target, scale, m_state->dpr, glyphs, host);
    updatePanel(m_state->feedback, feedback, dark, target, scale, m_state->dpr, glyphs, host);
    [CATransaction commit];
#else
    Q_UNUSED(page);
    Q_UNUSED(player);
    Q_UNUSED(feedback);
    Q_UNUSED(state);
    Q_UNUSED(glyphs);
    Q_UNUSED(host);
#endif
}
