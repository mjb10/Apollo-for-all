/**
 * @file src/platform/macos/av_video.m
 * @brief Definitions for video capture on macOS.
 */
// local includes
#import "av_video.h"

@implementation AVVideo

// XXX: Currently, this function only returns the screen IDs as names,
// which is not very helpful to the user. The API to retrieve names
// was deprecated with 10.9+.
// However, there is a solution with little external code that can be used:
// https://stackoverflow.com/questions/20025868/cgdisplayioserviceport-is-deprecated-in-os-x-10-9-how-to-replace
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

- (id)initWithDisplay:(CGDirectDisplayID)displayID frameRate:(int)frameRate {
  self = [super init];

  CGDisplayModeRef mode = CGDisplayCopyDisplayMode(displayID);
  if (!mode) {
    // The display no longer exists. Nothing else can be read from it.
    [self release];
    return nil;
  }

  self.displayID = displayID;
  self.pixelFormat = kCVPixelFormatType_32BGRA;
  self.frameWidth = (int) CGDisplayModeGetPixelWidth(mode);
  self.frameHeight = (int) CGDisplayModeGetPixelHeight(mode);
  self.minFrameDuration = CMTimeMake(1, frameRate);
  self.session = [[AVCaptureSession alloc] init];
  self.videoOutputs = [[NSMapTable alloc] init];
  self.captureCallbacks = [[NSMapTable alloc] init];
  self.captureSignals = [[NSMapTable alloc] init];

  CFRelease(mode);

  // Lets capture: know when the session fails, instead of waiting for frames that will never come.
  [[NSNotificationCenter defaultCenter] addObserver:self
                                           selector:@selector(sessionFailed:)
                                               name:AVCaptureSessionRuntimeErrorNotification
                                             object:self.session];

  AVCaptureScreenInput *screenInput = [[AVCaptureScreenInput alloc] initWithDisplayID:self.displayID];
  [screenInput setMinFrameDuration:self.minFrameDuration];

  if ([self.session canAddInput:screenInput]) {
    [self.session addInput:screenInput];
  } else {
    [screenInput release];
    // dealloc handles a partly built object: every field it releases is set above or nil.
    [self release];
    return nil;
  }

  [self.session startRunning];

  return self;
}

- (void)dealloc {
  [[NSNotificationCenter defaultCenter] removeObserver:self];
  [self.videoOutputs release];
  [self.captureCallbacks release];
  [self.captureSignals release];
  [self.session stopRunning];
  [super dealloc];
}

- (void)setFrameWidth:(int)frameWidth frameHeight:(int)frameHeight {
  self.frameWidth = frameWidth;
  self.frameHeight = frameHeight;
}

- (void)sessionFailed:(NSNotification *)notification {
  self.failed = YES;
}

- (dispatch_semaphore_t)capture:(FrameCallbackBlock)frameCallback {
  @synchronized(self) {
    self.failed = NO;

    AVCaptureVideoDataOutput *videoOutput = [[AVCaptureVideoDataOutput alloc] init];

    [videoOutput setVideoSettings:@{
      (NSString *) kCVPixelBufferPixelFormatTypeKey: [NSNumber numberWithUnsignedInt:self.pixelFormat],
      (NSString *) kCVPixelBufferWidthKey: [NSNumber numberWithInt:self.frameWidth],
      (NSString *) kCVPixelBufferHeightKey: [NSNumber numberWithInt:self.frameHeight],
      (NSString *) AVVideoScalingModeKey: AVVideoScalingModeResizeAspect,
    }];

    dispatch_queue_attr_t qos = dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INITIATED, DISPATCH_QUEUE_PRIORITY_HIGH);
    dispatch_queue_t recordingQueue = dispatch_queue_create("videoCaptureQueue", qos);
    [videoOutput setSampleBufferDelegate:self queue:recordingQueue];

    [self.session stopRunning];

    if ([self.session canAddOutput:videoOutput]) {
      [self.session addOutput:videoOutput];
    } else {
      [videoOutput release];
      return nil;
    }

    AVCaptureConnection *videoConnection = [videoOutput connectionWithMediaType:AVMediaTypeVideo];
    dispatch_semaphore_t signal = dispatch_semaphore_create(0);

    [self.videoOutputs setObject:videoOutput forKey:videoConnection];
    [self.captureCallbacks setObject:frameCallback forKey:videoConnection];
    [self.captureSignals setObject:signal forKey:videoConnection];

    [self.session startRunning];

    return signal;
  }
}

- (void)cancelCapture:(dispatch_semaphore_t)signal {
  AVCaptureVideoDataOutput *videoOutput = nil;
  @synchronized(self) {
    AVCaptureConnection *found = nil;
    for (AVCaptureConnection *connection in [self.captureSignals keyEnumerator]) {
      if ([self.captureSignals objectForKey:connection] == signal) {
        found = connection;
        break;
      }
    }

    if (found != nil) {
      videoOutput = [[[self.videoOutputs objectForKey:found] retain] autorelease];
      [self.captureCallbacks removeObjectForKey:found];
      [self.videoOutputs removeObjectForKey:found];
      [self.captureSignals removeObjectForKey:found];
    }
  }

  if (videoOutput == nil) {
    // The callback already claimed this connection and is finishing: its last line signals
    // the semaphore. Wait for that, so the caller does not free self while the callback uses it.
    // The wait is unbounded on purpose: it only ends after a callback that is already finishing.
    dispatch_semaphore_wait(signal, DISPATCH_TIME_FOREVER);
    return;
  }

  // Wait for a callback that is running right now, so none runs after this returns.
  dispatch_queue_t queue = [videoOutput.sampleBufferCallbackQueue retain];
  [videoOutput setSampleBufferDelegate:nil queue:NULL];
  [self.session stopRunning];
  [self.session removeOutput:videoOutput];
  if (queue != nil) {
    dispatch_sync(queue, ^{
    });
    [queue release];
  }
}

- (void)captureOutput:(AVCaptureOutput *)captureOutput
  didOutputSampleBuffer:(CMSampleBufferRef)sampleBuffer
         fromConnection:(AVCaptureConnection *)connection {
  FrameCallbackBlock callback = nil;
  @synchronized(self) {
    callback = [[[self.captureCallbacks objectForKey:connection] retain] autorelease];
  }

  // Run the callback without the lock: cancelCapture: waits for this callback while holding nothing.
  if (callback == nil || callback(sampleBuffer)) {
    return;
  }

  // The callback asked to stop. Claim the connection, unless cancelCapture: already took it.
  AVCaptureVideoDataOutput *videoOutput = nil;
  dispatch_semaphore_t signal = nil;
  @synchronized(self) {
    videoOutput = [[[self.videoOutputs objectForKey:connection] retain] autorelease];
    signal = [[[self.captureSignals objectForKey:connection] retain] autorelease];
    if (videoOutput == nil || signal == nil) {
      return;
    }

    [self.captureCallbacks removeObjectForKey:connection];
    [self.videoOutputs removeObjectForKey:connection];
    [self.captureSignals removeObjectForKey:connection];
  }

  [self.session stopRunning];
  [self.session removeOutput:videoOutput];
  [self.session startRunning];

  // This must be the last line. Once the signal is sent, the thread waiting in capture: may
  // free this object, so self must not be touched after it.
  dispatch_semaphore_signal(signal);
}

@end
