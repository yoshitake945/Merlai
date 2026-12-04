#import <Cocoa/Cocoa.h>

// Main-thread only. Capture ownership remains in the Audio Unit.
@interface MerlaiPollingView : NSView
@property(nonatomic) BOOL capturePending;
@property(nonatomic, readonly) BOOL presentationVisible;
@property(nonatomic, readonly) BOOL pollingActive;
#if defined(MERLAI_UI_TESTING)
// Tests have no WindowServer activation; simulate only host window visibility.
@property(nonatomic) BOOL testWindowVisible;
#endif
- (void)startPollingWithInterval:(NSTimeInterval)interval;
- (void)updatePolling;
- (void)poll;
- (void)presentationVisibilityChanged;
@end

// Opt-in, content-free local diagnostics. No work on the render thread.
bool MerlaiUIDiagnosticsEnabled();
void MerlaiUIRecord(const char *operation, double milliseconds);
class MerlaiUITiming {
  const char *operation;
  double start;
public:
  explicit MerlaiUITiming(const char *name);
  ~MerlaiUITiming();
};
