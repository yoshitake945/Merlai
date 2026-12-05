#import "UIPolling.h"
#import <os/log.h>
#include <algorithm>
#include <array>
#include <cstring>
#include <cstdlib>

bool MerlaiUIDiagnosticsEnabled() {
  static bool enabled = [] { const char *v = getenv("MERLAI_UI_DIAGNOSTICS");
    return v && strcmp(v, "1") == 0; }();
  return enabled;
}
void MerlaiUIRecord(const char *operation, double milliseconds) {
  if (!MerlaiUIDiagnosticsEnabled()) return;
  // Fixed storage, main thread only; report each batch of 30 observations.
  struct Samples { const char *name = nullptr; std::array<double, 30> values{}; size_t count = 0; };
  static std::array<Samples, 16> groups;
  for (auto &group : groups) {
    if (group.name && strcmp(group.name, operation)) continue;
    group.name = operation;
    group.values[group.count++] = milliseconds;
    if (group.count == group.values.size()) {
      auto sorted = group.values; std::sort(sorted.begin(), sorted.end());
      static os_log_t log = os_log_create("com.merlai.midifx", "ui-performance");
      os_log_info(log, "%{public}s n=30 p50_ms=%.3f p95_ms=%.3f",
                  operation, (sorted[14] + sorted[15]) / 2, sorted[28]);
      group.count = 0;
    }
    return;
  }
}
MerlaiUITiming::MerlaiUITiming(const char *name) : operation(name),
  start(MerlaiUIDiagnosticsEnabled() ? NSProcessInfo.processInfo.systemUptime : 0) {}
MerlaiUITiming::~MerlaiUITiming() {
  if (start) MerlaiUIRecord(operation, (NSProcessInfo.processInfo.systemUptime - start) * 1000);
}

@implementation MerlaiPollingView {
  NSTimer *_pollTimer;
  NSTimeInterval _pollInterval;
  BOOL _presentationVisible;
  BOOL _updating;
  __weak NSWindow *_closingWindow;
  id _eventMonitor;
}
- (BOOL)presentationVisible { return _presentationVisible; }
- (BOOL)pollingActive { return _pollTimer.valid; }
- (void)startPollingWithInterval:(NSTimeInterval)interval {
  _pollInterval = interval;
  NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
  for (NSNotificationName name in @[NSWindowDidChangeOcclusionStateNotification,
      NSWindowDidMiniaturizeNotification, NSWindowDidDeminiaturizeNotification,
      NSWindowWillCloseNotification, NSApplicationDidHideNotification,
      NSApplicationDidUnhideNotification])
    [center addObserver:self selector:@selector(visibilityNotification:) name:name object:nil];
  if (MerlaiUIDiagnosticsEnabled()) {
    __weak MerlaiPollingView *weak = self;
    _eventMonitor = [NSEvent addLocalMonitorForEventsMatchingMask:
      NSEventMaskKeyDown | NSEventMaskLeftMouseDown handler:^NSEvent *(NSEvent *event) {
      MerlaiPollingView *view = weak;
      if (!view || !view.presentationVisible || event.window != view.window) return event;
      NSView *target = event.type == NSEventTypeLeftMouseDown
        ? [view.window.contentView hitTest:event.locationInWindow] : nil;
      if (event.type == NSEventTypeKeyDown) {
        id responder = view.window.firstResponder;
        if ([responder isKindOfClass:NSView.class]) target = responder;
        if ([responder isKindOfClass:NSTextView.class] && [(NSTextView *)responder isFieldEditor])
          target = [[(NSTextView *)responder delegate] isKindOfClass:NSView.class]
            ? (NSView *)[(NSTextView *)responder delegate] : nil;
      }
      if (target != view && ![target isDescendantOf:view]) return event;
      BOOL key = event.type == NSEventTypeKeyDown;
      double timestamp = event.timestamp;
      MerlaiUIRecord(key ? "key.dispatch" : "click.dispatch",
        (NSProcessInfo.processInfo.systemUptime - timestamp) * 1000);
      // Diagnostic-only display flush after dispatch. This measures an AppKit
      // presentation boundary, not physical display latency or model completion.
      [NSRunLoop.mainRunLoop performInModes:@[NSDefaultRunLoopMode] block:^{
        MerlaiPollingView *current = weak;
        if (!current.presentationVisible) return;
        [current displayIfNeeded];
        MerlaiUIRecord(key ? "key.presentation" : "click.presentation",
          (NSProcessInfo.processInfo.systemUptime - timestamp) * 1000);
      }];
      return event;
    }];
  }
  [self updatePolling];
}
- (void)visibilityNotification:(NSNotification *)notification {
  if ([notification.object isKindOfClass:NSWindow.class] && notification.object != self.window) return;
  if ([notification.name isEqualToString:NSWindowWillCloseNotification]) _closingWindow = self.window;
  else if (self.window.visible) _closingWindow = nil;
  [self updatePolling];
}
- (void)viewDidMoveToWindow {
  [super viewDidMoveToWindow]; _closingWindow = nil; [self updatePolling];
}
- (void)viewDidMoveToSuperview { [super viewDidMoveToSuperview]; [self updatePolling]; }
- (void)viewDidHide { [super viewDidHide]; [self updatePolling]; }
- (void)viewDidUnhide { [super viewDidUnhide]; [self updatePolling]; }
- (void)setCapturePending:(BOOL)pending { _capturePending = pending; [self updatePolling]; }
- (void)updatePolling {
  if (!_pollInterval || _updating) return;
  _updating = YES;
  BOOL hostVisible = self.window.visible && !self.window.miniaturized &&
    !NSApplication.sharedApplication.hidden &&
    (self.window.occlusionState & NSWindowOcclusionStateVisible);
#if defined(MERLAI_UI_TESTING)
  hostVisible = _testWindowVisible;
#endif
  BOOL visible = self.window && self.window != _closingWindow &&
    !self.hiddenOrHasHiddenAncestor && hostVisible;
  BOOL changed = visible != _presentationVisible;
  _presentationVisible = visible;
  if (changed) {
    [self presentationVisibilityChanged];
    if (visible) [self poll];
  }
  if (visible || _capturePending) {
    if (!_pollTimer.valid) {
      __weak MerlaiPollingView *weak = self;
      _pollTimer = [NSTimer timerWithTimeInterval:_pollInterval repeats:YES block:^(NSTimer *timer) {
        MerlaiPollingView *view = weak;
        BOOL wasVisible = view.presentationVisible;
        [view updatePolling];
        // updatePolling already refreshed immediately when becoming visible.
        if ((wasVisible || !view.presentationVisible) &&
            (view.presentationVisible || view.capturePending)) [view poll];
      }];
      _pollTimer.tolerance = _pollInterval * .25;
      [NSRunLoop.mainRunLoop addTimer:_pollTimer forMode:NSRunLoopCommonModes];
    }
  } else { [_pollTimer invalidate]; _pollTimer = nil; }
  _updating = NO;
}
- (void)poll {}
- (void)presentationVisibilityChanged {}
- (void)dealloc {
  [_pollTimer invalidate];
  [NSNotificationCenter.defaultCenter removeObserver:self];
  if (_eventMonitor) [NSEvent removeMonitor:_eventMonitor];
}
@end
