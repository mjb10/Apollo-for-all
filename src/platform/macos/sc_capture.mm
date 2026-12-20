/**
 * @file src/platform/macos/sc_capture.mm
 * @brief ScreenCaptureKit-based display capture implementation.
 *
 * Adapted from LizardByte/Sunshine (#5511, #6160, #6214).
 */
#import "sc_capture.h"

// standard includes
#include <chrono>
#include <thread>

// local includes
#include "src/logging.h"

using namespace std::literals;

namespace {
  /// Longest wait for macOS to answer a stream start.
  constexpr std::chrono::seconds start_timeout {3};
  /// Longest wait for macOS to answer a stream stop.
  constexpr std::chrono::seconds stop_timeout {2};
  /// Longest time to look for a display in the shareable content.
  constexpr std::chrono::seconds find_display_timeout {3};
  /// Pause between two looks for a display.
  constexpr std::chrono::milliseconds find_display_retry_delay {200};

  /**
   * @brief Absolute dispatch time, counted from now.
   *
   * @param delay Time to wait.
   * @return Dispatch time that many nanoseconds from now.
   */
  dispatch_time_t from_now(std::chrono::nanoseconds delay) {
    return dispatch_time(DISPATCH_TIME_NOW, delay.count());
  }
}  // namespace

/**
 * @brief Describe an NSError for logging.
 *
 * @param error Error to describe, or nil.
 * @return UTF-8 description of the error.
 */
static const char *error_description(NSError *error) {
  return error && error.localizedDescription ? error.localizedDescription.UTF8String : "unknown error";
}

static SCShareableContent *copyShareableContent(void) {
  // Filled by the handler. If macOS answers after the time limit, the block still owns it and frees it.
  NSMutableArray<SCShareableContent *> *result = [[NSMutableArray alloc] init];
  dispatch_semaphore_t semaphore = dispatch_semaphore_create(0);

  [SCShareableContent getShareableContentWithCompletionHandler:^(SCShareableContent *content, NSError *content_error) {
    if (content_error) {
      BOOST_LOG(error) << "macOS did not list the displays to capture: "sv << error_description(content_error);
    } else if (content) {
      @synchronized(result) {
        [result addObject:content];
      }
    }
    dispatch_semaphore_signal(semaphore);
  }];

  if (dispatch_semaphore_wait(semaphore, from_now(start_timeout)) != 0) {
    BOOST_LOG(warning) << "macOS took too long to list the displays to capture"sv;
  }
  dispatch_release(semaphore);

  SCShareableContent *content = nil;
  @synchronized(result) {
    content = [[result firstObject] retain];
  }
  [result release];
  return content;
}

BOOL SCIsPrivacyIndicatorWindow(NSString *title, NSString *bundle_identifier) {
  return [title isEqualToString:@"StatusIndicator"] && bundle_identifier.length == 0;
}

/**
 * @brief Collect the privacy indicator windows to exclude from capture.
 * @param content Shareable content to search, or nil.
 * @return Autoreleased array of windows; empty when there are none.
 */
static NSArray<SCWindow *> *privacyIndicatorWindows(SCShareableContent *content) {
  NSMutableArray<SCWindow *> *windows = [NSMutableArray array];
  for (SCWindow *window in content.windows) {
    if (SCIsPrivacyIndicatorWindow(window.title, window.owningApplication.bundleIdentifier)) {
      [windows addObject:window];
    }
  }
  return windows;
}

static BOOL isUsableImageSampleBuffer(CMSampleBufferRef sampleBuffer) {
  return sampleBuffer && CMSampleBufferIsValid(sampleBuffer) && CMSampleBufferGetImageBuffer(sampleBuffer);
}

@interface SCCapture ()
- (SCStream *)startConfiguredStream;
- (void)finishStream:(SCStream *)stream;
- (void)excludePrivacyIndicatorFromStream:(SCStream *)stream;
@end

API_AVAILABLE(macos(14.0))
@implementation SCCapture {
  BOOL _updatingCursor;  ///< Whether a cursor configuration update is in flight.
  dispatch_queue_t _sampleQueue;  ///< Serial queue where macOS delivers the frames.
  CFStringRef _sdrColorSpaceName;  ///< SDR color space of the stream, kept to fall back from HDR. Retained, or NULL.
}

+ (NSArray<NSDictionary *> *)displayNames {
  CGDirectDisplayID displays[kMaxDisplays];
  uint32_t count;
  if (CGGetActiveDisplayList(kMaxDisplays, displays, &count) != kCGErrorSuccess) {
    return [NSArray array];
  }

  NSMutableArray *result = [NSMutableArray array];

  for (uint32_t i = 0; i < count; i++) {
    [result addObject:@{
      @"id": [NSNumber numberWithUnsignedInt:displays[i]],
      @"name": [NSString stringWithFormat:@"%d", displays[i]],
      @"displayName": [self getDisplayName:displays[i]],
    }];
  }

  return [NSArray arrayWithArray:result];
}

+ (NSString *)getDisplayName:(CGDirectDisplayID)displayID {
  for (NSScreen *screen in [NSScreen screens]) {
    if ([screen.deviceDescription[@"NSScreenNumber"] isEqualToNumber:[NSNumber numberWithUnsignedInt:displayID]]) {
      return screen.localizedName;
    }
  }
  // NSScreen may not know a newly created display yet. Never return nil here:
  // a nil value inside the @{} literal in displayNames throws and aborts the process.
  return [NSString stringWithFormat:@"Display %u", displayID];
}

- (instancetype)initWithDisplay:(CGDirectDisplayID)displayID
                      frameRate:(int)frameRate {
  self = [super init];

  CGDisplayModeRef mode = CGDisplayCopyDisplayMode(displayID);
  if (!mode) {
    // The display no longer exists. Nothing else can be read from it.
    [self release];
    return nil;
  }

  self.displayID = displayID;
  self.frameRate = frameRate;
  self.pixelFormat = kCVPixelFormatType_32BGRA;
  self.frameWidth = (int) CGDisplayModeGetPixelWidth(mode);
  self.frameHeight = (int) CGDisplayModeGetPixelHeight(mode);
  CFRelease(mode);

  // Serial and high priority: frames must be handled in the order macOS sends them.
  _sampleQueue = dispatch_queue_create("apollo.screenCapture", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INTERACTIVE, 0));

  return self;
}

- (void)dealloc {
  [self clearLatestSampleBuffer];
  self.contentFilter = nil;
  self.streamConfiguration = nil;
  self.stream = nil;

  if (self.frameSignal) {
    dispatch_release(self.frameSignal);
    self.frameSignal = NULL;
  }

  // The object may be half built, so the queue may not exist.
  if (_sampleQueue) {
    dispatch_release(_sampleQueue);
  }

  if (_sdrColorSpaceName) {
    CFRelease(_sdrColorSpaceName);
    _sdrColorSpaceName = NULL;
  }

  [super dealloc];
}

- (void)setFrameWidth:(int)frameWidth frameHeight:(int)frameHeight {
  self.frameWidth = frameWidth;
  self.frameHeight = frameHeight;
}

- (void)clearLatestSampleBuffer {
  if (self.latestSampleBuffer) {
    CFRelease(self.latestSampleBuffer);
    self.latestSampleBuffer = NULL;
  }
}

- (void)storeSampleBuffer:(CMSampleBufferRef)sampleBuffer {
  @synchronized(self) {
    if (self.stopping) {
      return;
    }

    BOOL shouldSignal = self.latestSampleBuffer == NULL;

    [self clearLatestSampleBuffer];
    self.latestSampleBuffer = (CMSampleBufferRef) CFRetain(sampleBuffer);

    if (shouldSignal && self.frameSignal) {
      dispatch_semaphore_signal(self.frameSignal);
    }
  }
}

- (void)excludePrivacyIndicatorFromStream:(SCStream *)stream {
  SCStream *current = nil;
  CGDirectDisplayID displayID = 0;
  @synchronized(self) {
    if (self.stopping || self.stream != stream) {
      return;
    }
    current = [self.stream retain];
    displayID = self.displayID;
  }

  SCShareableContent *content = copyShareableContent();
  SCDisplay *display = nil;
  for (SCDisplay *candidate in content.displays) {
    if (candidate.displayID == displayID) {
      display = candidate;
      break;
    }
  }
  NSArray<SCWindow *> *excluded = privacyIndicatorWindows(content);
  if (display && excluded.count > 0) {
    SCContentFilter *filter = [[SCContentFilter alloc] initWithDisplay:display excludingWindows:excluded];
    // The lookup can block long enough for the capture to stop or move to a new stream; recheck under
    // the lock stopCapture takes so the update never reaches a stream that is being torn down.
    @synchronized(self) {
      if (!self.stopping && self.stream == current) {
        [current updateContentFilter:filter
                   completionHandler:^(NSError *update_error) {
                     if (update_error) {
                       BOOST_LOG(warning) << "SCCapture could not exclude the privacy indicator: "sv << error_description(update_error);
                     }
                   }];
      }
    }
    [filter release];
  }
  [content release];
  [current release];
}

// Stops a stream and returns when none of its callbacks can run anymore. Must be called without holding the lock.
- (void)finishStream:(SCStream *)stream {
  dispatch_semaphore_t stopped = dispatch_semaphore_create(0);
  [stream stopCaptureWithCompletionHandler:^(NSError *stop_error) {
    dispatch_semaphore_signal(stopped);
  }];
  const bool in_time = dispatch_semaphore_wait(stopped, from_now(stop_timeout)) == 0;
  dispatch_release(stopped);

  [stream removeStreamOutput:self type:SCStreamOutputTypeScreen error:nil];
  // Wait for a frame callback that is running right now.
  dispatch_sync(_sampleQueue, ^{
  });

  if (!in_time) {
    BOOST_LOG(warning) << "macOS took too long to stop the screen capture"sv;
    // macOS may still call this object later: keep it alive on purpose.
    [self retain];
  }
}

- (SCStream *)startConfiguredStream {
  SCStream *stream = [[SCStream alloc] initWithFilter:self.contentFilter configuration:self.streamConfiguration delegate:self];
  NSError *output_error = nil;
  if (!stream || ![stream addStreamOutput:self type:SCStreamOutputTypeScreen sampleHandlerQueue:_sampleQueue error:&output_error]) {
    BOOST_LOG(error) << "SCCapture failed to create stream output: "sv << error_description(output_error);
    [stream release];
    return nil;
  }

  // Filled by the handler. If macOS answers after the time limit, the block still owns it and frees it.
  NSMutableArray<NSError *> *start_errors = [[NSMutableArray alloc] init];
  dispatch_semaphore_t started = dispatch_semaphore_create(0);
  [stream startCaptureWithCompletionHandler:^(NSError *completion_error) {
    if (completion_error) {
      @synchronized(start_errors) {
        [start_errors addObject:completion_error];
      }
    }
    dispatch_semaphore_signal(started);
  }];

  if (dispatch_semaphore_wait(started, from_now(start_timeout)) != 0) {
    dispatch_release(started);
    [start_errors release];
    BOOST_LOG(warning) << "macOS took too long to start the screen capture"sv;
    [self finishStream:stream];
    [stream release];
    return nil;
  }
  dispatch_release(started);

  NSError *start_error = nil;
  @synchronized(start_errors) {
    start_error = [start_errors firstObject];
  }

  if (start_error) {
    BOOST_LOG(error) << "SCCapture failed to start capture stream: "sv << error_description(start_error);
    [stream removeStreamOutput:self type:SCStreamOutputTypeScreen error:nil];
    dispatch_sync(_sampleQueue, ^{
    });
    [start_errors release];
    [stream release];
    return nil;
  }

  [start_errors release];
  return stream;
}

- (BOOL)captureVideoWithCursor:(BOOL)visible {
  // Drop a capture left over from an earlier call.
  [self stopCapture];

  // Look for the display without holding the lock: macOS answers asynchronously.
  SCDisplay *display = nil;
  SCShareableContent *content = nil;
  const auto deadline = std::chrono::steady_clock::now() + find_display_timeout;
  do {
    content = copyShareableContent();
    for (SCDisplay *candidate in content.displays) {
      if (candidate.displayID == self.displayID) {
        display = candidate;
        break;
      }
    }
    if (display) {
      break;
    }

    [content release];
    content = nil;
    if (std::chrono::steady_clock::now() >= deadline) {
      break;
    }
    std::this_thread::sleep_for(find_display_retry_delay);
  } while (true);

  if (!display) {
    BOOST_LOG(error) << "macOS does not offer display "sv << self.displayID << " for capture"sv;
    return NO;
  }

  @synchronized(self) {
    [self clearLatestSampleBuffer];
    self.stopping = NO;
    self.streamFailed = NO;
    _updatingCursor = NO;
    self.frameSignal = dispatch_semaphore_create(0);

    SCContentFilter *filter = [[SCContentFilter alloc] initWithDisplay:display excludingWindows:privacyIndicatorWindows(content)];
    self.contentFilter = filter;
    [filter release];

    SCStreamConfiguration *config = [[SCStreamConfiguration alloc] init];
    config.width = self.frameWidth;
    config.height = self.frameHeight;
    config.pixelFormat = self.pixelFormat;
    config.showsCursor = visible;
    config.captureResolution = SCCaptureResolutionBest;
    config.preservesAspectRatio = YES;
    // Slightly below the target interval: an interval of exactly 1/fps beats against
    // WindowServer's delivery clock and suppresses frames that arrive marginally early.
    const int fps = MAX(self.frameRate, 1);
    config.minimumFrameInterval = CMTimeMake(9, fps * 10);
    // Request the documented maximum explicitly (the default has varied across macOS
    // releases). WindowServer only delivers while it has a free surface, so the pipeline
    // must keep the number of sample buffers it holds at once (latest-wins slot, image in
    // flight, encoder reference) well below this, or delivery stalls until one is returned.
    config.queueDepth = 8;

    // Keep the SDR color space so a rejected HDR capture can go back to it.
    if (_sdrColorSpaceName) {
      CFRelease(_sdrColorSpaceName);
      _sdrColorSpaceName = NULL;
    }
    if (config.colorSpaceName) {
      _sdrColorSpaceName = (CFStringRef) CFRetain(config.colorSpaceName);
    }

    if (self.hdr) {
      if (@available(macOS 15.0, *)) {
        // Tone-mapped for any HDR display, not for this Mac's screen: the client shows it.
        config.captureDynamicRange = SCCaptureDynamicRangeHDRCanonicalDisplay;
        config.colorSpaceName = kCGColorSpaceITUR_2100_PQ;
      }
    }
    self.streamConfiguration = config;
    [config release];
  }
  [content release];

  // Start the stream outside the lock: delivery callbacks synchronize on self.
  SCStream *stream = [self startConfiguredStream];

  if (!stream && self.hdr) {
    BOOST_LOG(warning) << "SCCapture HDR capture was rejected, falling back to SDR capture"sv;
    @synchronized(self) {
      self.hdr = NO;
      if (@available(macOS 15.0, *)) {
        self.streamConfiguration.captureDynamicRange = SCCaptureDynamicRangeSDR;
      }
      self.streamConfiguration.colorSpaceName = _sdrColorSpaceName;
    }
    stream = [self startConfiguredStream];
  }

  // Apple documents only BGRA, l10r, 420v and 420f for SCStreamConfiguration.pixelFormat;
  // 10-bit sessions request the undocumented (but in practice accepted) x420. If the
  // runtime rejects it, retry with 8-bit 420v: VideoToolbox accepts 8-bit input into a
  // Main10 encode session, so the negotiated stream survives with 8-bit-sourced content.
  if (!stream && self.pixelFormat == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange) {
    BOOST_LOG(warning) << "SCCapture 10-bit capture format was rejected, falling back to 8-bit capture"sv;
    @synchronized(self) {
      self.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange;
      self.streamConfiguration.pixelFormat = self.pixelFormat;
    }
    stream = [self startConfiguredStream];
  }

  if (!stream) {
    [self stopCapture];
    return NO;
  }

  self.stream = stream;
  [stream release];

  BOOST_LOG(info) << "SCCapture stream configured: "sv << self.frameWidth << 'x' << self.frameHeight << " @ "sv << self.frameRate << " fps"sv << (self.hdr ? " (HDR)"sv : ""sv);

  // Starting the capture is what makes macOS show the privacy indicator, so its windows may only
  // exist now. Look again shortly after and drop them from the filter.
  // The block keeps self alive through the 2 s wait, so it may not be freed first.
  dispatch_after(from_now(2s), dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
    [self excludePrivacyIndicatorFromStream:stream];
  });

  return YES;
}

- (void)updateCursorVisibility:(BOOL)visible {
  SCStream *stream = self.stream;
  @synchronized(self) {
    // Coalesce requests: SCStream rejects overlapping configuration updates, and the capture
    // loop re-reads the flag after every completion, so only the in-flight value matters.
    if (!stream || self.streamFailed || _updatingCursor || self.streamConfiguration.showsCursor == visible) {
      return;
    }

    self.streamConfiguration.showsCursor = visible;
    _updatingCursor = YES;
  }

  // Keep capturing while the update is in flight: updateConfiguration: is asynchronous and
  // blocking here would stall frame delivery.
  [stream updateConfiguration:self.streamConfiguration
            completionHandler:^(NSError *update_error) {
              @synchronized(self) {
                if (self.stream != stream) {
                  // The stream was stopped or replaced while the update was in flight, so this
                  // outcome no longer describes the active capture.
                  return;
                }

                _updatingCursor = NO;
                if (update_error) {
                  BOOST_LOG(error) << "SCCapture failed to update cursor visibility: "sv << error_description(update_error);
                  self.streamFailed = YES;
                  if (self.frameSignal) {
                    dispatch_semaphore_signal(self.frameSignal);
                  }
                }
              }
            }];
}

- (CMSampleBufferRef)copyLatestSampleBuffer {
  @synchronized(self) {
    CMSampleBufferRef sampleBuffer = self.latestSampleBuffer;
    self.latestSampleBuffer = NULL;
    return sampleBuffer;
  }
}

- (void)stream:(SCStream *)stream didOutputSampleBuffer:(CMSampleBufferRef)sampleBuffer ofType:(SCStreamOutputType)type {
  if (type != SCStreamOutputTypeScreen) {
    return;
  }

  // No SCFrameStatus filtering: any sample buffer carrying pixels is a real update.
  if (!isUsableImageSampleBuffer(sampleBuffer)) {
    return;
  }

  [self storeSampleBuffer:sampleBuffer];
}

- (void)stream:(SCStream *)stream didStopWithError:(NSError *)stop_error {
  @synchronized(self) {
    if (self.stopping) {
      return;
    }

    BOOST_LOG(error) << "SCCapture stream stopped: "sv << error_description(stop_error);
    self.streamFailed = YES;

    // Wake the capture loop so the pipeline tears down and reinitializes.
    if (self.frameSignal) {
      dispatch_semaphore_signal(self.frameSignal);
    }
  }
}

- (void)stopCapture {
  SCStream *stream = nil;

  @synchronized(self) {
    self.stopping = YES;

    stream = [self.stream retain];
    self.stream = nil;
    self.contentFilter = nil;
    self.streamConfiguration = nil;

    [self clearLatestSampleBuffer];
  }

  if (stream) {
    [self finishStream:stream];
    [stream release];
  }

  @synchronized(self) {
    if (self.frameSignal) {
      dispatch_release(self.frameSignal);
      self.frameSignal = NULL;
    }
  }
}

@end
