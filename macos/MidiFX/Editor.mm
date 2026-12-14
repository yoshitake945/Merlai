#include "Phrase.h"
#include "SavedPhrase.h"
#include "Link.h"
#include "MidiFile.h"
#import "UIPolling.h"
#import <AudioUnit/AUCocoaUIView.h>
#import <AudioToolbox/AudioUnitProperties.h>
#import <Cocoa/Cocoa.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#include <algorithm>
#include <cmath>
#include <cstdio>
#include <memory>
#include <vector>

@protocol MerlaiMIDIDragSource <NSObject>
- (NSURL *)midiDragURL;
@end

@interface MerlaiButton : NSButton @end
@implementation MerlaiButton
- (BOOL)sendAction:(SEL)action to:(id)target {
  MerlaiUITiming timing("click.handler");
  return [super sendAction:action to:target];
}
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
@end

@interface MerlaiPopUpButton : NSPopUpButton @end
@implementation MerlaiPopUpButton
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
@end

@interface MerlaiSegmentedControl : NSSegmentedControl @end
@implementation MerlaiSegmentedControl
- (BOOL)sendAction:(SEL)action to:(id)target {
  MerlaiUITiming timing("click.handler");
  return [super sendAction:action to:target];
}
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
@end

@interface MerlaiTextField : NSTextField @end
@implementation MerlaiTextField
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
@end

@interface MerlaiMIDIDragView : NSView <NSDraggingSource>
@property(nonatomic, weak) id<MerlaiMIDIDragSource> source;
@property(nonatomic) BOOL enabled;

@end

@implementation MerlaiMIDIDragView
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (void)setEnabled:(BOOL)enabled { _enabled = enabled; [self setNeedsDisplay:YES]; }
- (void)drawRect:(NSRect)dirtyRect {
  NSColor *fill = self.enabled
    ? [NSColor colorWithRed:.16 green:.43 blue:.76 alpha:1]
    : [NSColor colorWithWhite:.28 alpha:1];
  [fill setFill];
  [[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(self.bounds, .5, .5)
                                    xRadius:6 yRadius:6] fill];
  NSDictionary *style = @{NSFontAttributeName: [NSFont systemFontOfSize:12 weight:NSFontWeightSemibold],
    NSForegroundColorAttributeName: self.enabled ? NSColor.whiteColor : NSColor.disabledControlTextColor};
  NSString *text = @"↗ 候補をLogicへドラッグ";
  NSSize size = [text sizeWithAttributes:style];
  [text drawAtPoint:NSMakePoint((NSWidth(self.bounds) - size.width) / 2,
                                (NSHeight(self.bounds) - size.height) / 2)
      withAttributes:style];
}
- (void)resetCursorRects {
  [self addCursorRect:self.bounds cursor:self.enabled ? NSCursor.openHandCursor : NSCursor.arrowCursor];
}
- (id<NSPasteboardWriting>)dragPasteboardWriter {
  NSURL *url = [self.source midiDragURL];
  if (!url) return nil;
  NSPasteboardItem *item = [[NSPasteboardItem alloc] init];
  [item setString:url.absoluteString forType:NSPasteboardTypeFileURL];
  return item;
}
- (void)beginMIDIDrag:(NSEvent *)event {
  if (!self.enabled) return;
  id<NSPasteboardWriting> writer = [self dragPasteboardWriter];
  if (!writer) return;
  NSDraggingItem *drag = [[NSDraggingItem alloc] initWithPasteboardWriter:writer];
  NSImage *image = [NSWorkspace.sharedWorkspace iconForContentType:UTTypeMIDI];
  NSPoint point = [self convertPoint:event.locationInWindow fromView:nil];
  [drag setDraggingFrame:NSMakeRect(point.x - 16, point.y - 16, 32, 32) contents:image];
  [self beginDraggingSessionWithItems:@[drag] event:event source:self];
}
- (void)mouseDown:(NSEvent *)event { [self beginMIDIDrag:event]; }
- (NSDragOperation)draggingSession:(NSDraggingSession *)session
 sourceOperationMaskForDraggingContext:(NSDraggingContext)context {
  return NSDragOperationCopy;
}
@end

@interface MerlaiPromptPlaceholder : NSTextField
@property(nonatomic, weak) NSTextView *editor;
@end
@implementation MerlaiPromptPlaceholder
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (void)mouseDown:(NSEvent *)event { [self.window makeFirstResponder:self.editor]; }
@end

@interface MerlaiPromptTextView : NSTextView
@property(nonatomic, copy) NSString *placeholderString;
@property(nonatomic, weak) NSTextField *placeholderLabel;
@end
@implementation MerlaiPromptTextView
- (BOOL)becomeFirstResponder {
  MerlaiUITiming timing("focus.handler");
  return [super becomeFirstResponder];
}
- (void)keyDown:(NSEvent *)event {
  MerlaiUITiming timing("key.handler");
  [super keyDown:event];
}
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (void)setPlaceholderString:(NSString *)placeholderString {
  _placeholderString = [placeholderString copy];
  self.placeholderLabel.stringValue = _placeholderString ?: @"";
  [self updatePlaceholder];
}
- (void)setPlaceholderLabel:(NSTextField *)placeholderLabel {
  _placeholderLabel = placeholderLabel;
  _placeholderLabel.stringValue = _placeholderString ?: @"";
  [self updatePlaceholder];
}
- (void)setString:(NSString *)string {
  [super setString:string];
  [self updatePlaceholder];
}
- (void)didChangeText {
  [super didChangeText];
  [self updatePlaceholder];
}
- (void)updatePlaceholder {
  self.placeholderLabel.hidden = self.string.length > 0 || !_placeholderString.length;
}
@end

static BOOL MerlaiIsEditingTextInView(NSView *root) {
  NSResponder *responder = root.window.firstResponder;
  if (![responder isKindOfClass:NSTextView.class]) return NO;
  NSTextView *textView = (NSTextView *)responder;
  if (textView == root || [textView isDescendantOf:root]) return YES;

  // NSTextField edits through the window's shared field editor, which is not
  // a descendant of the control. Its delegate identifies the owning field.
  id delegate = textView.delegate;
  return [delegate isKindOfClass:NSView.class] &&
    (delegate == root || [(NSView *)delegate isDescendantOf:root]);
}

static NSString *BeatLabel(double beat) {
  NSInteger bar = (NSInteger)floor(beat / 4.0) + 1;
  NSInteger within = (NSInteger)floor(fmod(std::max(0.0, beat), 4.0)) + 1;
  return [NSString stringWithFormat:@"%ld.%ld", (long)bar, (long)within];
}
static NSString *NoteLabel(uint8_t pitch) {
  static NSArray<NSString *> *names = @[@"C", @"C♯", @"D", @"E♭", @"E", @"F",
    @"F♯", @"G", @"A♭", @"A", @"B♭", @"B"];
  return [NSString stringWithFormat:@"%@%d", names[pitch % 12], pitch / 12 - 1];
}
static NSString *PitchClassLabel(uint8_t pitch) {
  static NSArray<NSString *> *names = @[@"C", @"C♯", @"D", @"E♭", @"E", @"F",
    @"F♯", @"G", @"A♭", @"A", @"B♭", @"B"];
  return names[pitch % 12];
}
static NSString *PhraseSummary(const Phrase &phrase) {
  if (!phrase.count) return @"0音";
  uint8_t low = 127, high = 0;
  for (uint32_t i = 0; i < phrase.count; ++i) {
    low = std::min(low, phrase.notes[i].pitch);
    high = std::max(high, phrase.notes[i].pitch);
  }
  return [NSString stringWithFormat:@"%u音・%@〜%@", phrase.count,
    NoteLabel(low), NoteLabel(high)];
}

@interface MerlaiPianoRoll : NSView {
  Phrase _original, _proposal;
  BOOL _hasOriginal, _hasProposal;
  uint8_t _displayLow, _displayHigh;
}
- (void)setOriginal:(const Phrase &)p;
- (void)setProposal:(const Phrase &)p visible:(BOOL)visible;
@end

@implementation MerlaiPianoRoll
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (void)setOriginal:(const Phrase &)p {
  _original = p; _hasOriginal = YES; [self setNeedsDisplay:YES];
}
- (void)setProposal:(const Phrase &)p visible:(BOOL)visible {
  _proposal = p; _hasProposal = visible;
  [self setNeedsDisplay:YES];
}
- (void)drawPhrase:(const Phrase &)p rect:(NSRect)r color:(NSColor *)color
                 low:(uint8_t)low high:(uint8_t)high {
  if (!p.count || p.end <= p.start) return;
  double duration = p.end - p.start, pitchSpan = std::max<int>(5, high - low + 1);
  [color setFill];
  for (uint32_t i = 0; i < p.count; ++i) {
    const Note &n = p.notes[i];
    CGFloat x = r.origin.x + r.size.width * n.start / duration;
    CGFloat w = std::max<CGFloat>(3, r.size.width * (n.end - n.start) / duration);
    CGFloat y = r.origin.y + 3 + (high - n.pitch) / pitchSpan * (r.size.height - 12);
    [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(x, y, w, 7)
                                      xRadius:2 yRadius:2] fill];
  }
}
- (void)drawRect:(NSRect)dirty {
  [[NSColor colorWithWhite:0.10 alpha:1] setFill]; NSRectFill(self.bounds);
  NSDictionary *style = @{
    NSFontAttributeName: [NSFont systemFontOfSize:11 weight:NSFontWeightSemibold],
    NSForegroundColorAttributeName: [NSColor colorWithWhite:0.78 alpha:1]
  };
  NSRect plot = NSInsetRect(self.bounds, 8, 7);
  plot.origin.x += 72; plot.size.width -= 72;
  CGFloat h = (plot.size.height - 8) / 2;
  NSRect top = NSMakeRect(plot.origin.x, plot.origin.y, plot.size.width, h);
  NSRect bottom = NSMakeRect(plot.origin.x, NSMaxY(top) + 8, plot.size.width, h);
  [@"原案" drawAtPoint:NSMakePoint(12, NSMidY(top) - 7) withAttributes:style];
  [@"修正案" drawAtPoint:NSMakePoint(12, NSMidY(bottom) - 7) withAttributes:style];
  for (NSValue *value in @[[NSValue valueWithRect:top], [NSValue valueWithRect:bottom]]) {
    NSRect lane = value.rectValue;
    [[NSColor colorWithWhite:0.18 alpha:1] setFill]; NSRectFill(lane);
    for (NSInteger i = 0; i <= 8; ++i) {
      CGFloat x = lane.origin.x + lane.size.width * i / 8;
      [[NSColor colorWithWhite:(i % 4 == 0 ? 0.38 : 0.27) alpha:1] setStroke];
      [NSBezierPath strokeLineFromPoint:NSMakePoint(x, lane.origin.y)
                                toPoint:NSMakePoint(x, NSMaxY(lane))];
    }
  }
  uint8_t low = 127, high = 0;
  auto include = [&](const Phrase &phrase, BOOL present) {
    if (!present) return;
    for (uint32_t i = 0; i < phrase.count; ++i) {
      low = std::min(low, phrase.notes[i].pitch);
      high = std::max(high, phrase.notes[i].pitch);
    }
  };
  include(_original, _hasOriginal); include(_proposal, _hasProposal);
  if (low > high) { low = 60; high = 72; }
  _displayLow = low > 3 ? low - 3 : 0; _displayHigh = std::min<int>(127, high + 3);
  if (_hasOriginal)
    [self drawPhrase:_original rect:top
               color:[NSColor colorWithRed:.30 green:.68 blue:1 alpha:1] low:_displayLow high:_displayHigh];
  if (_hasProposal)
    [self drawPhrase:_proposal rect:bottom
               color:[NSColor colorWithRed:1 green:.55 blue:.28 alpha:1] low:_displayLow high:_displayHigh];
  else {
    NSDictionary *empty = @{NSFontAttributeName: [NSFont systemFontOfSize:11],
      NSForegroundColorAttributeName: [NSColor colorWithWhite:.55 alpha:1]};
    [@"指示を確認すると表示されます"
        drawAtPoint:NSMakePoint(bottom.origin.x + 10, bottom.origin.y + 9)
      withAttributes:empty];
  }
}
@end

@interface MerlaiPhrasePanel : MerlaiPollingView <MerlaiMIDIDragSource, NSTextViewDelegate> {
  AudioUnit _unit;
  Phrase _original, _current, _draft;
  MerlaiPromptTextView *_instruction;
  NSTextField *_message, *_captureSummary, *_activeSource, *_usageLabel, *_quotaLabel;
  NSTextView *_assistantMessage;
  NSTextField *_sourceName;
  NSTextField *_endpointField;
  MerlaiPopUpButton *_effortPopup;
  NSMutableDictionary *_modelSelections;
  NSString *_selectedProviderId;
  MerlaiPopUpButton *_sourcePopup, *_purposePopup, *_keyScalePopup, *_providerPopup, *_modelPopup;
  NSButton *_plan, *_generateButton, *_builtinButton;
  NSButton *_cancelButton;
  NSButton *_saveMIDIButton, *_showMIDIButton;
  MerlaiMIDIDragView *_midiDragView;
  MerlaiMIDIDragView *_editorDragView;
  NSProgressIndicator *_progress;
  MerlaiPianoRoll *_roll, *_editorRoll;
  NSView *_generationView, *_editorView, *_assistantPanel;
  MerlaiSegmentedControl *_tabs;
  NSTimer *_generationTimer;
  NSTask *_modelTask;
  NSDate *_generationStarted;
  NSString *_generationStage;
  NSArray<NSString *> *_suggestions;
  NSArray<MerlaiButton *> *_suggestionButtons;
  NSMutableArray<NSDictionary *> *_conversation;
  NSMutableArray<NSDictionary *> *_candidates;
  NSArray<MerlaiButton *> *_candidateButtons;
  uint64_t _nextCandidateId, _selectedCandidateId;
  uint64_t _sessionInputTokens, _sessionOutputTokens;
  uint64_t _instanceId, _sourcesSignature;
  uint64_t _generationRevision;
  uint64_t _loadedSourceId, _loadedSourceRevision;
  NSString *_loadedSourceName, *_loadedSourceKind;
  NSDictionary *_capturedMeter;
  NSMutableArray<NSDictionary *> *_contextSources;
  MerlaiPopUpButton *_contextRole;
  MerlaiPopUpButton *_continuationLength;
  MerlaiPopUpButton *_continuationVariation;
  NSArray<NSDictionary *> *_providers;
  bool _loaded, _hasDraft, _forceBuiltinOnce;
  NSURL *_lastMIDIURL;
  BOOL _capturePresentationPending;
  BOOL _captureRequested;
#if defined(MERLAI_UI_TESTING)
  BOOL _useTestCapture;
  NSUInteger _testCaptureReads, _testPhraseReads;
  CaptureInfo _testCapture;
  Phrase _testCapturedPhrase;
  NSUInteger _testSourceRefreshes;
#endif
}
- (instancetype)initWithUnit:(AudioUnit)unit;
@end

@implementation MerlaiPhrasePanel
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (NSButton *)button:(NSString *)title action:(SEL)action frame:(NSRect)frame {
  MerlaiButton *b = [[MerlaiButton alloc] initWithFrame:frame];
  b.title = title; b.target = self; b.action = action;
  b.bezelStyle = NSBezelStyleRounded; [_generationView addSubview:b];
  return b;
}
- (NSButton *)editorButton:(NSString *)title action:(SEL)action {
  MerlaiButton *button = [[MerlaiButton alloc] initWithFrame:NSZeroRect];
  button.title = title; button.target = self; button.action = action;
  return button;
}
- (NSTextField *)label:(NSString *)text frame:(NSRect)frame
                  size:(CGFloat)size bold:(BOOL)bold {
  NSTextField *l = [NSTextField labelWithString:text];
  l.frame = frame;
  l.font = [NSFont systemFontOfSize:size
                            weight:(bold ? NSFontWeightSemibold : NSFontWeightRegular)];
  l.textColor = [NSColor colorWithWhite:.82 alpha:1];
  [_generationView addSubview:l]; return l;
}
- (instancetype)initWithUnit:(AudioUnit)unit {
  if ((self = [super initWithFrame:NSMakeRect(0, 0, 960, 720)])) {
    self.wantsLayer = YES;
    self.layer.backgroundColor = [NSColor colorWithWhite:.13 alpha:1].CGColor;
    _generationView = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 960, 672)];
    _generationView.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    _generationView.accessibilityIdentifier = @"merlai.generation";
    [self addSubview:_generationView];
    _unit = unit;
    UInt32 idSize = sizeof(_instanceId);
    AudioUnitGetProperty(_unit, InstanceID, 0, 0, &_instanceId, &idSize);
    [self label:@"Merlai フレーズ生成" frame:NSMakeRect(16, 588, 220, 24) size:17 bold:YES];
    [self label:@"1  入力を選ぶ" frame:NSMakeRect(240, 590, 100, 20) size:12 bold:YES];
    [self label:@"2  取り込む" frame:NSMakeRect(345, 590, 90, 20) size:12 bold:YES];
    [self label:@"3  候補を作る" frame:NSMakeRect(440, 590, 105, 20) size:12 bold:YES];
    [self label:@"4  Logicへ配置" frame:NSMakeRect(550, 590, 110, 20) size:12 bold:YES];
    [self button:@"2  フレーズを取り込む" action:@selector(arm:)
           frame:NSMakeRect(16, 543, 185, 32)];
    _captureSummary = [self label:@"未取り込み — Logicで先にサイクルを指定"
                            frame:NSMakeRect(216, 550, 480, 20) size:12 bold:NO];
    _captureSummary.accessibilityIdentifier = @"merlai.capture-summary";
    _progress = [[NSProgressIndicator alloc] initWithFrame:NSMakeRect(216, 539, 480, 8)];
    _progress.accessibilityIdentifier = @"merlai.capture-progress";
    _progress.minValue = 0; _progress.maxValue = 1; _progress.indeterminate = NO;
    [_generationView addSubview:_progress];
    [self label:@"共有名" frame:NSMakeRect(16, 507, 48, 20) size:11 bold:YES];
    _sourceName = [[MerlaiTextField alloc] initWithFrame:NSMakeRect(64, 500, 112, 27)];
    _sourceName.accessibilityIdentifier = @"merlai.source-name";
    _sourceName.stringValue = [NSString stringWithFormat:@"Merlai %llu",
      (unsigned long long)_instanceId];
    _sourceName.target = self; _sourceName.action = @selector(renameSource:);
    [_generationView addSubview:_sourceName];
    _sourcePopup = [[MerlaiPopUpButton alloc] initWithFrame:NSMakeRect(184, 500, 160, 27)];
    _sourcePopup.accessibilityIdentifier = @"merlai.source";
    [_sourcePopup addItemWithTitle:@"入力元: このトラック"];
    [_generationView addSubview:_sourcePopup];
    [self button:@"入力を読み込む" action:@selector(loadSource:)
           frame:NSMakeRect(350, 500, 98, 27)];
    _contextSources = [NSMutableArray array];
    _contextRole = [[MerlaiPopUpButton alloc] initWithFrame:NSMakeRect(16, 163, 132, 27)];
    [_contextRole addItemsWithTitles:@[@"コード", @"ベース", @"ドラム", @"参照"]];
    _contextRole.accessibilityLabel = @"追加する入力の役割";
    [_generationView addSubview:_contextRole];
    [self button:@"入力を文脈に追加" action:@selector(addContextSource:)
           frame:NSMakeRect(155, 163, 150, 27)].accessibilityIdentifier = @"merlai.context-add";
    [self button:@"追加文脈をクリア" action:@selector(clearContextSources:)
           frame:NSMakeRect(312, 163, 150, 27)];
    _continuationLength = [[MerlaiPopUpButton alloc] initWithFrame:NSMakeRect(510, 126, 186, 30)];
    _continuationLength.accessibilityIdentifier = @"merlai.continuation-length";
    _continuationLength.accessibilityLabel = @"続きの追加小節数";
    [_continuationLength addItemWithTitle:@"続き: 原案と同じ長さ"];
    for (NSInteger bars = 2; bars <= 16; ++bars)
      [_continuationLength addItemWithTitle:[NSString stringWithFormat:@"続き: %ld小節追加", (long)bars]];
    _continuationLength.target = self;
    _continuationLength.action = @selector(settingsChanged:);
    [_generationView addSubview:_continuationLength];
    _continuationVariation = [[MerlaiPopUpButton alloc] initWithFrame:NSMakeRect(464, 163, 104, 27)];
    _continuationVariation.accessibilityIdentifier = @"merlai.continuation-variation";
    _continuationVariation.accessibilityLabel = @"続きのモチーフ変化";
    [_continuationVariation addItemsWithTitles:@[@"変化あり", @"反復を優先"]];
    _continuationVariation.target = self;
    _continuationVariation.action = @selector(settingsChanged:);
    [_generationView addSubview:_continuationVariation];
    _purposePopup = [[MerlaiPopUpButton alloc] initWithFrame:NSMakeRect(454, 500, 120, 27)];
    _purposePopup.accessibilityIdentifier = @"merlai.purpose";
    [_purposePopup addItemsWithTitles:@[@"編集", @"ベース", @"コード", @"対旋律", @"続きを生成",
      @"ベース＋コード", @"ベース＋コード＋対旋律", @"選択候補を編集"]];
    [_purposePopup selectItemAtIndex:5];
    _purposePopup.target = self; _purposePopup.action = @selector(settingsChanged:);
    [_generationView addSubview:_purposePopup];
    _keyScalePopup = [[MerlaiPopUpButton alloc] initWithFrame:NSMakeRect(580, 500, 116, 27)];
    _keyScalePopup.accessibilityIdentifier = @"merlai.key-scale";
    [_keyScalePopup addItemWithTitle:@"Key: 未指定"];
    NSArray *roots = @[@"C", @"C♯", @"D", @"E♭", @"E", @"F", @"F♯", @"G", @"A♭", @"A", @"B♭", @"B"];
    for (NSUInteger root = 0; root < roots.count; ++root) {
      for (NSUInteger scale = 1; scale <= 2; ++scale) {
        [_keyScalePopup addItemWithTitle:[NSString stringWithFormat:@"%@ %@", roots[root],
          scale == 1 ? @"Major" : @"Minor"]];
        _keyScalePopup.lastItem.representedObject = @{@"root": @(root), @"scale": @(scale)};
      }
    }
    [_generationView addSubview:_keyScalePopup];
    [_keyScalePopup addItemWithTitle:@"Key: 自動推定"];
    _keyScalePopup.lastItem.representedObject = @"auto";
    _keyScalePopup.target = self; _keyScalePopup.action = @selector(settingsChanged:);
    [self label:@"モデル" frame:NSMakeRect(16, 467, 44, 20) size:11 bold:YES];
    _providerPopup = [[MerlaiPopUpButton alloc] initWithFrame:NSMakeRect(64, 460, 170, 27)];
    _providerPopup.accessibilityIdentifier = @"merlai.provider";
    [_providerPopup addItemWithTitle:@"内蔵ルール"];
    _providerPopup.target = self; _providerPopup.action = @selector(providerChanged:);
    [_generationView addSubview:_providerPopup];
    _modelPopup = [[MerlaiPopUpButton alloc] initWithFrame:NSMakeRect(242, 460, 170, 27)];
    _modelPopup.accessibilityIdentifier = @"merlai.model";
    _modelPopup.target = self; _modelPopup.action = @selector(modelChanged:);
    [_modelPopup addItemWithTitle:@"自動"];
    [_generationView addSubview:_modelPopup];
    _effortPopup = [[MerlaiPopUpButton alloc] initWithFrame:NSMakeRect(420, 460, 180, 27)];
    _effortPopup.accessibilityIdentifier = @"merlai.reasoning-effort";
    _effortPopup.accessibilityLabel = @"推論の強さ";
    [_effortPopup addItemWithTitle:@"推論: 既定"]; _effortPopup.enabled = NO;
    _effortPopup.target = self; _effortPopup.action = @selector(settingsChanged:);
    [_generationView addSubview:_effortPopup];
    _endpointField = [[MerlaiTextField alloc] initWithFrame:NSMakeRect(420, 433, 180, 27)];
    _endpointField.accessibilityIdentifier = @"merlai.endpoint";
    _endpointField.placeholderString = @"ローカル互換URL（任意）";
    _endpointField.stringValue = [[NSUserDefaults standardUserDefaults]
      stringForKey:@"MerlaiModelEndpoint"] ?: @"";
    [_generationView addSubview:_endpointField];
    [self button:@"再検出" action:@selector(refreshProviders:)
           frame:NSMakeRect(608, 460, 88, 27)];
    _activeSource = [self label:@"使用中: 未読み込み" frame:NSMakeRect(16, 438, 396, 18)
                           size:11 bold:NO];
    _roll = [[MerlaiPianoRoll alloc] initWithFrame:NSMakeRect(16, 270, 680, 165)];
    _roll.wantsLayer = YES; _roll.layer.cornerRadius = 5;
    _roll.layer.masksToBounds = YES; [_generationView addSubview:_roll];
    [self label:@"3  候補を生成、または文章で編集" frame:NSMakeRect(16, 246, 260, 22) size:13 bold:YES];
    NSScrollView *promptScroll = [[NSScrollView alloc]
      initWithFrame:NSMakeRect(16, 188, 355, 52)];
    promptScroll.borderType = NSBezelBorder;
    promptScroll.hasVerticalScroller = YES;
    promptScroll.drawsBackground = YES;
    _instruction = [[MerlaiPromptTextView alloc]
      initWithFrame:promptScroll.contentView.bounds];
    _instruction.string = @"後半だけ音数を半分に。最後の音は残して";
    _instruction.font = [NSFont systemFontOfSize:13];
    _instruction.verticallyResizable = YES;
    _instruction.horizontallyResizable = NO;
    _instruction.autoresizingMask = NSViewWidthSizable;
    _instruction.textContainer.widthTracksTextView = YES;
    _instruction.textContainer.containerSize = NSMakeSize(
      promptScroll.contentSize.width, CGFLOAT_MAX);
    _instruction.placeholderString = @"作曲・編集の指示を入力";
    _instruction.delegate = self;
    _instruction.accessibilityLabel = @"生成指示";
    _instruction.accessibilityIdentifier = @"merlai.instruction";
    promptScroll.documentView = _instruction;
    [_generationView addSubview:promptScroll];
    MerlaiPromptPlaceholder *placeholder = [[MerlaiPromptPlaceholder alloc]
      initWithFrame:NSMakeRect(22, 192, 340, 20)];
    placeholder.stringValue = _instruction.placeholderString;
    placeholder.font = _instruction.font;
    placeholder.textColor = NSColor.placeholderTextColor;
    placeholder.drawsBackground = NO;
    placeholder.accessibilityElement = NO;
    placeholder.accessibilityIdentifier = @"merlai.instruction-placeholder";
    placeholder.editor = _instruction;
    _instruction.placeholderLabel = placeholder;
    [_generationView addSubview:placeholder];
    _plan = [self button:@"変更内容を確認" action:@selector(plan:)
                   frame:NSMakeRect(379, 208, 145, 30)];
    _plan.accessibilityIdentifier = @"merlai.plan";
    _generateButton = [self button:@"候補を生成" action:@selector(generate:)
                              frame:NSMakeRect(532, 208, 164, 30)];
    _generateButton.accessibilityIdentifier = @"merlai.generate";
    _builtinButton = [self button:@"内蔵で生成" action:@selector(generateBuiltin:)
                            frame:NSMakeRect(570, 163, 126, 30)];
    _builtinButton.hidden = YES;
    _cancelButton = [self button:@"生成を中止" action:@selector(cancelGeneration:)
                           frame:NSMakeRect(570, 163, 126, 30)];
    _cancelButton.hidden = YES;
    _midiDragView = [[MerlaiMIDIDragView alloc] initWithFrame:NSMakeRect(16, 126, 240, 30)];
    _midiDragView.source = self; _midiDragView.enabled = NO;
    _midiDragView.accessibilityLabel = @"候補をLogicへドラッグ";
    _midiDragView.accessibilityIdentifier = @"merlai.midi-drag";
    [_generationView addSubview:_midiDragView];
    _saveMIDIButton = [self button:@"MIDIを保存" action:@selector(saveMIDI:)
                                 frame:NSMakeRect(264, 126, 112, 30)];
    _showMIDIButton = [self button:@"Finderで表示" action:@selector(showMIDI:)
                                 frame:NSMakeRect(384, 126, 120, 30)];
    _saveMIDIButton.enabled = _showMIDIButton.enabled = NO;
    _plan.enabled = NO;
    _message = [NSTextField wrappingLabelWithString:
      @"操作: ① Logicで黄色いサイクル範囲を指定  ② 取り込むを押す  ③ サイクル先頭から一周再生"];
    _message.frame = NSMakeRect(16, 60, 680, 62);
    _message.accessibilityIdentifier = @"merlai.message";
    _message.font = [NSFont systemFontOfSize:12];
    _message.textColor = [NSColor colorWithWhite:.86 alpha:1];
    [_generationView addSubview:_message];
    _assistantPanel = [[NSView alloc] initWithFrame:NSMakeRect(712, 126, 232, 309)];
    _assistantPanel.wantsLayer = YES;
    _assistantPanel.layer.backgroundColor = [NSColor colorWithWhite:.17 alpha:1].CGColor;
    _assistantPanel.layer.cornerRadius = 6;
    _assistantPanel.accessibilityIdentifier = @"merlai.assistant-panel";
    [_generationView addSubview:_assistantPanel];
    NSTextField *assistantTitle = [NSTextField labelWithString:@"制作チャット"];
    assistantTitle.frame = NSMakeRect(12, 279, 80, 20);
    assistantTitle.font = [NSFont systemFontOfSize:12 weight:NSFontWeightSemibold];
    assistantTitle.textColor = NSColor.lightGrayColor;
    [_assistantPanel addSubview:assistantTitle];
    _usageLabel = [NSTextField labelWithString:@"AI利用量: まだありません"];
    _usageLabel.frame = NSMakeRect(92, 279, 128, 20);
    _usageLabel.alignment = NSTextAlignmentRight;
    _usageLabel.font = [NSFont systemFontOfSize:9];
    _usageLabel.textColor = NSColor.secondaryLabelColor;
    _usageLabel.accessibilityIdentifier = @"merlai.usage-summary";
    [_assistantPanel addSubview:_usageLabel];
    _quotaLabel = [NSTextField labelWithString:@"Codex利用枠: 読み込み中…"];
    _quotaLabel.frame = NSMakeRect(10, 253, 174, 20);
    _quotaLabel.font = [NSFont systemFontOfSize:9];
    _quotaLabel.textColor = NSColor.secondaryLabelColor;
    _quotaLabel.accessibilityIdentifier = @"merlai.cloud-quota";
    [_assistantPanel addSubview:_quotaLabel];
    MerlaiButton *quotaRefresh = [[MerlaiButton alloc] initWithFrame:NSMakeRect(190, 251, 32, 24)];
    quotaRefresh.title = @"↻"; quotaRefresh.target = self;
    quotaRefresh.action = @selector(refreshCloudQuota:);
    quotaRefresh.accessibilityLabel = @"Codex利用枠を更新";
    quotaRefresh.accessibilityIdentifier = @"merlai.cloud-quota-refresh";
    [_assistantPanel addSubview:quotaRefresh];
    NSScrollView *assistantScroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(10, 134, 212, 114)];
    assistantScroll.borderType = NSNoBorder;
    assistantScroll.hasVerticalScroller = YES;
    assistantScroll.drawsBackground = NO;
    _assistantMessage = [[NSTextView alloc] initWithFrame:assistantScroll.contentView.bounds];
    _assistantMessage.editable = NO; _assistantMessage.selectable = YES;
    _assistantMessage.drawsBackground = NO;
    _assistantMessage.font = [NSFont systemFontOfSize:11];
    _assistantMessage.textColor = [NSColor colorWithRed:.75 green:.86 blue:1 alpha:1];
    _conversation = [NSMutableArray array];
    _assistantMessage.string = @"指示とモデルの説明が、ここに会話として残ります。";
    _assistantMessage.accessibilityLabel = @"制作チャット履歴";
    _assistantMessage.accessibilityIdentifier = @"merlai.assistant-message";
    _assistantMessage.verticallyResizable = YES; _assistantMessage.horizontallyResizable = NO;
    _assistantMessage.textContainer.widthTracksTextView = YES;
    assistantScroll.documentView = _assistantMessage;
    [_assistantPanel addSubview:assistantScroll];
    MerlaiButton *inspectButton = [[MerlaiButton alloc] initWithFrame:NSMakeRect(10, 104, 102, 26)];
    inspectButton.title = @"文脈を分析"; inspectButton.target = self;
    inspectButton.action = @selector(inspectContext:);
    inspectButton.accessibilityIdentifier = @"merlai.tool.inspect-context";
    [_assistantPanel addSubview:inspectButton];
    MerlaiButton *harmonyButton = [[MerlaiButton alloc] initWithFrame:NSMakeRect(120, 104, 102, 26)];
    harmonyButton.title = @"和声を説明"; harmonyButton.target = self;
    harmonyButton.action = @selector(explainHarmony:);
    harmonyButton.accessibilityIdentifier = @"merlai.tool.explain-harmony";
    [_assistantPanel addSubview:harmonyButton];
    NSMutableArray *suggestionButtons = [NSMutableArray arrayWithCapacity:3];
    for (NSUInteger i = 0; i < 3; ++i) {
      MerlaiButton *button = [[MerlaiButton alloc] initWithFrame:NSMakeRect(10, 70 - i * 32, 212, 26)];
      button.bezelStyle = NSBezelStyleRounded; button.target = self;
      button.action = @selector(useSuggestion:); button.tag = 7100 + i; button.hidden = YES;
      button.font = [NSFont systemFontOfSize:10];
      button.accessibilityIdentifier = [NSString stringWithFormat:@"merlai.suggestion.%lu",
        (unsigned long)i];
      [_assistantPanel addSubview:button]; [suggestionButtons addObject:button];
    }
    _suggestionButtons = suggestionButtons;
    _tabs = [[MerlaiSegmentedControl alloc] initWithFrame:NSMakeRect(16, 682, 300, 28)];
    _tabs.segmentCount = 2; [_tabs setLabel:@"生成" forSegment:0];
    [_tabs setLabel:@"候補差分" forSegment:1]; _tabs.selectedSegment = 0;
    _tabs.accessibilityLabel = @"表示モード";
    _tabs.accessibilityIdentifier = @"merlai.tabs";
    _tabs.target = self; _tabs.action = @selector(changeTab:); [self addSubview:_tabs];
    _editorView = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 960, 672)];
    _editorView.hidden = YES; _editorView.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    _editorView.accessibilityIdentifier = @"merlai.editor";
    _editorView.wantsLayer = YES; _editorView.layer.backgroundColor =
      [NSColor colorWithWhite:.13 alpha:1].CGColor; [self addSubview:_editorView];
    NSTextField *editorTitle = [NSTextField labelWithString:
      @"青い原案とオレンジの候補を比較します。詳細なノート編集はLogicで行います。"];
    editorTitle.frame = NSMakeRect(236, 636, 708, 22); editorTitle.textColor = NSColor.lightGrayColor;
    [_editorView addSubview:editorTitle];
    NSTextField *candidateTitle = [NSTextField labelWithString:@"生成候補（最新5件）"];
    candidateTitle.frame = NSMakeRect(16, 636, 204, 22);
    candidateTitle.font = [NSFont systemFontOfSize:12 weight:NSFontWeightSemibold];
    candidateTitle.textColor = NSColor.lightGrayColor;
    [_editorView addSubview:candidateTitle];
    _candidates = [NSMutableArray array];
    NSMutableArray *candidateButtons = [NSMutableArray arrayWithCapacity:5];
    for (NSUInteger i = 0; i < 5; ++i) {
      MerlaiButton *button = [[MerlaiButton alloc]
        initWithFrame:NSMakeRect(16, 550 - i * 94, 204, 82)];
      button.bezelStyle = NSBezelStyleRounded; button.target = self;
      button.action = @selector(selectCandidate:); button.tag = 8000 + i;
      button.font = [NSFont systemFontOfSize:10]; button.alignment = NSTextAlignmentLeft;
      button.hidden = YES;
      button.accessibilityIdentifier = [NSString stringWithFormat:@"merlai.candidate.%lu",
        (unsigned long)i];
      [_editorView addSubview:button]; [candidateButtons addObject:button];
    }
    _candidateButtons = candidateButtons;
    _editorRoll = [[MerlaiPianoRoll alloc] initWithFrame:NSMakeRect(236, 76, 708, 550)];
    _editorRoll.accessibilityElement = YES;
    _editorRoll.accessibilityRole = NSAccessibilityGroupRole;
    _editorRoll.accessibilityLabel = @"MIDI候補差分表示";
    _editorRoll.accessibilityIdentifier = @"merlai.editor-roll";
    _editorRoll.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [_editorView addSubview:_editorRoll];
    _editorDragView = [[MerlaiMIDIDragView alloc] initWithFrame:NSMakeRect(392, 28, 240, 32)];
    _editorDragView.source = self;
    _editorDragView.accessibilityLabel = @"候補をLogicへドラッグ";
    _editorDragView.accessibilityIdentifier = @"merlai.editor-midi-drag";
    [_editorView addSubview:_editorDragView];
    NSArray *editorButtons = @[
      [self editorButton:@"指示を修正" action:@selector(returnToInstruction:)],
      [self editorButton:@"前案と比較" action:@selector(compareCandidate:)],
    ];
    NSArray<NSString *> *editorIDs = @[@"merlai.editor-undo", @"merlai.editor-compare"];
    for (NSUInteger i = 0; i < editorButtons.count; ++i) {
      NSButton *button = editorButtons[i];
      button.frame = NSMakeRect(16 + i * 184, 28, 174, 32);
      button.bezelStyle = NSBezelStyleRounded;
      button.accessibilityIdentifier = editorIDs[i];
      [_editorView addSubview:button];
    }
    self.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [self startPollingWithInterval:.25];
    [self restorePersistentState];
#if !defined(MERLAI_UI_TESTING)
    [self refreshProviders:nil];
    [self refreshCloudQuota:nil];
#endif
  }
  return self;
}
- (Phrase)phraseFromCandidate:(NSDictionary *)candidate {
  Phrase phrase{};
  NSData *data = candidate[@"phrase"];
  if (!DecodeSavedPhrase(data, phrase)) return Phrase{};
  return phrase;
}
- (NSData *)encodeEditorSnapshot {
  if (_providerPopup.selectedItem.representedObject) [self rememberModelSelection];
  NSMutableArray *candidates = [NSMutableArray arrayWithCapacity:_candidates.count];
  for (NSDictionary *candidate in _candidates) {
    NSMutableDictionary *copy = [candidate mutableCopy];
    copy[@"phrase"] = EncodeSavedPhrase([self phraseFromCandidate:candidate]);
    [candidates addObject:copy];
  }
  NSDictionary *state = @{
    @"version": @1,
    @"original": EncodeSavedPhrase(_original),
    @"current": EncodeSavedPhrase(_current),
    @"draft": EncodeSavedPhrase(_draft),
    @"hasDraft": @(_hasDraft),
    @"loaded": @(_loaded),
    @"candidates": candidates,
    @"selectedCandidateId": @(_selectedCandidateId),
    @"nextCandidateId": @(_nextCandidateId),
    @"loadedSourceId": @(_loadedSourceId),
    @"loadedSourceRevision": @(_loadedSourceRevision),
    @"loadedSourceName": _loadedSourceName ?: @"",
    @"loadedSourceKind": _loadedSourceKind ?: @"",
    @"capturedMeter": _capturedMeter ?: @{},
    @"contextSources": [_contextSources copy],
    @"continuationLength": @(_continuationLength.indexOfSelectedItem),
    @"repeatMotif": @(_continuationVariation.indexOfSelectedItem == 1),
    @"undo": @[],
    @"instruction": _instruction.string ?: @"",
    @"purpose": @(_purposePopup.indexOfSelectedItem),
    @"keyScale": @(_keyScalePopup.indexOfSelectedItem),
    @"provider": _selectedProviderId ?: @"",
    @"model": _modelPopup.selectedItem.representedObject ?: @"",
    @"modelSelections": _modelSelections ?: @{},
  };
  return [NSPropertyListSerialization dataWithPropertyList:state
    format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil];
}
- (void)savePersistentState {
  if (!_unit) return;
  NSData *data = [self encodeEditorSnapshot];
  if (data.length && data.length <= EditorSnapshotLimit)
    AudioUnitSetProperty(_unit, EditorSnapshot, 0, 0, data.bytes, (UInt32)data.length);
}
- (void)settingsChanged:(id)sender { [self savePersistentState]; }
- (void)textDidChange:(NSNotification *)notification {
  if (notification.object == _instruction && !_instruction.hasMarkedText) [self savePersistentState];
}
- (void)viewDidMoveToWindow {
  [super viewDidMoveToWindow];
  if (!self.window && _generationStarted) [self cancelGeneration:nil];
}
- (void)restorePersistentState {
  if (!_unit) return;
  NSMutableData *buffer = [NSMutableData dataWithLength:sizeof(UInt32) + EditorSnapshotLimit];
  UInt32 size = (UInt32)buffer.length;
  if (AudioUnitGetProperty(_unit, EditorSnapshot, 0, 0, buffer.mutableBytes, &size) != noErr ||
      size < sizeof(UInt32)) return;
  UInt32 length = *static_cast<const UInt32 *>(buffer.bytes);
  if (!length || length > size - sizeof(UInt32)) return;
  [self restoreEditorSnapshot:[buffer subdataWithRange:NSMakeRange(sizeof(UInt32), length)]];
}
- (void)restoreEditorSnapshot:(NSData *)data {
  if (!data.length || data.length > EditorSnapshotLimit) return;
  NSDictionary *state = [NSPropertyListSerialization propertyListWithData:data options:0 format:nil error:nil];
  if (![state isKindOfClass:NSDictionary.class] ||
      ![state[@"version"] isEqual:@1]) return;
  for (NSString *key in @[@"loaded", @"hasDraft", @"selectedCandidateId", @"nextCandidateId",
                         @"loadedSourceId", @"loadedSourceRevision", @"purpose", @"keyScale"])
    if (state[key] && ![state[key] isKindOfClass:NSNumber.class]) return;
  if (![state[@"candidates"] isKindOfClass:NSArray.class] ||
      ![state[@"undo"] isKindOfClass:NSArray.class]) return;
  Phrase original{}, current{}, draft{};
  if (!DecodeSavedPhrase(state[@"original"], original) ||
      !DecodeSavedPhrase(state[@"current"], current) ||
      !DecodeSavedPhrase(state[@"draft"], draft)) return;
  _original = original; _current = current; _draft = draft;
  _loaded = [state[@"loaded"] boolValue]; _hasDraft = [state[@"hasDraft"] boolValue];
  _selectedCandidateId = [state[@"selectedCandidateId"] unsignedLongLongValue];
  _nextCandidateId = [state[@"nextCandidateId"] unsignedLongLongValue];
  _selectedProviderId = [state[@"provider"] isKindOfClass:NSString.class] ? state[@"provider"] : nil;
  _modelSelections = [NSMutableDictionary dictionary];
  NSDictionary *selections = state[@"modelSelections"];
  if ([selections isKindOfClass:NSDictionary.class]) {
    for (NSString *provider in selections) {
      NSDictionary *selection = selections[provider];
      if ([selection isKindOfClass:NSDictionary.class] &&
          [selection[@"model"] isKindOfClass:NSString.class] &&
          [selection[@"effort"] isKindOfClass:NSString.class])
        _modelSelections[provider] = selection;
    }
  }
  _loadedSourceId = [state[@"loadedSourceId"] unsignedLongLongValue];
  _loadedSourceRevision = [state[@"loadedSourceRevision"] unsignedLongLongValue];
  _loadedSourceName = [state[@"loadedSourceName"] isKindOfClass:NSString.class] ? state[@"loadedSourceName"] : nil;
  _loadedSourceKind = [state[@"loadedSourceKind"] isKindOfClass:NSString.class] ? state[@"loadedSourceKind"] : nil;
  NSDictionary *meter = state[@"capturedMeter"];
  _capturedMeter = [meter isKindOfClass:NSDictionary.class] &&
    [meter[@"tempo"] isKindOfClass:NSNumber.class] &&
    [meter[@"signature"] isKindOfClass:NSString.class] ? meter : nil;
  [_contextSources removeAllObjects];
  NSNumber *continuationLength = state[@"continuationLength"];
  NSInteger lengthIndex = [continuationLength isKindOfClass:NSNumber.class] ? continuationLength.integerValue : 0;
  [_continuationLength selectItemAtIndex:lengthIndex >= 0 && lengthIndex < _continuationLength.numberOfItems ? lengthIndex : 0];
  NSNumber *repeat = state[@"repeatMotif"];
  [_continuationVariation selectItemAtIndex:[repeat isKindOfClass:NSNumber.class] && repeat.boolValue ? 1 : 0];
  if ([state[@"contextSources"] isKindOfClass:NSArray.class]) {
    for (NSDictionary *entry in state[@"contextSources"]) {
      if (![entry isKindOfClass:NSDictionary.class] ||
          ![@[@"chords", @"bass", @"drums", @"reference"] containsObject:entry[@"role"]] ||
          ![entry[@"sourceId"] isKindOfClass:NSNumber.class] ||
          ![entry[@"sourceRevision"] isKindOfClass:NSNumber.class]) continue;
      Phrase phrase{};
      if (!DecodeSavedPhrase(entry[@"phrase"], phrase) || !phrase.count) continue;
      [_contextSources addObject:entry];
      if (_contextSources.count == 4) break;
    }
  }
  [_candidates removeAllObjects];
  for (NSDictionary *candidate in state[@"candidates"]) {
    Phrase candidatePhrase{};
    if (![candidate isKindOfClass:NSDictionary.class] ||
        !DecodeSavedPhrase(candidate[@"phrase"], candidatePhrase)) continue;
    if (![candidate[@"id"] isKindOfClass:NSNumber.class] ||
        ![candidate[@"sourceId"] isKindOfClass:NSNumber.class] ||
        ![candidate[@"sourceRevision"] isKindOfClass:NSNumber.class]) continue;
    [_candidates addObject:candidate];
    if (_candidates.count > 5) [_candidates removeObjectAtIndex:0];
  }
  NSArray *history = state[@"undo"];
  if (history.count && current.count) {
    NSDictionary *legacy = nil;
    for (NSDictionary *card in _candidates) {
      Phrase candidate = [self phraseFromCandidate:card];
      if (candidate.count != current.count || candidate.start != current.start ||
          candidate.end != current.end) continue;
      BOOL identical = YES;
      for (uint32_t i = 0; i < current.count && identical; ++i) {
        const auto &a = candidate.notes[i], &b = current.notes[i];
        identical = a.start == b.start && a.end == b.end && a.pitch == b.pitch &&
                    a.channel == b.channel && a.velocity == b.velocity;
      }
      if (identical) { legacy = card; break; }
    }
    uint64_t selected = _selectedCandidateId;
    if (!legacy) [self addCandidate:current purpose:@"旧プロジェクトの候補" instruction:@"" explanation:@""];
    else _selectedCandidateId = [legacy[@"id"] unsignedLongLongValue];
    if (!_hasDraft) { _draft = current; _hasDraft = YES; }
    else _selectedCandidateId = selected;
    _current = _original;
  }
  _instruction.string = [state[@"instruction"] isKindOfClass:NSString.class] ? state[@"instruction"] : _instruction.string;
  NSInteger purpose = [state[@"purpose"] integerValue]; if (purpose >= 0 && purpose < _purposePopup.numberOfItems) [_purposePopup selectItemAtIndex:purpose];
  NSInteger keyScale = [state[@"keyScale"] integerValue]; if (keyScale >= 0 && keyScale < _keyScalePopup.numberOfItems) [_keyScalePopup selectItemAtIndex:keyScale];
  if (_loaded) {
    [_roll setOriginal:_original]; [_editorRoll setOriginal:_original];
    [_roll setProposal:_draft visible:_hasDraft];
    [_editorRoll setProposal:_draft visible:_hasDraft];
    _progress.doubleValue = 1;
    _captureSummary.stringValue = [NSString stringWithFormat:@"%u音を復元しました", _original.count];
    _activeSource.stringValue = [NSString stringWithFormat:@"使用中: %@", _loadedSourceName];
  }
  [self refreshCandidateCards];
  _plan.enabled = _loaded;
  [self setExportEnabled:_hasDraft];
}
- (void)refreshCandidateCards {
  for (NSUInteger slot = 0; slot < _candidateButtons.count; ++slot) {
    MerlaiButton *button = _candidateButtons[slot];
    if (slot >= _candidates.count) { button.hidden = YES; continue; }
    NSUInteger index = _candidates.count - 1 - slot;
    NSDictionary *candidate = _candidates[index];
    button.hidden = NO;
    button.state = [candidate[@"id"] unsignedLongLongValue] == _selectedCandidateId
      ? NSControlStateValueOn : NSControlStateValueOff;
    button.title = [NSString stringWithFormat:@"#%@ %@\n%@\n%@",
      candidate[@"id"], candidate[@"purpose"], candidate[@"summary"], candidate[@"instruction"]];
    button.accessibilityLabel = [NSString stringWithFormat:@"候補%@、%@、%@",
      candidate[@"id"], candidate[@"purpose"], candidate[@"summary"]];
  }
}
- (void)clearCandidates {
  [_candidates removeAllObjects]; _selectedCandidateId = 0;
  [self refreshCandidateCards];
  [self savePersistentState];
}
- (void)addCandidate:(const Phrase &)phrase purpose:(NSString *)purpose
          instruction:(NSString *)instruction explanation:(NSString *)explanation {
  NSData *data = [NSData dataWithBytes:&phrase length:sizeof(Phrase)];
  NSDictionary *candidate = @{@"id": @(++_nextCandidateId), @"phrase": data,
    @"purpose": purpose ?: @"編集", @"summary": PhraseSummary(phrase),
    @"instruction": instruction.length ? instruction : @"指示なし",
    @"explanation": explanation ?: @"", @"sourceId": @(_loadedSourceId),
    @"sourceRevision": @(_loadedSourceRevision)};
  [_candidates addObject:candidate];
  if (_candidates.count > 5) {
    // Keep the latest result for each role when an older result can be evicted.
    NSUInteger evict = 0;
    for (NSUInteger i = 0; i + 1 < _candidates.count; ++i) {
      BOOL hasLaterResult = NO;
      for (NSUInteger j = i + 1; j < _candidates.count; ++j)
        if ([_candidates[i][@"purpose"] isEqual:_candidates[j][@"purpose"]]) {
          hasLaterResult = YES;
          break;
        }
      if (hasLaterResult) { evict = i; break; }
    }
    [_candidates removeObjectAtIndex:evict];
  }
  _selectedCandidateId = [candidate[@"id"] unsignedLongLongValue];
  [self refreshCandidateCards];
}
- (void)selectCandidate:(NSButton *)sender {
  NSUInteger slot = sender.tag - 8000;
  if (slot >= _candidates.count) return;
  NSDictionary *candidate = _candidates[_candidates.count - 1 - slot];
  if ([candidate[@"sourceId"] unsignedLongLongValue] != _loadedSourceId ||
      [candidate[@"sourceRevision"] unsignedLongLongValue] != _loadedSourceRevision) {
    _message.stringValue = @"入力元が更新されています。この候補は選択できません。"; return;
  }
  _selectedCandidateId = [candidate[@"id"] unsignedLongLongValue];
  _draft = [self phraseFromCandidate:candidate]; _hasDraft = _draft.count > 0;
  [_roll setProposal:_draft visible:_hasDraft];
  [_editorRoll setOriginal:_original]; [_editorRoll setProposal:_draft visible:_hasDraft];
  [self setExportEnabled:_hasDraft];
  [self refreshCandidateCards];
  _message.stringValue = [NSString stringWithFormat:
    @"候補#%@を選択: 原案 %u音 → 候補 %u音。Logicへドラッグできます。",
    candidate[@"id"], _original.count, _draft.count];
  [self savePersistentState];
}
- (void)compareCandidate:(id)sender {
  if (!_selectedCandidateId || !_candidates.count) {
    _message.stringValue = @"比較する候補カードを選んでください。"; return;
  }
  NSUInteger selectedIndex = NSNotFound;
  for (NSUInteger i = 0; i < _candidates.count; ++i)
    if ([_candidates[i][@"id"] unsignedLongLongValue] == _selectedCandidateId) {
      selectedIndex = i; break;
    }
  if (selectedIndex == NSNotFound) return;
  NSDictionary *selected = _candidates[selectedIndex];
  Phrase candidate = [self phraseFromCandidate:selected];
  Phrase baseline = selectedIndex > 0 ? [self phraseFromCandidate:_candidates[selectedIndex - 1]]
                                      : _original;
  NSString *baselineName = selectedIndex > 0
    ? [NSString stringWithFormat:@"候補#%@", _candidates[selectedIndex - 1][@"id"]]
    : @"原案";
  bool matchedCandidate[Capacity]{};
  bool matchedBaseline[Capacity]{};
  uint32_t retained = 0;
  for (uint32_t i = 0; i < baseline.count; ++i) {
    for (uint32_t j = 0; j < candidate.count; ++j) {
      if (matchedCandidate[j]) continue;
      const Note &a = baseline.notes[i], &b = candidate.notes[j];
      if (a.pitch == b.pitch && a.channel == b.channel &&
          std::abs(a.start - b.start) < .000001 && std::abs(a.end - b.end) < .000001) {
        matchedCandidate[j] = matchedBaseline[i] = true; ++retained; break;
      }
    }
  }
  // Reserve exact matches first. Infer time shifts only among remaining notes.
  uint32_t moved = 0;
  for (uint32_t i = 0; i < baseline.count; ++i) {
    if (matchedBaseline[i]) continue;
    const Note &a = baseline.notes[i];
    for (uint32_t j = 0; j < candidate.count; ++j) {
      if (matchedCandidate[j]) continue;
      const Note &b = candidate.notes[j];
      if (a.pitch == b.pitch && a.channel == b.channel &&
          std::abs((a.end - a.start) - (b.end - b.start)) < .000001) {
        matchedCandidate[j] = true; ++moved; break;
      }
    }
  }
  double baselineVelocity = 0, candidateVelocity = 0;
  for (uint32_t i = 0; i < baseline.count; ++i) baselineVelocity += baseline.notes[i].velocity;
  for (uint32_t i = 0; i < candidate.count; ++i) candidateVelocity += candidate.notes[i].velocity;
  if (baseline.count) baselineVelocity /= baseline.count;
  if (candidate.count) candidateVelocity /= candidate.count;
  NSString *comparison = [NSString stringWithFormat:
    @"候補比較 — %@と候補#%@: 維持 %u音・移動 %u音・追加 %u音・削除 %u音。音域 %@ → %@。平均ベロシティ %+.0f。",
    baselineName, selected[@"id"], retained, moved, candidate.count - retained - moved,
    baseline.count - retained - moved, PhraseSummary(baseline), PhraseSummary(candidate),
    candidateVelocity - baselineVelocity];
  [self appendConversationRole:@"assistant" content:comparison];
  _message.stringValue = @"選択候補を前案とローカル比較しました。";
}
- (void)changeTab:(NSSegmentedControl *)sender {
  BOOL editing = sender.selectedSegment == 1;
  _generationView.hidden = editing;
  _editorView.hidden = !editing;
  if (editing) [self.window makeFirstResponder:nil];
}
- (void)returnToInstruction:(id)sender {
  _tabs.selectedSegment = 0; [self changeTab:_tabs];
  [self.window makeFirstResponder:_instruction];
}
- (void)setExportEnabled:(BOOL)enabled {
  _midiDragView.enabled = _editorDragView.enabled = enabled;
  _saveMIDIButton.enabled = _showMIDIButton.enabled = enabled;
  _lastMIDIURL = nil;
}
- (Phrase)exportPhrase { return _hasDraft ? _draft : _current; }
- (NSURL *)writeCandidateToURL:(NSURL *)url error:(NSError **)error {
  Phrase exportPhrase = [self exportPhrase];
  std::vector<uint8_t> bytes = merlai_midi_file(exportPhrase);
  NSData *data = [NSData dataWithBytes:bytes.data() length:bytes.size()];
  if (![data writeToURL:url options:NSDataWritingAtomic error:error]) return nil;
  _lastMIDIURL = url;
  return url;
}
- (NSURL *)midiDragURL {
  NSString *name = [NSString stringWithFormat:@"Merlai-%llu-candidate.mid",
    (unsigned long long)_instanceId];
  NSURL *url = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:name]];
  NSError *error = nil;
  if (![self writeCandidateToURL:url error:&error]) {
    _message.stringValue = [NSString stringWithFormat:@"MIDIを書き出せませんでした: %@",
      error.localizedDescription];
    return nil;
  }
  _message.stringValue = @"ドラッグ中です。Logicの目的トラック・目的小節へドロップしてください。";
  return url;
}
- (void)saveMIDI:(id)sender {
  NSSavePanel *panel = [NSSavePanel savePanel];
  panel.nameFieldStringValue = @"Merlai Candidate.mid";
  panel.allowedContentTypes = @[UTTypeMIDI];
  [panel beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse response) {
    if (response != NSModalResponseOK) return;
    NSError *error = nil;
    if ([self writeCandidateToURL:panel.URL error:&error])
      self->_message.stringValue = @"MIDIファイルを保存しました。";
    else
      self->_message.stringValue = [NSString stringWithFormat:@"MIDIを保存できませんでした: %@",
        error.localizedDescription];
  }];
}
- (void)showMIDI:(id)sender {
  NSURL *url = _lastMIDIURL ?: [self midiDragURL];
  if (url) [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[url]];
}
- (void)dealloc { [_generationTimer invalidate]; [_modelTask terminate]; }
- (void)renameSource:(id)sender {
  merlai_link_rename(_instanceId, _sourceName.stringValue.UTF8String);
  _sourcesSignature = 0;
}
- (void)refreshSources {
#if defined(MERLAI_UI_TESTING)
  ++_testSourceRefreshes;
#endif
  LinkSourceInfo entries[64]{};
  size_t count = std::min<size_t>(merlai_link_list(_instanceId, entries, 64), 64);
  uint64_t signature = count;
  for (size_t i = 0; i < count; ++i)
    signature ^= entries[i].id * 1099511628211ULL ^ entries[i].revision;
  if (signature == _sourcesSignature) return;
  NSDictionary *selectedInfo = _sourcePopup.selectedItem.representedObject;
  uint64_t selected = [selectedInfo[@"id"] unsignedLongLongValue];
  [_sourcePopup removeAllItems];
  [_sourcePopup addItemWithTitle:@"入力元: このトラック"];
  _sourcePopup.lastItem.representedObject = nil;
  for (size_t i = 0; i < count; ++i) {
    NSString *name = [NSString stringWithUTF8String:entries[i].name];
    NSString *kind = entries[i].kind == 1 ? @"音声" : @"MIDI";
    [_sourcePopup addItemWithTitle:[NSString stringWithFormat:@"入力元: %@ [%@] (%u)", name, kind, entries[i].count]];
    _sourcePopup.lastItem.representedObject = @{@"id": @(entries[i].id), @"name": name,
      @"kind": kind, @"revision": @(entries[i].revision)};
    if (entries[i].id == selected) [_sourcePopup selectItem:_sourcePopup.lastItem];
  }
  _sourcesSignature = signature;
}
- (OSStatus)readCaptureInfo:(CaptureInfo *)info {
#if defined(MERLAI_UI_TESTING)
  if (_useTestCapture) { ++_testCaptureReads; *info = _testCapture; return noErr; }
#endif
  UInt32 size = sizeof(*info);
  return AudioUnitGetProperty(_unit, CaptureProgress, 0, 0, info, &size);
}
- (OSStatus)readCapturedPhrase:(Phrase *)phrase {
#if defined(MERLAI_UI_TESTING)
  if (_useTestCapture) { ++_testPhraseReads; *phrase = _testCapturedPhrase; return noErr; }
#endif
  UInt32 size = sizeof(*phrase);
  return AudioUnitGetProperty(_unit, ReadPhrase, 0, 0, phrase, &size);
}
- (void)poll {
  // Capture is independent from text entry. Keep progress and completion
  // flowing while an IME owns the first responder, but defer rebuilding the
  // source menu until editing ends.
  MerlaiUITiming timing("generator.poll");
  [self presentCapturedPhrase];
  if (self.presentationVisible && !MerlaiIsEditingTextInView(self)) [self refreshSources];
  CaptureInfo info{};
  if ([self readCaptureInfo:&info] != noErr) { self.capturePending = NO; return; }
  self.capturePending = info.state == Armed || info.state == Capturing ||
    (info.state == Ready && (!_loaded || _captureRequested));
  if (!self.presentationVisible && info.state != Ready) return;
  if (info.state == Capturing && info.end > info.start) {
    _progress.doubleValue = std::clamp(
      (info.position - info.start) / (info.end - info.start), 0., 1.);
    _captureSummary.stringValue = [NSString stringWithFormat:
      @"%@ → %@  •  取り込み中 %u音", BeatLabel(info.start),
      BeatLabel(info.end), info.count];
    _message.stringValue = @"取り込み中です。このままサイクル右端まで再生してください。";
  } else if (info.state == Armed) {
    _progress.doubleValue = 0;
    _captureSummary.stringValue = @"待機中 — 再生位置をサイクル先頭へ移動して再生";
  } else if (info.state == Ready && (!_loaded || _captureRequested)) {
    if ([self readCapturedPhrase:&_original] == noErr) {
      [self invalidateGeneration]; _hasDraft = false;
      _current = _original; _loaded = true; _captureRequested = NO;
      _loadedSourceId = _instanceId; _loadedSourceRevision = 0;
      _loadedSourceName = _sourceName.stringValue; _loadedSourceKind = @"MIDI";
      [self rememberCaptureMeter];
      [self clearCandidates];
      merlai_link_rename(_instanceId, _sourceName.stringValue.UTF8String);
      merlai_link_publish(_instanceId, _original);
      _sourcesSignature = 0;
      _capturePresentationPending = YES;
      self.capturePending = NO;
      [self presentCapturedPhrase];
    }
  } else if (info.state == Failed) {
    _captureRequested = NO;
    _progress.doubleValue = 0;
    _captureSummary.stringValue = @"取り込み失敗 — ノートを含むサイクルを確認";
    _message.stringValue =
      @"サイクル範囲とリージョン内のノートを確認し、もう一度取り込んでください。";
  }
}
- (void)presentCapturedPhrase {
  if (!self.presentationVisible || !_capturePresentationPending) return;
  _capturePresentationPending = NO;
  _generateButton.enabled = YES;
  _progress.doubleValue = 1;
  _captureSummary.stringValue = [NSString stringWithFormat:
    @"%@ → %@  •  %u音を取り込み済み", BeatLabel(_original.start),
    BeatLabel(_original.end), _original.count];
  _activeSource.stringValue = [NSString stringWithFormat:@"使用中: %@ [MIDI]・%@・このトラック",
    _loadedSourceName, PhraseSummary(_original)];
  [_roll setOriginal:_original]; [_roll setProposal:_original visible:NO];
  [_editorRoll setOriginal:_original]; [_editorRoll setProposal:_original visible:NO];
  _plan.enabled = YES;
  [self setExportEnabled:NO];
  _message.stringValue =
    @"取り込み完了。青い原案を確認し、変更指示を書いて「変更内容を確認」を押してください。";
}
- (void)clearContextSources:(id)sender {
  [_contextSources removeAllObjects];
  _message.stringValue = @"追加文脈をクリアしました。";
  [self savePersistentState];
}
- (void)addContextSource:(id)sender {
  NSDictionary *selected = _sourcePopup.selectedItem.representedObject;
  NSNumber *source = selected[@"id"];
  Phrase phrase{};
  uint64_t revision = 0;
  if (!_loaded || !source || source.unsignedLongLongValue == _loadedSourceId ||
      !merlai_link_read(source.unsignedLongLongValue, phrase, revision) ||
      !phrase.count || phrase.end <= _original.start || phrase.start >= _original.end) {
    _message.stringValue = @"原案を読み込み、同じ区間と重なる別の入力元を選んでください。";
    return;
  }
  NSString *role = @[@"chords", @"bass", @"drums", @"reference"][_contextRole.indexOfSelectedItem];
  NSUInteger previous = [_contextSources indexOfObjectPassingTest:^BOOL(NSDictionary *entry, NSUInteger index, BOOL *stop) {
    return [entry[@"sourceId"] isEqual:source];
  }];
  NSDictionary *entry = @{@"role": role, @"sourceId": source, @"sourceRevision": @(revision),
                          @"phrase": EncodeSavedPhrase(phrase)};
  if (previous != NSNotFound) _contextSources[previous] = entry;
  else if (_contextSources.count < 4) [_contextSources addObject:entry];
  else { _message.stringValue = @"追加文脈は4件までです。"; return; }
  _message.stringValue = [NSString stringWithFormat:@"追加文脈: %lu件。", (unsigned long)_contextSources.count];
  [self savePersistentState];
}
- (void)loadSource:(id)sender {
  NSDictionary *represented = _sourcePopup.selectedItem.representedObject;
  uint64_t source = [represented[@"id"] unsignedLongLongValue];
  if (!source) {
    _message.stringValue = @"このトラックでは「フレーズを取り込む」を使ってください。";
    return;
  }
  uint64_t revision = 0;
  Phrase linked{};
  if (!merlai_link_read(source, linked, revision)) {
    _message.stringValue = @"入力元を読み込めませんでした。入力元で取り込みを完了してください。";
    return;
  }
  [self invalidateGeneration]; _generateButton.enabled = YES; _hasDraft = false;
  _original = _current = linked; _loaded = true;
  [self clearCandidates];
  _loadedSourceId = source; _loadedSourceRevision = revision;
  _loadedSourceName = represented[@"name"] ?: @"別トラック";
  _loadedSourceKind = represented[@"kind"] ?: @"MIDI";
  [self rememberCaptureMeter];
  [self savePersistentState];
  [_roll setOriginal:_original]; [_roll setProposal:_original visible:NO];
  [_editorRoll setOriginal:_original]; [_editorRoll setProposal:_original visible:NO];
  _progress.doubleValue = 1;
  _captureSummary.stringValue = [NSString stringWithFormat:@"%@ → %@  •  別トラックから%u音",
    BeatLabel(linked.start), BeatLabel(linked.end), linked.count];
  _activeSource.stringValue = [NSString stringWithFormat:@"使用中: %@ [%@]・%@・rev %llu",
    _loadedSourceName, _loadedSourceKind, PhraseSummary(linked),
    (unsigned long long)_loadedSourceRevision];
  _plan.enabled = YES;
  [self setExportEnabled:NO];
  _message.stringValue = @"別トラックの入力を読み込みました。生成目的を選び「候補を生成」を押してください。";
}
- (void)arm:(id)sender {
  UInt32 value = 1;
  if (AudioUnitSetProperty(_unit, Arm, 0, 0, &value, sizeof(value)) == noErr) {
    [self invalidateGeneration]; _generateButton.enabled = YES;
    _capturePresentationPending = NO;
    self.capturePending = YES;
    _captureRequested = YES;
    _activeSource.stringValue = @"使用中: 取り込み待機中";
    _captureSummary.stringValue = @"待機中 — 再生位置をサイクル先頭へ移動して再生";
    _message.stringValue = @"取り込み待機中です。Logicをサイクル先頭から再生してください。";
  }
}
- (void)plan:(id)sender {
  if (!_loaded) { _message.stringValue = @"先に原案を取り込んでください。"; return; }
  Phrase preview = _original;
  int n = merlai_edit(_original.notes.data(), _original.count,
    _original.end - _original.start, _instruction.string.UTF8String,
    preview.notes.data());
  if (n <= 0) {
    _message.stringValue =
      @"指示を解釈できませんでした。「後半だけ半分に」「休符を増やして」などを試してください。";
    return;
  }
  _draft = preview;
  _draft.count = n; [_roll setProposal:_draft visible:YES];
  [_editorRoll setOriginal:_original]; [_editorRoll setProposal:_draft visible:YES];
  [self addCandidate:_draft purpose:@"編集" instruction:_instruction.string
         explanation:@"内蔵ルールによるプレビュー"];
  _message.stringValue = [NSString stringWithFormat:
    @"プレビュー: 青 %u音 → オレンジ %d音。Logicへドラッグできます。",
    _original.count, n];
  _hasDraft = true; [self setExportEnabled:YES];
  [self savePersistentState];
}
- (NSString *)bridgePath {
  CFBundleRef bundle = CFBundleGetBundleWithIdentifier(
    CFSTR("io.github.yoshitake945.Merlai.MidiFX"));
  NSURL *url = bundle ? CFBridgingRelease(CFBundleCopyExecutableURL(bundle)) : nil;
  return url ? [[url URLByDeletingLastPathComponent].path
    stringByAppendingPathComponent:@"ModelBridge"] : @"";
}
- (NSData *)runBridge:(NSArray<NSString *> *)arguments input:(NSData *)input
                error:(NSString **)error {
  NSString *path = [self bridgePath];
  if (![[NSFileManager defaultManager] isExecutableFileAtPath:path]) {
    if (error) *error = @"ModelBridgeが見つかりません。MIDI FXを再ビルドしてください。";
    return nil;
  }
  NSTask *task = [[NSTask alloc] init];
  task.executableURL = [NSURL fileURLWithPath:path]; task.arguments = arguments;
  NSPipe *inPipe = [NSPipe pipe], *outPipe = [NSPipe pipe], *errPipe = [NSPipe pipe];
  task.standardInput = inPipe; task.standardOutput = outPipe; task.standardError = errPipe;
  NSError *launchError = nil;
  if (![task launchAndReturnError:&launchError]) {
    if (error) *error = launchError.localizedDescription; return nil;
  }
  if (input.length) [inPipe.fileHandleForWriting writeData:input];
  [inPipe.fileHandleForWriting closeFile];
  NSData *result = [outPipe.fileHandleForReading readDataToEndOfFile];
  [task waitUntilExit];
  if (task.terminationStatus != 0) {
    NSData *diagnostic = [errPipe.fileHandleForReading readDataToEndOfFile];
    if (error) *error = [[NSString alloc] initWithData:diagnostic
      encoding:NSUTF8StringEncoding] ?: @"ModelBridgeが停止しました。";
    return nil;
  }
  return result;
}
- (NSString *)quotaResetText:(NSNumber *)timestamp {
  if (![timestamp isKindOfClass:NSNumber.class]) return @"不明";
  NSDateFormatter *formatter = [[NSDateFormatter alloc] init];
  formatter.locale = [NSLocale localeWithLocaleIdentifier:@"ja_JP"];
  formatter.dateFormat = @"M/d H:mm";
  return [formatter stringFromDate:[NSDate dateWithTimeIntervalSince1970:timestamp.doubleValue]];
}
- (void)showCloudQuota:(NSDictionary *)quota {
  NSDictionary *primary = quota[@"primary"], *secondary = quota[@"secondary"];
  if (![primary isKindOfClass:NSDictionary.class] &&
      ![secondary isKindOfClass:NSDictionary.class]) {
    _quotaLabel.stringValue = @"Codex利用枠: 取得できません";
    _quotaLabel.textColor = NSColor.secondaryLabelColor;
    _quotaLabel.toolTip = @"Codexへログインし、更新を押してください。";
    return;
  }
  double primaryUsed = [primary[@"usedPercent"] doubleValue];
  double secondaryUsed = [secondary[@"usedPercent"] doubleValue];
  _quotaLabel.stringValue = [NSString stringWithFormat:@"Codex 5h残%.0f%%・週残%.0f%%",
    std::max(0.0, 100.0 - primaryUsed), std::max(0.0, 100.0 - secondaryUsed)];
  NSString *plan = [quota[@"planType"] isKindOfClass:NSString.class]
    ? [quota[@"planType"] capitalizedString] : @"契約";
  _quotaLabel.toolTip = [NSString stringWithFormat:
    @"%@ • 5時間 %.0f%%使用（%@リセット） • 週間 %.0f%%使用（%@リセット）",
    plan, primaryUsed, [self quotaResetText:primary[@"resetsAt"]],
    secondaryUsed, [self quotaResetText:secondary[@"resetsAt"]]];
  BOOL allowed = ![quota[@"ordinaryUsageAllowed"] isKindOfClass:NSNumber.class] ||
    [quota[@"ordinaryUsageAllowed"] boolValue];
  double maxUsed = std::max(primaryUsed, secondaryUsed);
  _quotaLabel.textColor = !allowed || maxUsed >= 100 ? NSColor.systemRedColor
    : maxUsed >= 80 ? NSColor.systemOrangeColor : NSColor.secondaryLabelColor;
  _quotaLabel.accessibilityLabel = [NSString stringWithFormat:@"Codex契約利用枠、%@、%@",
    _quotaLabel.stringValue, _quotaLabel.toolTip];
}
- (void)refreshCloudQuota:(id)sender {
  _quotaLabel.stringValue = @"Codex利用枠: 読み込み中…";
  __weak MerlaiPhrasePanel *weakSelf = self;
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
    NSString *error = nil;
    NSData *data = [weakSelf runBridge:@[@"limits", @"codex"] input:nil error:&error];
    NSDictionary *quota = data
      ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    dispatch_async(dispatch_get_main_queue(), ^{
      MerlaiPhrasePanel *panel = weakSelf;
      if (!panel) return;
      if ([quota isKindOfClass:NSDictionary.class]) [panel showCloudQuota:quota];
      else {
        panel->_quotaLabel.stringValue = @"Codex利用枠: 取得できません";
        panel->_quotaLabel.textColor = NSColor.secondaryLabelColor;
        panel->_quotaLabel.toolTip = error.length ? error : @"Codexへログインしてください。";
      }
    });
  });
}
- (void)setGenerationStage:(NSString *)stage message:(NSString *)message {
  _generationStage = message.length ? message : stage;
  if (!_generationStarted) _generationStarted = [NSDate date];
  if (!self.presentationVisible) return;
  NSTimeInterval elapsed = -[_generationStarted timeIntervalSinceNow];
  _message.stringValue = [NSString stringWithFormat:@"%@（%.1f秒）", _generationStage, elapsed];
}
- (void)startGenerationProgress {
  _generationStarted = [NSDate date]; _generationStage = @"MIDIと指示を準備しています";
  _cancelButton.hidden = NO; _builtinButton.hidden = YES;
  [self presentationVisibilityChanged];
}
- (void)presentationVisibilityChanged {
  [_generationTimer invalidate]; _generationTimer = nil;
  if (!self.presentationVisible || !_generationStarted) return;
  [self setGenerationStage:@"generating" message:_generationStage];
  __weak MerlaiPhrasePanel *weakSelf = self;
  _generationTimer = [NSTimer timerWithTimeInterval:.25 repeats:YES block:^(NSTimer *timer) {
    MerlaiPhrasePanel *panel = weakSelf;
    if (panel && panel->_generationStarted)
      [panel setGenerationStage:@"generating" message:panel->_generationStage];
  }];
  _generationTimer.tolerance = .08;
  [NSRunLoop.mainRunLoop addTimer:_generationTimer forMode:NSRunLoopCommonModes];
}
- (void)stopGenerationProgress {
  [_generationTimer invalidate]; _generationTimer = nil; _generationStarted = nil;
  _cancelButton.hidden = YES; _modelTask = nil;
}
- (void)invalidateGeneration {
  ++_generationRevision;
  if (_modelTask.running) [_modelTask terminate];
  [self stopGenerationProgress];
}
- (void)cancelGeneration:(id)sender {
  [self invalidateGeneration];
  _generateButton.enabled = _plan.enabled = YES;
  _message.stringValue = @"生成を中止しました。既存の候補は変更していません。";
  _assistantMessage.string = @"生成を中止しました。";
}
- (NSDictionary *)runBridgeStreaming:(NSDictionary *)request revision:(uint64_t)revision
                               error:(NSString **)error {
  NSString *path = [self bridgePath];
  if (![[NSFileManager defaultManager] isExecutableFileAtPath:path]) {
    if (error) *error = @"ModelBridgeが見つかりません。"; return nil;
  }
  NSTask *task = [[NSTask alloc] init]; task.executableURL = [NSURL fileURLWithPath:path];
  task.arguments = @[@"generate-stream"];
  NSPipe *inPipe = [NSPipe pipe], *outPipe = [NSPipe pipe];
  task.standardInput = inPipe; task.standardOutput = outPipe;
  task.standardError = [NSFileHandle fileHandleWithNullDevice];
  NSError *launchError = nil;
  if (![task launchAndReturnError:&launchError]) {
    if (error) *error = launchError.localizedDescription; return nil;
  }
  __weak MerlaiPhrasePanel *weakPanel = self;
  dispatch_async(dispatch_get_main_queue(), ^{
    MerlaiPhrasePanel *panel = weakPanel;
    if (panel && panel->_generationRevision == revision) panel->_modelTask = task;
    else if (task.running) [task terminate];
  });
  __weak NSTask *weakTask = task;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 300 * NSEC_PER_SEC),
                 dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
    NSTask *runningTask = weakTask;
    if (runningTask.running) [runningTask terminate];
  });
  NSData *body = [NSJSONSerialization dataWithJSONObject:request options:0 error:nil];
  [inPipe.fileHandleForWriting writeData:body error:nil];
  [inPipe.fileHandleForWriting closeFile];
  NSMutableData *buffer = [NSMutableData data]; NSDictionary *result = nil;
  while (true) {
    NSData *chunk = [outPipe.fileHandleForReading availableData];
    if (!chunk.length) break;
    [buffer appendData:chunk];
    while (true) {
      const uint8_t *bytes = (const uint8_t *)buffer.bytes;
      NSUInteger newline = NSNotFound;
      for (NSUInteger i = 0; i < buffer.length; ++i) if (bytes[i] == '\n') { newline = i; break; }
      if (newline == NSNotFound) break;
      NSData *line = [buffer subdataWithRange:NSMakeRange(0, newline)];
      [buffer replaceBytesInRange:NSMakeRange(0, newline + 1) withBytes:nullptr length:0];
      NSDictionary *event = [NSJSONSerialization JSONObjectWithData:line options:0 error:nil];
      if (![event isKindOfClass:NSDictionary.class]) continue;
      if ([event[@"type"] isEqual:@"status"]) {
        NSString *stage = [event[@"stage"] isKindOfClass:NSString.class] ? event[@"stage"] : @"generating";
        NSString *message = [event[@"message"] isKindOfClass:NSString.class] ? event[@"message"] : @"生成中";
        dispatch_async(dispatch_get_main_queue(), ^{
          MerlaiPhrasePanel *panel = weakPanel;
          if (panel && panel->_generationRevision == revision)
            [panel setGenerationStage:stage message:message];
        });
      } else if ([event[@"type"] isEqual:@"result"]) {
        if (![event[@"result"] isKindOfClass:NSDictionary.class]) continue;
        NSMutableDictionary *value = [event[@"result"] mutableCopy];
        if (event[@"usage"]) value[@"usage"] = event[@"usage"];
        result = value;
      }
      else if ([event[@"type"] isEqual:@"error"] && error &&
               [event[@"message"] isKindOfClass:NSString.class]) *error = event[@"message"];
    }
  }
  [task waitUntilExit];
  if (!result && error && !*error) {
    *error = @"ModelBridgeが結果を返さず終了しました。";
  }
  return result;
}
- (void)refreshProviders:(id)sender {
  NSString *endpoint = _endpointField.stringValue;
  [[NSUserDefaults standardUserDefaults] setObject:endpoint forKey:@"MerlaiModelEndpoint"];
  _providerPopup.enabled = NO;
  __weak MerlaiPhrasePanel *weakSelf = self;
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
    NSString *error = nil;
    NSMutableArray *arguments = [NSMutableArray arrayWithObject:@"providers"];
    if (endpoint.length) [arguments addObject:endpoint];
    NSData *data = [weakSelf runBridge:arguments input:nil error:&error];
    NSArray *providers = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    dispatch_async(dispatch_get_main_queue(), ^{
      MerlaiPhrasePanel *panel = weakSelf; if (!panel) return;
      [panel setProviders:providers error:error];
    });
  });
}
- (void)setProviders:(NSArray *)providers error:(NSString *)error {
  if (_providerPopup.selectedItem.representedObject) [self rememberModelSelection];
  _providers = [providers isKindOfClass:NSArray.class] ? providers : @[];
  [_providerPopup removeAllItems];
  [_providerPopup addItemWithTitle:@"内蔵ルール"];
  for (NSDictionary *provider in _providers) {
    NSString *state = [provider[@"available"] boolValue] ? @"" : @"（利用不可）";
    NSString *location = [provider[@"locality"] isEqual:@"local"] ? @"ローカル" : @"クラウド";
    [_providerPopup addItemWithTitle:[NSString stringWithFormat:@"%@ [%@]%@",
      provider[@"displayName"], location, state]];
    _providerPopup.lastItem.representedObject = provider;
    if ([provider[@"id"] isEqual:_selectedProviderId])
      [_providerPopup selectItem:_providerPopup.lastItem];
  }
  _providerPopup.enabled = YES;
  [self providerChanged:nil];
  if (error.length) _message.stringValue = error;
}
- (void)rememberModelSelection {
  if (!_modelSelections) _modelSelections = [NSMutableDictionary dictionary];
  if (_selectedProviderId) _modelSelections[_selectedProviderId] = @{
    @"model": _modelPopup.selectedItem.representedObject ?: @"",
    @"effort": _effortPopup.selectedItem.representedObject ?: @""};
}
- (void)providerChanged:(id)sender {
  if (sender) [self rememberModelSelection];
  NSDictionary *provider = _providerPopup.selectedItem.representedObject;
  _selectedProviderId = provider[@"id"];
  NSDictionary *saved = _modelSelections[_selectedProviderId ?: @""];
  [_modelPopup removeAllItems];
  BOOL codex = [_selectedProviderId isEqual:@"codex"];
  if (!provider || codex || ![provider[@"models"] count]) {
    [_modelPopup addItemWithTitle:codex ? @"Codexの既定" : provider ? @"既定モデル" : @"自動"];
    _modelPopup.lastItem.representedObject = @"";
  }
  for (NSDictionary *model in provider[@"models"]) {
    [_modelPopup addItemWithTitle:model[@"displayName"] ?: model[@"id"]];
    _modelPopup.lastItem.representedObject = model[@"id"];
    if ([model[@"id"] isEqual:saved[@"model"]]) [_modelPopup selectItem:_modelPopup.lastItem];
  }
  _modelPopup.enabled = [provider[@"available"] boolValue];
  [self modelChanged:nil];
  for (NSMenuItem *item in _effortPopup.itemArray)
    if ([item.representedObject isEqual:saved[@"effort"]]) [_effortPopup selectItem:item];
  _message.stringValue = provider[@"detail"] ?: @"モデル提供元を選択しました。";
  if (sender) [self savePersistentState];
}
- (void)modelChanged:(id)sender {
  NSString *previous = _effortPopup.selectedItem.representedObject;
  [_effortPopup removeAllItems];
  [_effortPopup addItemWithTitle:@"推論: 既定"];
  _effortPopup.lastItem.representedObject = @"";
  NSDictionary *provider = _providerPopup.selectedItem.representedObject;
  if ([provider[@"id"] isEqual:@"codex"]) {
    for (NSDictionary *model in provider[@"models"]) {
      if (![model[@"id"] isEqual:_modelPopup.selectedItem.representedObject]) continue;
      NSString *defaultEffort = model[@"defaultReasoningEffort"];
      if ([defaultEffort isKindOfClass:NSString.class])
        _effortPopup.lastItem.title = [NSString stringWithFormat:@"推論: 既定 (%@)", defaultEffort];
      for (NSString *effort in model[@"supportedReasoningEfforts"]) {
        [_effortPopup addItemWithTitle:[@"推論: " stringByAppendingString:effort]];
        _effortPopup.lastItem.representedObject = effort;
        if (sender && [effort isEqual:previous]) [_effortPopup selectItem:_effortPopup.lastItem];
      }
    }
  }
  _effortPopup.enabled = _effortPopup.numberOfItems > 1 && _modelPopup.enabled;
  if (sender) [self savePersistentState];
}
- (void)rememberCaptureMeter {
  MusicalContext context{}; UInt32 size = sizeof(context);
  if (_unit) AudioUnitGetProperty(_unit, CurrentMusicalContext, 0, 0, &context, &size);
  _capturedMeter = @{@"tempo": @(context.tempo),
    @"signature": [NSString stringWithFormat:@"%g/%u", context.numerator, context.denominator]};
}
- (NSArray *)wireNotes:(const Phrase &)input {
  NSMutableArray *notes = [NSMutableArray arrayWithCapacity:input.count];
  for (uint32_t i = 0; i < input.count; ++i) {
    const Note &n = input.notes[i];
    [notes addObject:@{@"start": @(n.start), @"end": @(n.end), @"pitch": @(n.pitch),
      @"velocity": @(n.velocity), @"channel": @(n.channel)}];
  }
  return notes;
}
- (Phrase)contextPhrase:(NSDictionary *)entry alignedTo:(const Phrase &)input {
  Phrase source{}, aligned{};
  if (!DecodeSavedPhrase(entry[@"phrase"], source)) return aligned;
  const double offset = source.start - input.start;
  const double span = input.end - input.start;
  for (uint32_t i = 0; i < source.count; ++i) {
    Note note = source.notes[i];
    note.start = std::max(0., note.start + offset);
    note.end = std::min(span, note.end + offset);
    if (note.end > note.start) aligned.notes[aligned.count++] = note;
  }
  return aligned;
}
- (double)targetSpanFor:(const Phrase &)input purpose:(uint32_t)purpose {
  const double originalSpan = input.end - input.start;
  if (purpose != 4) return originalSpan;
  NSInteger selection = _continuationLength.indexOfSelectedItem;
  if (selection <= 0) return originalSpan * 2;
  double numerator = 4;
  unsigned denominator = 4;
  NSString *signature = _capturedMeter[@"signature"];
  if (signature.length) {
    double beats = 0;
    unsigned unit = 0;
    if (sscanf(signature.UTF8String, "%lf/%u", &beats, &unit) == 2 &&
        std::isfinite(beats) && beats > 0 && beats <= 64 && unit > 0 && unit <= 128) {
      numerator = beats;
      denominator = unit;
    }
  }
  return originalSpan + (selection + 1) * numerator * 4. / denominator;
}
- (NSDictionary *)resolvedKeyFor:(const Phrase &)input {
  id selection = _keyScalePopup.selectedItem.representedObject;
  if (![selection isEqual:@"auto"]) return selection;
  double weights[12]{};
  double total = 0;
  for (uint32_t i = 0; i < input.count; ++i) {
    const auto &note = input.notes[i];
    const double weight = note.end - note.start;
    if (weight <= 0) continue;
    weights[note.pitch % 12] += weight;
    total += weight;
  }
  if (total <= 0 || std::count_if(std::begin(weights), std::end(weights),
                                  [](double weight) { return weight > 0; }) < 5) return nil;
  constexpr unsigned masks[] = {0xAB5, 0x5AD}; // Major and natural minor.
  double best = -1, second = -1, bestCoverage = 0;
  unsigned root = 0, scale = 0;
  for (unsigned mode = 0; mode < 2; ++mode) {
    for (unsigned tonic = 0; tonic < 12; ++tonic) {
      double coverage = 0;
      for (unsigned interval = 0; interval < 12; ++interval)
        if (masks[mode] & (1u << interval)) coverage += weights[(tonic + interval) % 12];
      double score = (coverage + .35 * weights[tonic]) / total;
      if (score > best) {
        second = best; best = score; bestCoverage = coverage / total;
        root = tonic; scale = mode + 1;
      } else if (score > second) second = score;
    }
  }
  if (bestCoverage < .85 || best - second < .025) return nil;
  return @{@"root": @(root), @"scale": @(scale)};
}
- (NSDictionary *)generationRequestFor:(const Phrase &)input
                                purpose:(uint32_t)purpose {
  NSArray *notes = [self wireNotes:input];
  NSMutableArray *contexts = [NSMutableArray arrayWithObject:@{@"role": @"melody", @"notes": notes,
    @"sourceId": @(_loadedSourceId), @"sourceRevision": @(_loadedSourceRevision)}];
  for (NSDictionary *entry in _contextSources) {
    Phrase phrase = [self contextPhrase:entry alignedTo:input];
    if (!phrase.count) continue;
    [contexts addObject:@{@"role": entry[@"role"], @"notes": [self wireNotes:phrase],
      @"sourceId": entry[@"sourceId"], @"sourceRevision": entry[@"sourceRevision"]}];
  }
  NSDictionary *provider = _providerPopup.selectedItem.representedObject;
  NSString *model = _modelPopup.selectedItem.representedObject ?: @"";
  NSString *source = [NSString stringWithFormat:@"%@ [%@]・%@・rev %llu",
    _loadedSourceName ?: @"このトラック", _loadedSourceKind ?: @"MIDI",
    PhraseSummary(input), (unsigned long long)_loadedSourceRevision];
  if (!_capturedMeter) [self rememberCaptureMeter];
  NSNumber *tempo = _capturedMeter[@"tempo"];
  NSString *timeSignature = _capturedMeter[@"signature"];
  NSDictionary *keyScale = [self resolvedKeyFor:input];
  double targetSpan = [self targetSpanFor:input purpose:purpose];
  return @{
    @"providerId": provider[@"id"] ?: @"",
    @"model": model,
    @"reasoningEffort": [_selectedProviderId isEqual:@"codex"] ? (_effortPopup.selectedItem.representedObject ?: @"") : @"",
    @"endpoint": _endpointField.stringValue ?: @"",
    @"payload": @{
      @"version": @2,
      @"instruction": _instruction.string ?: @"",
      @"purpose": @[@"edit", @"bass", @"chords", @"counter_melody", @"continue"][purpose],
      @"musicalContext": @{@"span": @(targetSpan),
        @"tempo": tempo.doubleValue > 0 ? tempo : [NSNull null],
        @"timeSignature": timeSignature, @"source": source,
        @"sourceId": @(_loadedSourceId), @"sourceRevision": @(_loadedSourceRevision),
        @"sourceKind": _loadedSourceKind ?: @"MIDI"},
      @"notes": notes, @"contexts": contexts,
      @"keyRoot": keyScale[@"root"] ?: [NSNull null],
      @"scale": keyScale[@"scale"] ?: @0,
      @"targetSpan": @(targetSpan),
      @"variation": @(purpose == 4 && _continuationVariation.indexOfSelectedItem == 1 ? 0 : 1),
      @"conversation": [_conversation copy],
    }
  };
}
- (int)generateWithBridge:(NSDictionary *)request revision:(uint64_t)revision output:(Phrase &)output
                    error:(NSString **)error response:(NSDictionary **)fullResponse {
  NSDictionary *response = [self runBridgeStreaming:request revision:revision error:error];
  if (fullResponse) *fullResponse = response;
  NSArray *notes = response[@"notes"];
  if (![notes isKindOfClass:NSArray.class] || !notes.count || notes.count > Capacity) return -1;
  double span = output.end - output.start;
  for (NSUInteger i = 0; i < notes.count; ++i) {
    NSDictionary *value = notes[i];
    if (![value isKindOfClass:NSDictionary.class]) return -1;
    for (NSString *key in @[@"start", @"end", @"pitch", @"velocity", @"channel"])
      if (![value[key] isKindOfClass:NSNumber.class]) return -1;
    Note note{[value[@"start"] doubleValue], [value[@"end"] doubleValue],
      (uint8_t)[value[@"pitch"] unsignedIntValue], (uint8_t)[value[@"velocity"] unsignedIntValue],
      (uint8_t)[value[@"channel"] unsignedIntValue]};
    if (!std::isfinite(note.start) || !std::isfinite(note.end) || note.start < 0 ||
        note.end <= note.start || note.end > span || [value[@"pitch"] unsignedIntValue] > 127 ||
        [value[@"velocity"] unsignedIntValue] > 127 || [value[@"channel"] unsignedIntValue] > 15)
      return -1;
    output.notes[i] = note;
  }
  return (int)notes.count;
}
- (void)inspectContext:(id)sender {
  if (!_loaded || !_original.count) {
    _message.stringValue = @"先に分析するフレーズを取り込んでください。"; return;
  }
  double span = std::max(.001, _original.end - _original.start);
  double velocity = 0;
  for (uint32_t i = 0; i < _original.count; ++i) velocity += _original.notes[i].velocity;
  velocity /= _original.count;
  NSString *source = _loadedSourceName ?: @"このトラック";
  NSString *analysis = [NSString stringWithFormat:
    @"文脈分析 — %@ [%@]、%@、範囲 %.1f拍、密度 %.2f音/拍、平均ベロシティ %.0f。",
    source, _loadedSourceKind ?: @"MIDI", PhraseSummary(_original), span,
    _original.count / span, velocity];
  if (_contextSources.count) {
    std::array<uint32_t, 12> pitchCounts{};
    uint32_t totalNotes = 0;
    std::vector<double> onsetSlots;
    std::array<unsigned, 64> chordMasks{};
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    auto countNotes = [&](const Phrase &phrase, bool pitched) {
      totalNotes += phrase.count;
      for (uint32_t i = 0; i < phrase.count; ++i) {
        onsetSlots.push_back(std::floor(phrase.notes[i].start * 4.));
        if (pitched)
          ++pitchCounts[phrase.notes[i].pitch % 12];
      }
    };
    countNotes(_original, ![_loadedSourceKind isEqual:@"音声"]);
    for (NSDictionary *entry in _contextSources) {
      Phrase aligned = [self contextPhrase:entry alignedTo:_original];
      if (!aligned.count) continue;
      NSString *role = entry[@"role"];
      bool pitched = ![role isEqual:@"drums"];
      countNotes(aligned, pitched);
      if ([role isEqual:@"chords"])
        for (size_t beat = 0; beat < chordMasks.size() && beat + .5 < span; ++beat)
          for (uint32_t i = 0; i < aligned.count; ++i) {
            const auto &note = aligned.notes[i];
            if (note.start <= beat + .5 && note.end > beat + .5)
              chordMasks[beat] |= 1u << (note.pitch % 12);
          }
      NSString *summary = pitched ? PhraseSummary(aligned) :
        [NSString stringWithFormat:@"%uイベント", aligned.count];
      [parts addObject:[NSString stringWithFormat:@"%@: %@（%.2f音/拍）",
        role, summary, aligned.count / span]];
    }
    if (parts.count) {
      std::sort(onsetSlots.begin(), onsetSlots.end());
      const auto attacks = std::unique(onsetSlots.begin(), onsetSlots.end()) - onsetSlots.begin();
      NSMutableArray<NSString *> *pitchClasses = [NSMutableArray array];
      for (uint8_t pitch = 0; pitch < 12; ++pitch)
        if (pitchCounts[pitch])
          [pitchClasses addObject:[NSString stringWithFormat:@"%@ %u", PitchClassLabel(pitch), pitchCounts[pitch]]];
      analysis = [analysis stringByAppendingFormat:@"\n追加入力 — %@。\n合計密度 %.2f音/拍。発音位置（16分音符単位）: %ld箇所。使用音: %@。",
        [parts componentsJoinedByString:@"、"], totalNotes / span, (long)attacks,
        pitchClasses.count ? [pitchClasses componentsJoinedByString:@"、"] : @"なし"];
      NSMutableArray<NSString *> *chords = [NSMutableArray array];
      unsigned previous = 0;
      for (size_t beat = 0; beat < chordMasks.size() && beat + .5 < span; ++beat) {
        const unsigned mask = chordMasks[beat];
        if (mask == previous) continue;
        previous = mask;
        for (unsigned root = 0; root < 12; ++root) {
          const auto fifth = (1u << root) | (1u << ((root + 7) % 12));
          const bool major = mask == (fifth | (1u << ((root + 4) % 12)));
          const bool minor = mask == (fifth | (1u << ((root + 3) % 12)));
          if (major || minor)
            [chords addObject:[NSString stringWithFormat:@"%lu拍目 %@", (unsigned long)beat + 1,
              [PitchClassLabel(root) stringByAppendingString:minor ? @"m" : @""]]];
        }
      }
      if (chords.count)
        analysis = [analysis stringByAppendingFormat:@"\nコード候補（拍の中央・冒頭64拍）: %@。",
          [chords componentsJoinedByString:@" → "]];
    }
  }
  [self appendConversationRole:@"assistant" content:analysis];
  _message.stringValue = @"ローカルで文脈を分析しました。MIDIや会話は送信していません。";
}
- (void)explainHarmony:(id)sender {
  if (!_loaded || !_original.count) {
    _message.stringValue = @"先に説明するフレーズを取り込んでください。"; return;
  }
  bool present[12]{}; uint32_t counts[12]{};
  for (uint32_t i = 0; i < _original.count; ++i) {
    uint8_t pitchClass = _original.notes[i].pitch % 12;
    present[pitchClass] = true; ++counts[pitchClass];
  }
  NSMutableArray<NSString *> *used = [NSMutableArray array];
  for (uint8_t pitchClass = 0; pitchClass < 12; ++pitchClass)
    if (present[pitchClass]) [used addObject:PitchClassLabel(pitchClass)];
  NSMutableArray<NSString *> *triads = [NSMutableArray array];
  for (uint8_t root = 0; root < 12 && triads.count < 3; ++root) {
    if (present[root] && present[(root + 4) % 12] && present[(root + 7) % 12])
      [triads addObject:[PitchClassLabel(root) stringByAppendingString:@" major"]];
    if (triads.count < 3 && present[root] && present[(root + 3) % 12] && present[(root + 7) % 12])
      [triads addObject:[PitchClassLabel(root) stringByAppendingString:@" minor"]];
  }
  NSDictionary *keyScale = [self resolvedKeyFor:_original];
  NSString *keyText = @"Key未指定";
  if (keyScale) {
    uint8_t root = [keyScale[@"root"] unsignedIntValue] % 12;
    BOOL minor = [keyScale[@"scale"] unsignedIntValue] == 2;
    NSArray<NSNumber *> *intervals = minor
      ? @[@0, @2, @3, @5, @7, @8, @10] : @[@0, @2, @4, @5, @7, @9, @11];
    uint32_t inside = 0;
    for (uint8_t pitchClass = 0; pitchClass < 12; ++pitchClass)
      if (present[pitchClass] && [intervals containsObject:@((pitchClass + 12 - root) % 12)])
        inside += counts[pitchClass];
    keyText = [NSString stringWithFormat:@"%@ %@への適合 %u/%u音",
      PitchClassLabel(root), minor ? @"Minor" : @"Major", inside, _original.count];
  }
  NSString *triadText = triads.count
    ? [NSString stringWithFormat:@"含まれる三和音候補: %@", [triads componentsJoinedByString:@", "]]
    : @"明確な三和音は見つかりません";
  NSString *analysis = [NSString stringWithFormat:@"和声の手がかり — 使用音: %@。%@。%@。",
    [used componentsJoinedByString:@", "], triadText, keyText];
  [self appendConversationRole:@"assistant" content:analysis];
  _message.stringValue = @"ローカルで使用音と三和音候補を説明しました。";
}
- (void)renderConversation {
  if (!_conversation.count) {
    _assistantMessage.string = @"指示とモデルの説明が、ここに会話として残ります。";
    return;
  }
  NSMutableArray<NSString *> *lines = [NSMutableArray arrayWithCapacity:_conversation.count];
  for (NSDictionary *turn in _conversation) {
    NSString *speaker = [turn[@"role"] isEqual:@"assistant"] ? @"Merlai" : @"あなた";
    [lines addObject:[NSString stringWithFormat:@"%@: %@", speaker, turn[@"content"] ?: @""]];
  }
  _assistantMessage.string = [lines componentsJoinedByString:@"\n\n"];
  [_assistantMessage scrollRangeToVisible:NSMakeRange(_assistantMessage.string.length, 0)];
}
- (void)appendConversationRole:(NSString *)role content:(NSString *)content {
  if (!content.length) return;
  [_conversation addObject:@{@"role": role, @"content": content}];
  if (_conversation.count > 12)
    [_conversation removeObjectsInRange:NSMakeRange(0, _conversation.count - 12)];
  [self renderConversation];
}
- (void)showAssistantResponse:(NSDictionary *)response {
  NSDictionary *usage = response[@"usage"];
  if ([usage isKindOfClass:NSDictionary.class] &&
      [usage[@"inputTokens"] isKindOfClass:NSNumber.class] &&
      [usage[@"outputTokens"] isKindOfClass:NSNumber.class] &&
      [usage[@"estimated"] isKindOfClass:NSNumber.class] &&
      [usage[@"durationMs"] isKindOfClass:NSNumber.class]) {
    _sessionInputTokens += [usage[@"inputTokens"] unsignedLongLongValue];
    _sessionOutputTokens += [usage[@"outputTokens"] unsignedLongLongValue];
    NSString *estimate = [usage[@"estimated"] boolValue] ? @"推定" : @"実測";
    _usageLabel.stringValue = [NSString stringWithFormat:@"%@ in %llu / out %llu",
      estimate, (unsigned long long)_sessionInputTokens, (unsigned long long)_sessionOutputTokens];
    _usageLabel.toolTip = [NSString stringWithFormat:@"%@ / %@ • %.1f秒 • セッション合計",
      usage[@"provider"] ?: @"provider", usage[@"model"] ?: @"model",
      [usage[@"durationMs"] doubleValue] / 1000.0];
    _usageLabel.accessibilityLabel = [NSString stringWithFormat:
      @"AI利用量、%@、入力%lluトークン、出力%lluトークン、%@",
      estimate, (unsigned long long)_sessionInputTokens,
      (unsigned long long)_sessionOutputTokens, _usageLabel.toolTip];
  }
  NSString *message = response[@"message"];
  [self appendConversationRole:@"assistant" content:[message isKindOfClass:NSString.class]
    ? message : @"モデルから説明はありませんでした。"];
  NSMutableArray<NSString *> *suggestions = [NSMutableArray array];
  if ([response[@"suggestions"] isKindOfClass:NSArray.class]) {
    for (id suggestion in response[@"suggestions"]) {
      if ([suggestion isKindOfClass:NSString.class]) [suggestions addObject:suggestion];
      if (suggestions.count == 3) break;
    }
  }
  _suggestions = suggestions;
  NSUInteger count = std::min<NSUInteger>(3, _suggestions.count);
  for (NSUInteger i = 0; i < _suggestionButtons.count; ++i) {
    MerlaiButton *button = _suggestionButtons[i];
    button.hidden = i >= count;
    if (i < count) button.title = _suggestions[i];
  }
}
- (void)useSuggestion:(NSButton *)sender {
  NSUInteger index = sender.tag - 7100;
  if (index >= _suggestions.count) return;
  _instruction.string = _suggestions[index];
  [self.window makeFirstResponder:_instruction];
}
- (void)generateBuiltin:(id)sender {
  _forceBuiltinOnce = true;
  [self generate:sender];
}
- (void)generate:(id)sender {
  _suggestions = @[];
  for (NSButton *button in _suggestionButtons) button.hidden = YES;
  if (!_loaded) {
    _message.stringValue = @"先にこのトラックを取り込むか、別トラックの入力を読み込んでください。";
    return;
  }
  uint32_t purpose = (uint32_t)_purposePopup.indexOfSelectedItem;
  if (purpose == 7 && !_hasDraft) {
    _message.stringValue = @"先に編集する候補を選んでください。";
    return;
  }
  NSArray<NSNumber *> *roles = purpose == 5 ? @[@1, @2] :
    purpose == 6 ? @[@1, @2, @3] : @[@(purpose == 7 ? 0 : purpose)];
  Phrase input = purpose == 7 ? _draft : _original;
  auto harmony = std::make_shared<Phrase>();
  for (NSDictionary *entry in _contextSources) {
    if ([entry[@"role"] isEqual:@"drums"]) continue;
    Phrase aligned = [self contextPhrase:entry alignedTo:input];
    auto count = std::min<uint32_t>(aligned.count, Capacity - harmony->count);
    std::copy_n(aligned.notes.begin(), count, harmony->notes.begin() + harmony->count);
    harmony->count += count;
  }
  double sourceSpan = input.end - input.start;
  if (!_capturedMeter) [self rememberCaptureMeter];
  double continuationSpan = [self targetSpanFor:input purpose:4];
  uint32_t continuationVariation = _continuationVariation.indexOfSelectedItem == 1 ? 0 : 1;
  BOOL forceBuiltin = _forceBuiltinOnce; _forceBuiltinOnce = false;
  NSDictionary *provider = forceBuiltin ? nil : _providerPopup.selectedItem.representedObject;
  NSString *instruction = [_instruction.string copy];
  NSDictionary *keyScale = [self resolvedKeyFor:input];
  uint32_t keyRoot = keyScale ? [keyScale[@"root"] unsignedIntValue] : 255;
  uint32_t scale = [keyScale[@"scale"] unsignedIntValue];
  if (provider && ![provider[@"available"] boolValue]) {
    _message.stringValue = provider[@"detail"] ?: @"選択したモデルは利用できません。"; return;
  }
  if ([provider[@"locality"] isEqual:@"cloud"]) {
    NSAlert *alert = [[NSAlert alloc] init];
    alert.messageText = @"構造化MIDIをクラウドLLMへ送信しますか？";
    alert.informativeText = @"指示、生成目的、範囲、拍子、入力元表示名、MIDIノートを送ります。音声とLogicプロジェクトは送りません。";
    [alert addButtonWithTitle:@"送信して生成"]; [alert addButtonWithTitle:@"キャンセル"];
    if ([alert runModal] != NSAlertFirstButtonReturn) return;
  }
  [self appendConversationRole:@"user" content:instruction];
  NSMutableArray<NSDictionary *> *requests = [NSMutableArray array];
  if (provider)
    for (NSNumber *role in roles)
      [requests addObject:[self generationRequestFor:input purpose:role.unsignedIntValue]];
  uint64_t revision = ++_generationRevision;
  _generateButton.enabled = _plan.enabled = NO;
  _builtinButton.hidden = YES;
  [self startGenerationProgress];
  __weak MerlaiPhrasePanel *weakSelf = self;
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    for (NSUInteger index = 0; index < roles.count; ++index) {
    __block BOOL active = NO;
    dispatch_sync(dispatch_get_main_queue(), ^{
      MerlaiPhrasePanel *panel = weakSelf;
      active = panel && revision == panel->_generationRevision;
    });
    if (!active) break;
    uint32_t purpose = roles[index].unsignedIntValue;
    NSDictionary *request = requests.count ? requests[index] : nil;
    auto draft = std::make_shared<Phrase>(input);
    if (purpose == 4) draft->end = draft->start + continuationSpan;
    NSString *bridgeError = nil;
    NSDictionary *modelResponse = nil;
    int n = request ? [weakSelf generateWithBridge:request revision:revision output:*draft error:&bridgeError
                                          response:&modelResponse] : -1;
    if (!request) {
      if (purpose == 0) n = merlai_edit(input.notes.data(), input.count,
        input.end - input.start, instruction.UTF8String,
        draft->notes.data());
      else {
        n = merlai_generate_context(input.notes.data(), input.count, harmony->notes.data(), harmony->count,
          sourceSpan, purpose, purpose == 4 ? continuationSpan : sourceSpan,
          keyRoot, scale, purpose == 4 ? continuationVariation : 1, draft->notes.data());
      }
    }
    draft->count = n < 0 ? 0 : (uint32_t)n;
    dispatch_async(dispatch_get_main_queue(), ^{
      MerlaiPhrasePanel *panel = weakSelf;
      if (!panel || revision != panel->_generationRevision) return;
      if (index + 1 == roles.count) {
        [panel stopGenerationProgress];
        panel->_generateButton.enabled = panel->_plan.enabled = YES;
      }
      NSString *purposeName = @[@"編集", @"ベース", @"コード", @"対旋律", @"続き"][purpose];
      if (n <= 0) {
        [panel appendConversationRole:@"assistant" content:bridgeError.length
          ? [NSString stringWithFormat:@"%@を生成できませんでした: %@", purposeName, bridgeError]
          : [NSString stringWithFormat:@"%@候補を生成できませんでした。指示を変更して再試行してください。", purposeName]];
        if (request) {
          panel->_message.stringValue = [NSString stringWithFormat:
            @"モデル生成に失敗しました: %@ 「候補を生成」で再試行できます。",
            bridgeError ?: @"応答を読み取れませんでした。"];
          panel->_builtinButton.hidden = NO;
        } else {
          panel->_message.stringValue = purpose == 0
            ? @"内蔵編集ではこの指示を解釈できませんでした。LLMを選ぶか指示を変更してください。"
            : purpose == 4
              ? @"続きを生成できませんでした。前の候補は保持しています。追加する小節数を減らして再試行してください。"
              : @"この入力から内蔵候補を生成できませんでした。";
        }
        return;
      }
      panel->_draft = *draft;
      panel->_hasDraft = true;
      [panel setExportEnabled:YES];
      [panel->_roll setProposal:panel->_draft visible:YES];
      [panel->_editorRoll setOriginal:panel->_original];
      [panel->_editorRoll setProposal:panel->_draft visible:YES];
      panel->_message.stringValue = [NSString stringWithFormat:
        @"%@候補: 青 %u音 → オレンジ %d音。Logicへドラッグできます。",
        purposeName, input.count, n];
      panel->_builtinButton.hidden = YES;
      NSString *explanation = modelResponse[@"message"] ?:
        @"内蔵ルールで候補を生成しました。";
      [panel addCandidate:panel->_draft purpose:purposeName instruction:instruction
              explanation:explanation];
      if (modelResponse) [panel showAssistantResponse:modelResponse];
      else [panel appendConversationRole:@"assistant"
        content:@"内蔵ルールで候補を生成しました。必要なら指示を変えて再生成できます。"];
      [panel savePersistentState];
    });
    }
  });
}
#if defined(MERLAI_UI_TESTING)
- (void)loadPhraseForTesting:(const Phrase &)phrase {
  _original = _current = phrase; _loaded = true; _hasDraft = false;
  _loadedSourceId = 1; _loadedSourceRevision = 1; [self clearCandidates];
  [_roll setOriginal:phrase]; [_editorRoll setOriginal:phrase];
  _plan.enabled = YES;
}
- (uint32_t)draftCountForTesting { return _hasDraft ? _draft.count : 0; }
- (BOOL)isEditingTextForTesting { return MerlaiIsEditingTextInView(self); }
- (void)setCaptureInfoForTesting:(const CaptureInfo &)info phrase:(const Phrase &)phrase {
  _useTestCapture = YES; _testCapture = info; _testCapturedPhrase = phrase;
  if (info.state == Armed) { _loaded = false; _capturePresentationPending = NO; }
  if (info.state == Armed || info.state == Capturing) self.capturePending = YES;
}
- (void)pollForTesting { [self poll]; }
- (BOOL)isLoadedForTesting { return _loaded; }
- (NSUInteger)sourceRefreshesForTesting { return _testSourceRefreshes; }
- (void)setCandidateForTesting:(const Phrase &)phrase {
  _draft = phrase; _hasDraft = true;
  [self addCandidate:phrase purpose:@"テスト" instruction:@"候補を作る" explanation:@""];
  [self setExportEnabled:YES];
  [self savePersistentState];
}
- (Phrase)exportPhraseForTesting { return [self exportPhrase]; }
- (NSURL *)midiDragURLForTesting { return [self midiDragURL]; }
- (id<NSPasteboardWriting>)dragPasteboardWriterForTesting {
  return [_midiDragView dragPasteboardWriter];
}
- (void)showAssistantResponseForTesting:(NSDictionary *)response {
  [self showAssistantResponse:response];
}
- (void)appendConversationForTesting:(NSString *)role content:(NSString *)content {
  [self appendConversationRole:role content:content];
}
- (NSUInteger)conversationCountForTesting { return _conversation.count; }
- (NSUInteger)candidateCountForTesting { return _candidates.count; }
- (void)showCloudQuotaForTesting:(NSDictionary *)quota { [self showCloudQuota:quota]; }
#endif
@end

#if defined(MERLAI_UI_TESTING)
extern "C" void merlai_ui_test_providers(NSView *view, NSArray *providers) {
  [(MerlaiPhrasePanel *)view setProviders:providers error:nil];
}
extern "C" NSDictionary *merlai_ui_test_request(NSView *view) {
  Phrase phrase{}; phrase.end = 4;
  return [(MerlaiPhrasePanel *)view generationRequestFor:phrase purpose:0];
}
extern "C" NSDictionary *merlai_ui_test_context_request(NSView *view, const Phrase *phrase) {
  return [(MerlaiPhrasePanel *)view generationRequestFor:*phrase purpose:1];
}
extern "C" NSDictionary *merlai_ui_test_continuation_request(NSView *view, const Phrase *phrase) {
  return [(MerlaiPhrasePanel *)view generationRequestFor:*phrase purpose:4];
}
extern "C" void merlai_ui_test_refresh_sources(NSView *view) {
  [(MerlaiPhrasePanel *)view refreshSources];
}
extern "C" void merlai_ui_test_generation_progress(NSView *view, BOOL active) {
  if (active) [(MerlaiPhrasePanel *)view startGenerationProgress];
  else [(MerlaiPhrasePanel *)view stopGenerationProgress];
}
extern "C" NSView *merlai_ui_test_create(void) {
  return [[MerlaiPhrasePanel alloc] initWithUnit:nullptr];
}
extern "C" NSData *merlai_ui_test_snapshot(NSView *view) {
  return [(MerlaiPhrasePanel *)view encodeEditorSnapshot];
}
extern "C" void merlai_ui_test_restore(NSView *view, NSData *data) {
  [(MerlaiPhrasePanel *)view restoreEditorSnapshot:data];
}
extern "C" void merlai_ui_test_load_phrase(NSView *view, const Phrase *phrase) {
  [(MerlaiPhrasePanel *)view loadPhraseForTesting:*phrase];
}
extern "C" uint32_t merlai_ui_test_draft_count(NSView *view) {
  return [(MerlaiPhrasePanel *)view draftCountForTesting];
}
extern "C" BOOL merlai_ui_test_is_editing_text(NSView *view) {
  return [(MerlaiPhrasePanel *)view isEditingTextForTesting];
}
extern "C" void merlai_ui_test_set_capture(NSView *view, const CaptureInfo *info,
                                             const Phrase *phrase) {
  [(MerlaiPhrasePanel *)view setCaptureInfoForTesting:*info phrase:*phrase];
}
extern "C" void merlai_ui_test_poll(NSView *view) {
  [(MerlaiPhrasePanel *)view pollForTesting];
}
extern "C" BOOL merlai_ui_test_is_loaded(NSView *view) {
  return [(MerlaiPhrasePanel *)view isLoadedForTesting];
}
extern "C" NSUInteger merlai_ui_test_source_refreshes(NSView *view) {
  return [(MerlaiPhrasePanel *)view sourceRefreshesForTesting];
}
extern "C" void merlai_ui_test_set_candidate(NSView *view, const Phrase *phrase) {
  [(MerlaiPhrasePanel *)view setCandidateForTesting:*phrase];
}
extern "C" void merlai_ui_test_export_phrase(NSView *view, Phrase *phrase) {
  *phrase = [(MerlaiPhrasePanel *)view exportPhraseForTesting];
}
extern "C" NSURL *merlai_ui_test_drag_url(NSView *view) {
  return [(MerlaiPhrasePanel *)view midiDragURLForTesting];
}
extern "C" id<NSPasteboardWriting> merlai_ui_test_drag_writer(NSView *view) {
  return [(MerlaiPhrasePanel *)view dragPasteboardWriterForTesting];
}
extern "C" void merlai_ui_test_show_response(NSView *view, NSDictionary *response) {
  [(MerlaiPhrasePanel *)view showAssistantResponseForTesting:response];
}
extern "C" void merlai_ui_test_append_conversation(NSView *view, NSString *role,
                                                       NSString *content) {
  [(MerlaiPhrasePanel *)view appendConversationForTesting:role content:content];
}
extern "C" NSUInteger merlai_ui_test_conversation_count(NSView *view) {
  return [(MerlaiPhrasePanel *)view conversationCountForTesting];
}
extern "C" NSUInteger merlai_ui_test_candidate_count(NSView *view) {
  return [(MerlaiPhrasePanel *)view candidateCountForTesting];
}
extern "C" void merlai_ui_test_show_cloud_quota(NSView *view, NSDictionary *quota) {
  [(MerlaiPhrasePanel *)view showCloudQuotaForTesting:quota];
}
#endif

@interface MerlaiPhraseViewFactory : NSObject <AUCocoaUIBase>
@end
@implementation MerlaiPhraseViewFactory
- (unsigned)interfaceVersion { return 0; }
- (NSView *)uiViewForAudioUnit:(AudioUnit)unit withSize:(NSSize)size {
  return [[MerlaiPhrasePanel alloc] initWithUnit:unit];
}
@end
