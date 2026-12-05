#import "../../macos/MidiFX/UIPolling.h"
#include "../../macos/MidiFX/Link.h"

static void pumpPolling(double seconds) {
  [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:seconds]];
}
static NSUInteger captureReads(NSView *view) {
  return [[view valueForKey:@"testCaptureReads"] unsignedIntegerValue];
}
static void testPollingLifecycle(NSView *(*create)(),
    void (*setCapture)(NSView *, const CaptureInfo *, const Phrase *)) {
  __weak NSView *released;
  __weak NSTimer *releasedTimer;
  uint64_t source = merlai_link_register();
  @autoreleasepool {
    MerlaiPollingView *view = (MerlaiPollingView *)create();
    [view setValue:@(source) forKey:@"instanceId"];
    assert(!view.pollingActive); // Never attached: no background timer.
    NSWindow *window = [[NSWindow alloc] initWithContentRect:view.bounds
      styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
    window.releasedWhenClosed = NO;
    NSView *container = [[NSView alloc] initWithFrame:view.bounds];
    window.contentView = container; [container addSubview:view];
    view.testWindowVisible = YES; [view updatePolling];
    assert(view.presentationVisible && view.pollingActive);
    NSTimer *initialTimer = [view valueForKey:@"pollTimer"];
    for (int i = 0; i < 10; ++i) [view updatePolling];
    assert(initialTimer == [view valueForKey:@"pollTimer"]);

    Phrase phrase{}; phrase.start = 0; phrase.end = 4; phrase.count = 1;
    phrase.notes[0] = {0, 1, 60, 90, 0};
    CaptureInfo info{Idle, 0, 0, 4, 0};
    setCapture(view, &info, &phrase);
    container.hidden = YES; [view updatePolling];
    assert(!view.presentationVisible && !view.pollingActive && !initialTimer.valid);
    NSUInteger reads = captureReads(view);
    pumpPolling(.4);
    assert(reads == captureReads(view));
    container.hidden = NO; [view updatePolling];
    assert(view.presentationVisible && view.pollingActive);
    assert(captureReads(view) == reads + 1); // Immediate refresh on return.

    info.state = Armed; setCapture(view, &info, &phrase);
    view.testWindowVisible = NO;
    [NSNotificationCenter.defaultCenter postNotificationName:NSWindowDidChangeOcclusionStateNotification object:window];
    assert(!view.presentationVisible && view.pollingActive);
    info.state = Capturing; setCapture(view, &info, &phrase);
    reads = captureReads(view); pumpPolling(.4);
    assert(captureReads(view) > reads);
    info.state = Ready; setCapture(view, &info, &phrase);
    pumpPolling(.4);
    assert(!view.capturePending && !view.pollingActive);
    assert([[view valueForKey:@"testPhraseReads"] unsignedIntegerValue] == 1);
    Phrase shared{}; uint64_t revision = 0;
    assert(merlai_link_read(source, shared, revision) && shared.count == 1);
    uint64_t publishedRevision = revision;
    assert([[view valueForKey:@"capturePresentationPending"] boolValue]);
    view.testWindowVisible = YES;
    [NSNotificationCenter.defaultCenter postNotificationName:NSWindowDidChangeOcclusionStateNotification object:window];
    assert(view.presentationVisible && ![[view valueForKey:@"capturePresentationPending"] boolValue]);
    pumpPolling(.4);
    assert([[view valueForKey:@"testPhraseReads"] unsignedIntegerValue] == 1);
    assert(merlai_link_read(source, shared, revision) && revision == publishedRevision);

    // Detachment during capture retains only completion monitoring; failure stops it.
    info.state = Armed; setCapture(view, &info, &phrase);
    [view removeFromSuperview];
    assert(!view.presentationVisible && view.pollingActive);
    info.state = Failed; setCapture(view, &info, &phrase); pumpPolling(.4);
    assert(!view.pollingActive && !view.capturePending);
    [container addSubview:view]; [view updatePolling];
    assert(view.pollingActive);
    [NSNotificationCenter.defaultCenter postNotificationName:NSWindowWillCloseNotification object:window];
    assert(!view.pollingActive);
    [view removeFromSuperview]; [container addSubview:view]; [view updatePolling];
    assert(view.pollingActive);
    releasedTimer = [view valueForKey:@"pollTimer"];
    released = view;
    [view removeFromSuperview];
    view = nil;
    [window close];
  }
  assert(!released);
  assert(!releasedTimer.valid);
  merlai_link_unregister(source);

  // Multiple simultaneous editors own separate timers and release independently.
  NSTimer *second;
  @autoreleasepool {
    MerlaiPollingView *b = (MerlaiPollingView *)create();
    b.capturePending = YES;
    second = [b valueForKey:@"pollTimer"];
    NSTimer *first;
    @autoreleasepool {
      MerlaiPollingView *a = (MerlaiPollingView *)create();
      a.capturePending = YES;
      first = [a valueForKey:@"pollTimer"];
      assert(first != second && first.valid && second.valid);
      a = nil;
    }
    assert(!first.valid && second.valid);
    b = nil;
  }
  assert(!second.valid);
}
