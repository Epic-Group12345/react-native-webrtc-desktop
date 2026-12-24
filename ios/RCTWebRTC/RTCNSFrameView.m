#include <TargetConditionals.h>
#if TARGET_OS_OSX
#import <Accelerate/Accelerate.h>
#import <QuartzCore/QuartzCore.h>
#import <CoreVideo/CoreVideo.h>
#import <IOSurface/IOSurface.h>
#import <stdatomic.h>

#import <WebRTC/RTCCVPixelBuffer.h>
#import <WebRTC/RTCI420Buffer.h>
#import <WebRTC/RTCVideoFrame.h>
#import <WebRTC/RTCVideoFrameBuffer.h>

#import "RTCNSFrameView.h"

@implementation RTCNSFrameView {
    CALayer *_imageLayer;
    CGSize _frameSize;
    RTCVideoRotation _rotation;
    // Кадр ждёт главного потока: новые не копятся, пока он не показан
    atomic_bool _pending;
    vImage_YpCbCrToARGB _yuvInfo;
    // Буферы под I420-кадры: пул раздаёт их по кругу и не берёт тот, чью поверхность ещё показывает слой
    CVPixelBufferPoolRef _pool;
    size_t _poolWidth;
    size_t _poolHeight;
    // Показанный буфер: держим, пока слой рисует его поверхность
    CVPixelBufferRef _shown;
}

- (instancetype)initWithFrame:(NSRect)frameRect {
    if (self = [super initWithFrame:frameRect]) {
        self.wantsLayer = YES;
        self.layer.masksToBounds = YES;
        _imageLayer = [CALayer layer];
        _imageLayer.contentsGravity = kCAGravityResizeAspect;
        // Слой свой, не слой вида: AppKit не трогает его геометрию, поэтому отражение и поворот — здесь
        _imageLayer.actions = @{@"contents" : [NSNull null], @"bounds" : [NSNull null], @"position" : [NSNull null],
                                @"transform" : [NSNull null]};
        [self.layer addSublayer:_imageLayer];
        atomic_init(&_pending, false);

        // I420 в WebRTC — BT.601 видеодиапазона: libyuv переводит в него и из него, а цветовое
        // пространство в RTCVideoFrame не передаётся. Кадры CVPixelBuffer несут его в вложениях сами
        vImage_YpCbCrPixelRange range = {16, 128, 235, 240, 235, 16, 240, 16};
        vImageConvert_YpCbCrToARGB_GenerateConversion(kvImage_YpCbCrToARGBMatrix_ITU_R_601_4, &range, &_yuvInfo,
                                                      kvImage420Yp8_Cb8_Cr8, kvImageARGB8888, kvImageNoFlags);
    }
    return self;
}

- (void)dealloc {
    if (_pool) {
        CVPixelBufferPoolRelease(_pool);
    }
    if (_shown) {
        CVPixelBufferRelease(_shown);
    }
}

- (void)setFill:(BOOL)fill {
    _fill = fill;
    _imageLayer.contentsGravity = fill ? kCAGravityResizeAspectFill : kCAGravityResizeAspect;
}

- (void)setMirror:(BOOL)mirror {
    _mirror = mirror;
    [self layoutImageLayer];
}

- (void)layout {
    [super layout];
    [self layoutImageLayer];
}

- (void)layoutImageLayer {
    CGRect bounds = self.bounds;
    BOOL sideways = _rotation == RTCVideoRotation_90 || _rotation == RTCVideoRotation_270;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _imageLayer.bounds = sideways ? CGRectMake(0, 0, bounds.size.height, bounds.size.width) : bounds;
    _imageLayer.position = CGPointMake(CGRectGetMidX(bounds), CGRectGetMidY(bounds));
    CATransform3D t = CATransform3DMakeRotation(-(CGFloat)_rotation * M_PI / 180.0, 0, 0, 1);
    if (_mirror) {
        t = CATransform3DConcat(t, CATransform3DMakeScale(-1, 1, 1));
    }
    _imageLayer.transform = t;
    [CATransaction commit];
}

#pragma mark - RTCVideoRenderer

- (void)setSize:(CGSize)size {
}

- (void)renderFrame:(nullable RTCVideoFrame *)frame {
    if (!frame) {
        return;
    }
    bool expected = false;
    if (!atomic_compare_exchange_strong(&_pending, &expected, true)) {
        return;
    }
    // Вызывается из одного потока WebRTC за раз, поэтому пул без замков
    CVPixelBufferRef buffer = [self pixelBufferFromBuffer:frame.buffer];
    if (!buffer) {
        atomic_store(&_pending, false);
        return;
    }
    RTCVideoRotation rotation = frame.rotation;
    BOOL sideways = rotation == RTCVideoRotation_90 || rotation == RTCVideoRotation_270;
    CGSize size = sideways ? CGSizeMake(frame.height, frame.width) : CGSizeMake(frame.width, frame.height);
    __weak RTCNSFrameView *weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        RTCNSFrameView *view = weakSelf;
        if (view) {
            [view showBuffer:buffer rotation:rotation size:size];
            atomic_store(&view->_pending, false);
        }
        CVPixelBufferRelease(buffer);
    });
}

- (void)showBuffer:(CVPixelBufferRef)buffer rotation:(RTCVideoRotation)rotation size:(CGSize)size {
    IOSurfaceRef surface = CVPixelBufferGetIOSurface(buffer);
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _imageLayer.contents = (__bridge id)surface;
    [CATransaction commit];
    CVPixelBufferRetain(buffer);
    if (_shown) {
        CVPixelBufferRelease(_shown);
    }
    _shown = buffer;
    if (rotation != _rotation) {
        _rotation = rotation;
        [self layoutImageLayer];
    }
    if (!CGSizeEqualToSize(size, _frameSize)) {
        _frameSize = size;
        [self.delegate videoView:self didChangeVideoSize:size];
    }
}

#pragma mark - Кадр в буфер с поверхностью

// Кадр камеры и аппаратного декодера — CVPixelBuffer на IOSurface: слой рисует его как есть, без
// копий. Программные декодеры (VP8, VP9) дают I420 — он переводится в BGRA в буфер из пула.
// Результат — +1, освобождает вызывающий
- (nullable CVPixelBufferRef)pixelBufferFromBuffer:(id<RTCVideoFrameBuffer>)buffer {
    if ([buffer isKindOfClass:[RTCCVPixelBuffer class]]) {
        RTCCVPixelBuffer *cv = (RTCCVPixelBuffer *)buffer;
        BOOL whole = cv.cropX == 0 && cv.cropY == 0 && cv.cropWidth == cv.width && cv.cropHeight == cv.height &&
                     cv.width == (int)CVPixelBufferGetWidth(cv.pixelBuffer) &&
                     cv.height == (int)CVPixelBufferGetHeight(cv.pixelBuffer);
        if (whole && CVPixelBufferGetIOSurface(cv.pixelBuffer)) {
            return CVPixelBufferRetain(cv.pixelBuffer);
        }
    }
    id<RTCI420Buffer> i420 = [buffer toI420];
    int width = i420.width;
    int height = i420.height;
    if (width <= 0 || height <= 0 || ![self ensurePoolWidth:(size_t)width height:(size_t)height]) {
        return NULL;
    }
    CVPixelBufferRef out = NULL;
    if (CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, _pool, &out) != kCVReturnSuccess || !out) {
        return NULL;
    }
    CVPixelBufferLockBaseAddress(out, 0);
    vImage_Buffer y = {(void *)i420.dataY, (vImagePixelCount)height, (vImagePixelCount)width, (size_t)i420.strideY};
    vImage_Buffer cb = {(void *)i420.dataU, (vImagePixelCount)i420.chromaHeight, (vImagePixelCount)i420.chromaWidth,
                        (size_t)i420.strideU};
    vImage_Buffer cr = {(void *)i420.dataV, (vImagePixelCount)i420.chromaHeight, (vImagePixelCount)i420.chromaWidth,
                        (size_t)i420.strideV};
    vImage_Buffer dest = {CVPixelBufferGetBaseAddress(out), (vImagePixelCount)height, (vImagePixelCount)width,
                          CVPixelBufferGetBytesPerRow(out)};
    // ARGB → BGRA: порядок байт 32BGRA, родной для Core Animation
    const uint8_t permute[4] = {3, 2, 1, 0};
    vImage_Error error =
        vImageConvert_420Yp8_Cb8_Cr8ToARGB8888(&y, &cb, &cr, &dest, &_yuvInfo, permute, 255, kvImageNoFlags);
    CVPixelBufferUnlockBaseAddress(out, 0);
    if (error != kvImageNoError) {
        CVPixelBufferRelease(out);
        return NULL;
    }
    return out;
}

- (BOOL)ensurePoolWidth:(size_t)width height:(size_t)height {
    if (_pool && _poolWidth == width && _poolHeight == height) {
        return YES;
    }
    if (_pool) {
        CVPixelBufferPoolRelease(_pool);
        _pool = NULL;
    }
    NSDictionary *attributes = @{
        (id)kCVPixelBufferPixelFormatTypeKey : @(kCVPixelFormatType_32BGRA),
        (id)kCVPixelBufferWidthKey : @(width),
        (id)kCVPixelBufferHeightKey : @(height),
        (id)kCVPixelBufferIOSurfacePropertiesKey : @{},
    };
    if (CVPixelBufferPoolCreate(kCFAllocatorDefault, NULL, (__bridge CFDictionaryRef)attributes, &_pool) !=
        kCVReturnSuccess) {
        _pool = NULL;
        return NO;
    }
    _poolWidth = width;
    _poolHeight = height;
    return YES;
}

@end
#endif
