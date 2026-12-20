/**
 * @file src/platform/macos/sc_capture.h
 * @brief Declarations for ScreenCaptureKit-based display capture on macOS.
 *
 * Adapted from LizardByte/Sunshine (#5511, #6160, #6214). Differences with upstream:
 * every wait has a time limit, stopCapture returns only when no callback can run anymore,
 * the shareable content is read when the capture starts, and there is no AVFoundation fallback.
 */
#pragma once

// platform includes
#import <AppKit/AppKit.h>
#import <CoreMedia/CoreMedia.h>
#import <CoreVideo/CoreVideo.h>
#import <ScreenCaptureKit/ScreenCaptureKit.h>

/**
 * @brief Check whether a window is the macOS privacy indicator.
 *
 * While a screen or audio recording runs, macOS draws a dot in the corner of every display, as a
 * WindowServer window titled "StatusIndicator" with no owning bundle. It is excluded from the capture.
 *
 * @param title Window title.
 * @param bundle_identifier Bundle identifier of the window's owning application, or nil.
 * @return `YES` for the privacy indicator.
 */
BOOL SCIsPrivacyIndicatorWindow(NSString *title, NSString *bundle_identifier);

/**
 * @brief ScreenCaptureKit display capture controller used by the macOS backend.
 *
 * Frames are delivered by an SCStream and latched into a single latest-wins slot. Delivery
 * reliability depends on the configuration (matching OBS's): `minimumFrameInterval` must sit
 * ~10% below the target interval or frames get suppressed by clock beating, the pipeline must hold
 * well fewer sample buffers at once than `queueDepth` (capped at 8 by the API) or WindowServer
 * stalls delivery, and frames must never be filtered by SCFrameStatus.
 *
 * Unlike AVCaptureScreenInput, it does not need an OpenGL context, which macOS refuses to create
 * for a virtual display while the lid is closed.
 *
 * captureVideoWithCursor:, updateCursorVisibility:, copyLatestSampleBuffer and stopCapture must be called from one thread.
 * The owner must call stopCapture before its last release.
 */
API_AVAILABLE(macos(14.0))
@interface SCCapture: NSObject <SCStreamDelegate, SCStreamOutput>

#define kMaxDisplays 32

@property (nonatomic, assign) CGDirectDisplayID displayID;
@property (nonatomic, assign) int frameRate;
@property (nonatomic, assign) OSType pixelFormat;
// Capture in HDR (BT.2100 PQ) instead of SDR. Set it before captureVideoWithCursor:. Ignored before macOS 15.
// Turned off by the capture if macOS rejects it.
@property (nonatomic, assign) BOOL hdr;
@property (nonatomic, assign) int frameWidth;
@property (nonatomic, assign) int frameHeight;

@property (nonatomic, strong) SCContentFilter *contentFilter;
@property (nonatomic, strong) SCStreamConfiguration *streamConfiguration;
// Running stream, or nil when stopped.
@property (nonatomic, strong) SCStream *stream;

// Signalled when a new frame is available or the stream fails. Valid from captureVideoWithCursor: until stopCapture.
@property (nonatomic, assign) dispatch_semaphore_t frameSignal;
@property (nonatomic, assign) BOOL stopping;
// True if the stream stopped by itself or rejected a configuration change. Written from other queues, so it is atomic.
@property (atomic, assign) BOOL streamFailed;
// Latest frame not consumed yet, or NULL.
@property (nonatomic, assign) CMSampleBufferRef latestSampleBuffer;

/**
 * @brief Enumerate active displays.
 * @return Array of dictionaries with the keys `id`, `name` (the ID as text) and `displayName`.
 */
+ (NSArray<NSDictionary *> *)displayNames;
/**
 * @brief Localized name of a display. Never nil.
 */
+ (NSString *)getDisplayName:(CGDirectDisplayID)displayID;

/**
 * @brief Prepare the capture of a display. Does not contact ScreenCaptureKit.
 * @return Initialized instance, or nil if the display does not exist anymore.
 */
- (instancetype)initWithDisplay:(CGDirectDisplayID)displayID frameRate:(int)frameRate;

- (void)setFrameWidth:(int)frameWidth frameHeight:(int)frameHeight;

/**
 * @brief Create, configure and start the capture stream. Waits for macOS a limited time.
 *
 * If macOS rejects the 10-bit format, the capture falls back to 8-bit and the session goes on.
 * If macOS rejects HDR, the capture falls back to SDR first.
 *
 * @param visible Whether to capture the cursor initially.
 * @return `YES` when frames may be expected.
 */
- (BOOL)captureVideoWithCursor:(BOOL)visible;
/**
 * @brief Apply the cursor visibility to the running stream, only if it changed.
 */
- (void)updateCursorVisibility:(BOOL)visible;
/**
 * @brief Take ownership of the most recent frame.
 * @return Retained sample buffer, or NULL when there is no new frame.
 */
- (CMSampleBufferRef)copyLatestSampleBuffer CF_RETURNS_RETAINED;
/**
 * @brief Stop the capture. When it returns, no callback is running or will run. Safe to call more than once.
 */
- (void)stopCapture;

@end
