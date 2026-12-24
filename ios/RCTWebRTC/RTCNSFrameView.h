#include <TargetConditionals.h>
#if TARGET_OS_OSX
#import <AppKit/AppKit.h>
#import <WebRTC/RTCVideoRenderer.h>

NS_ASSUME_NONNULL_BEGIN

// macOS: в WebRTC от Jitsi для macOS нет RTCMTLNSVideoView (заголовок есть, класса в бинарнике нет).
// Этот вид рисует кадры сам: поверхность CVPixelBuffer (свою или из пула под I420) — содержимое своего слоя.
@interface RTCNSFrameView : NSView<RTCVideoRenderer>

@property(nonatomic, weak, nullable) id<RTCVideoViewDelegate> delegate;
// YES — заполнить вид с обрезкой (cover), NO — вписать целиком (contain)
@property(nonatomic) BOOL fill;
@property(nonatomic) BOOL mirror;

@end

NS_ASSUME_NONNULL_END
#endif
