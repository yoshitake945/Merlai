#include "../../macos/MidiFX/Phrase.h"
#include "../../macos/MidiFX/Link.h"
#include "../../macos/MidiFX/SavedPhrase.h"
#import <Cocoa/Cocoa.h>
#import "../../macos/MidiFX/UIPolling.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#include <cassert>
#include <cstdio>
#include "polling_lifecycle.h"

extern "C" NSView *merlai_ui_test_create(void);
extern "C" NSData *merlai_ui_test_snapshot(NSView *);
extern "C" void merlai_ui_test_restore(NSView *, NSData *);
extern "C" void merlai_ui_test_providers(NSView *, NSArray *);
extern "C" NSDictionary *merlai_ui_test_request(NSView *);
extern "C" NSDictionary *merlai_ui_test_context_request(NSView *, const Phrase *);
extern "C" NSDictionary *merlai_ui_test_continuation_request(NSView *, const Phrase *);
extern "C" void merlai_ui_test_refresh_sources(NSView *);
extern "C" void merlai_ui_test_generation_progress(NSView *, BOOL);
extern "C" void merlai_ui_test_load_phrase(NSView *, const Phrase *);
extern "C" uint32_t merlai_ui_test_draft_count(NSView *);
extern "C" BOOL merlai_ui_test_is_editing_text(NSView *);
extern "C" void merlai_ui_test_set_capture(NSView *, const CaptureInfo *, const Phrase *);
extern "C" void merlai_ui_test_poll(NSView *);
extern "C" BOOL merlai_ui_test_is_loaded(NSView *);
extern "C" NSUInteger merlai_ui_test_source_refreshes(NSView *);
extern "C" void merlai_ui_test_set_candidate(NSView *, const Phrase *);
extern "C" void merlai_ui_test_export_phrase(NSView *, Phrase *);
extern "C" NSURL *merlai_ui_test_drag_url(NSView *);
extern "C" id<NSPasteboardWriting> merlai_ui_test_drag_writer(NSView *);
extern "C" void merlai_ui_test_show_response(NSView *, NSDictionary *);
extern "C" void merlai_ui_test_append_conversation(NSView *, NSString *, NSString *);
extern "C" NSUInteger merlai_ui_test_conversation_count(NSView *);
extern "C" NSUInteger merlai_ui_test_candidate_count(NSView *);
extern "C" void merlai_ui_test_show_cloud_quota(NSView *, NSDictionary *);

static NSView *find(NSView *root, NSString *identifier) {
  if ([root.accessibilityIdentifier isEqualToString:identifier]) return root;
  for (NSView *child in root.subviews)
    if (NSView *match = find(child, identifier)) return match;
  return nil;
}

int main() {
  @autoreleasepool {
    [NSApplication sharedApplication];
    NSView *panel = merlai_ui_test_create();
    assert(panel);
    NSWindow *window = [[NSWindow alloc]
      initWithContentRect:NSMakeRect(0, 0, 960, 720)
                styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
    window.contentView = panel;
    [(MerlaiPollingView *)panel setTestWindowVisible:YES];
    [(MerlaiPollingView *)panel updatePolling];

    auto *prompt = (NSTextView *)find(panel, @"merlai.instruction");
    auto *placeholder = (NSTextField *)find(panel, @"merlai.instruction-placeholder");
    auto *sourceName = (NSTextField *)find(panel, @"merlai.source-name");
    auto *endpoint = (NSTextField *)find(panel, @"merlai.endpoint");
    auto *captureSummary = (NSTextField *)find(panel, @"merlai.capture-summary");
    auto *captureProgress = (NSProgressIndicator *)find(panel, @"merlai.capture-progress");
    auto *tabs = (NSSegmentedControl *)find(panel, @"merlai.tabs");
    NSView *generation = find(panel, @"merlai.generation");
    NSView *editor = find(panel, @"merlai.editor");
    NSView *roll = find(panel, @"merlai.editor-roll");
    auto *purpose = (NSPopUpButton *)find(panel, @"merlai.purpose");
    auto *keyScale = (NSPopUpButton *)find(panel, @"merlai.key-scale");
    auto *assistant = (NSTextView *)find(panel, @"merlai.assistant-message");
    auto *usageSummary = (NSTextField *)find(panel, @"merlai.usage-summary");
    auto *cloudQuota = (NSTextField *)find(panel, @"merlai.cloud-quota");
    NSView *drag = find(panel, @"merlai.midi-drag");
    assert(prompt && placeholder && sourceName && endpoint && captureSummary && captureProgress &&
           tabs && generation && editor && roll && purpose && keyScale && assistant && usageSummary &&
           cloudQuota && drag);
    assert([usageSummary.stringValue isEqualToString:@"AI利用量: まだありません"]);
    assert([cloudQuota.stringValue containsString:@"Codex利用枠"]);
    assert([prompt.accessibilityLabel isEqualToString:@"生成指示"]);
    assert(placeholder.accessibilityElement == NO);
    assert(placeholder.hidden);
    assert([roll.accessibilityLabel isEqualToString:@"MIDI候補差分表示"]);
    assert(purpose.numberOfItems == 8);
    assert([purpose.selectedItem.title isEqualToString:@"ベース＋コード"]);
    assert([purpose itemWithTitle:@"続きを生成"] != nil);
    assert(keyScale.numberOfItems == 26);
    assert([keyScale itemWithTitle:@"C Major"] != nil);
    assert([keyScale itemWithTitle:@"B Minor"] != nil);
    NSArray<NSString *> *firstMouseIDs = @[@"merlai.instruction", @"merlai.source",
      @"merlai.purpose", @"merlai.provider", @"merlai.model", @"merlai.endpoint",
      @"merlai.plan", @"merlai.generate", @"merlai.tabs", @"merlai.editor-roll",
      @"merlai.tool.inspect-context", @"merlai.tool.explain-harmony",
      @"merlai.cloud-quota-refresh",
      @"merlai.editor-undo", @"merlai.editor-compare", @"merlai.editor-midi-drag"];
    NSEvent *probe = [NSEvent mouseEventWithType:NSEventTypeLeftMouseDown location:NSZeroPoint
      modifierFlags:0 timestamp:0 windowNumber:window.windowNumber context:nil eventNumber:0
      clickCount:1 pressure:1];
    for (NSString *identifier in firstMouseIDs) {
      NSView *control = find(panel, identifier);
      assert(control && [control acceptsFirstMouse:probe]);
    }
    assert([window makeFirstResponder:prompt]);
    assert(merlai_ui_test_is_editing_text(panel));
    id responder = window.firstResponder;
    assert([responder conformsToProtocol:@protocol(NSTextInputClient)]);
    [prompt selectAll:nil];
    [responder setMarkedText:@"すとりんぐすをついか" selectedRange:NSMakeRange(10, 0)
            replacementRange:NSMakeRange(NSNotFound, 0)];
    assert([responder hasMarkedText]);
    [responder insertText:@"ストリングスを追加" replacementRange:NSMakeRange(NSNotFound, 0)];
    assert(![responder hasMarkedText]);
    assert([prompt.string isEqualToString:@"ストリングスを追加"]);
    assert(placeholder.hidden);

    prompt.string = @"";
    [prompt layoutSubtreeIfNeeded];
    assert(!placeholder.hidden);
    assert([placeholder.stringValue isEqualToString:@"作曲・編集の指示を入力"]);
    NSRect placeholderFrame = placeholder.frame;
    for (int redraw = 0; redraw < 16; ++redraw) {
      // Caret blinking and host refreshes invalidate only part of NSTextView.
      // A stable placeholder remains a separate subview with a fixed frame.
      [prompt setNeedsDisplayInRect:NSMakeRect(placeholderFrame.origin.x, 0, 2,
                                               NSHeight(prompt.bounds))];
      [prompt displayIfNeeded];
      assert(NSEqualRects(placeholder.frame, placeholderFrame));
      assert(!placeholder.hidden);
    }
    [window makeFirstResponder:endpoint];
    [placeholder mouseDown:probe];
    assert(window.firstResponder == prompt);
    [responder setMarkedText:@"へんかん" selectedRange:NSMakeRange(4, 0)
            replacementRange:NSMakeRange(NSNotFound, 0)];
    assert(placeholder.hidden);
    [responder unmarkText];
    prompt.string = @"";
    assert(!placeholder.hidden);

    // NSTextField uses a window-owned field editor rather than becoming the
    // first responder itself. Editing it is still detected without disturbing
    // the prompt placeholder.
    for (NSTextField *field in @[sourceName, endpoint]) {
      assert([window makeFirstResponder:field]);
      assert([window.firstResponder isKindOfClass:NSTextView.class]);
      assert(window.firstResponder != field);
      assert(merlai_ui_test_is_editing_text(panel));
      assert(!placeholder.hidden);
      assert(NSEqualRects(placeholder.frame, placeholderFrame));
    }

    Phrase phrase{}; phrase.start = 12; phrase.end = 16; phrase.count = 2;
    phrase.notes[0] = {0, 1, 60, 90, 0};
    phrase.notes[1] = {2, 3, 64, 90, 0};
    assert([window makeFirstResponder:prompt]);
    responder = window.firstResponder;
    [responder setMarkedText:@"後半をへんしゅう" selectedRange:NSMakeRange(8, 0)
            replacementRange:NSMakeRange(NSNotFound, 0)];
    NSUInteger refreshes = merlai_ui_test_source_refreshes(panel);
    CaptureInfo capture{Capturing, 7, 12, 16, 14};
    merlai_ui_test_set_capture(panel, &capture, &phrase);
    merlai_ui_test_poll(panel);
    assert([responder hasMarkedText]);
    assert(captureProgress.doubleValue == .5);
    assert([captureSummary.stringValue containsString:@"取り込み中 7音"]);
    assert(merlai_ui_test_source_refreshes(panel) == refreshes);
    capture.state = Ready; capture.position = 16;
    merlai_ui_test_set_capture(panel, &capture, &phrase);
    merlai_ui_test_poll(panel);
    assert([responder hasMarkedText]);
    assert(merlai_ui_test_is_loaded(panel));
    assert(captureProgress.doubleValue == 1);
    assert([captureSummary.stringValue containsString:@"2音を取り込み済み"]);
    [responder unmarkText];
    [window makeFirstResponder:nil];
    merlai_ui_test_poll(panel);
    assert(merlai_ui_test_source_refreshes(panel) == refreshes + 1);

    merlai_ui_test_load_phrase(panel, &phrase);
    Phrase candidate = phrase; candidate.count = 1; candidate.notes[0].pitch = 72;
    NSView *restoredEditor = merlai_ui_test_create();
    merlai_ui_test_set_candidate(panel, &candidate);
    NSData *snapshot = merlai_ui_test_snapshot(panel);
    merlai_ui_test_restore(restoredEditor, snapshot);
    assert(merlai_ui_test_candidate_count(restoredEditor) == 1);
    assert(merlai_ui_test_draft_count(restoredEditor) == 1);
    Phrase restoredCandidate{};
    merlai_ui_test_export_phrase(restoredEditor, &restoredCandidate);
    assert(restoredCandidate.notes[0].pitch == 72);
    merlai_ui_test_restore(restoredEditor, [snapshot subdataWithRange:NSMakeRange(0, 8)]);
    assert(merlai_ui_test_candidate_count(restoredEditor) == 1);
    assert(merlai_ui_test_draft_count(restoredEditor) == 1);
    assert(merlai_ui_test_candidate_count(panel) == 1);
    assert([[drag valueForKey:@"enabled"] boolValue]);
    Phrase exported{}; merlai_ui_test_export_phrase(panel, &exported);
    assert(exported.count == 1 && exported.notes[0].pitch == 72);
    NSURL *dragURL = merlai_ui_test_drag_url(panel);
    assert(dragURL.isFileURL && [[NSFileManager defaultManager] fileExistsAtPath:dragURL.path]);
    id<NSPasteboardWriting> dragWriter = merlai_ui_test_drag_writer(panel);
    assert([dragWriter isKindOfClass:NSPasteboardItem.class]);
    NSPasteboardItem *dragItem = (NSPasteboardItem *)dragWriter;
    assert([dragItem.types containsObject:NSPasteboardTypeFileURL]);

    NSString *longMessage = @"主旋律を避けるため音域を上げ、長い音価のストリングスにしました。次の候補も選べます。";
    merlai_ui_test_append_conversation(panel, @"user", @"ストリングスを追加");
    merlai_ui_test_show_response(panel, @{@"message": longMessage,
      @"suggestions": @[@"音数を減らす", @"一オクターブ下げる", @"終止だけ伸ばす"],
      @"usage": @{@"provider": @"codex", @"model": @"test", @"inputTokens": @120,
        @"outputTokens": @30, @"durationMs": @1500, @"estimated": @YES}});
    assert([usageSummary.stringValue isEqualToString:@"推定 in 120 / out 30"]);
    assert([usageSummary.toolTip containsString:@"codex / test • 1.5秒"]);
    assert([assistant.string containsString:@"あなた: ストリングスを追加"]);
    assert([assistant.string containsString:[@"Merlai: " stringByAppendingString:longMessage]]);
    for (NSUInteger i = 0; i < 3; ++i) {
      auto *suggestion = (NSButton *)find(panel,
        [NSString stringWithFormat:@"merlai.suggestion.%lu", (unsigned long)i]);
      assert(suggestion && !suggestion.hidden);
    }
    auto *firstSuggestion = (NSButton *)find(panel, @"merlai.suggestion.0");
    [firstSuggestion sendAction:firstSuggestion.action to:firstSuggestion.target];
    assert([prompt.string isEqualToString:@"音数を減らす"]);
    merlai_ui_test_append_conversation(panel, @"user", prompt.string);
    merlai_ui_test_show_response(panel, @{@"message": @"更新しました", @"suggestions": @[@"弱くする"],
      @"usage": @{@"provider": @"codex", @"model": @"test", @"inputTokens": @40,
        @"outputTokens": @10, @"durationMs": @500, @"estimated": @YES}});
    assert([usageSummary.stringValue isEqualToString:@"推定 in 160 / out 40"]);
    assert(merlai_ui_test_conversation_count(panel) == 4);
    assert([assistant.string containsString:@"あなた: 音数を減らす"]);
    assert([assistant.string containsString:@"Merlai: 更新しました"]);
    assert(!firstSuggestion.hidden);
    assert(((NSButton *)find(panel, @"merlai.suggestion.1")).hidden);
    assert(((NSButton *)find(panel, @"merlai.suggestion.2")).hidden);
    assert([firstSuggestion acceptsFirstMouse:probe]);
    assert([drag acceptsFirstMouse:probe]);

    merlai_ui_test_show_cloud_quota(panel, @{
      @"provider": @"codex", @"planType": @"plus", @"ordinaryUsageAllowed": @YES,
      @"primary": @{@"usedPercent": @35, @"windowDurationMins": @300,
                     @"resetsAt": @1795931671},
      @"secondary": @{@"usedPercent": @98, @"windowDurationMins": @10080,
                       @"resetsAt": @1795976526}});
    assert([cloudQuota.stringValue isEqualToString:@"Codex 5h残65%・週残2%"]);
    assert([cloudQuota.toolTip containsString:@"Plus"]);
    assert([cloudQuota.toolTip containsString:@"5時間 35%使用"]);
    assert([cloudQuota.toolTip containsString:@"週間 98%使用"]);
    assert([cloudQuota.accessibilityLabel containsString:@"Codex契約利用枠"]);

    auto *inspectContext = (NSButton *)find(panel, @"merlai.tool.inspect-context");
    auto *explainHarmony = (NSButton *)find(panel, @"merlai.tool.explain-harmony");
    [keyScale selectItemWithTitle:@"C Major"];
    [inspectContext sendAction:inspectContext.action to:inspectContext.target];
    [explainHarmony sendAction:explainHarmony.action to:explainHarmony.target];
    assert(merlai_ui_test_conversation_count(panel) == 6);
    assert([assistant.string containsString:@"文脈分析"]);
    assert([assistant.string containsString:@"2音・C4〜E4"]);
    assert([assistant.string containsString:@"和声の手がかり"]);
    assert([assistant.string containsString:@"C Majorへの適合 2/2音"]);

    merlai_ui_test_show_response(panel, @{
      @"message": NSNull.null,
      @"usage": @{@"inputTokens": NSNull.null},
      @"suggestions": @[NSNull.null, @42, @"有効な提案"]
    });
    assert([assistant.string containsString:@"モデルから説明はありませんでした。"]);
    assert(!firstSuggestion.hidden && [firstSuggestion.title isEqualToString:@"有効な提案"]);
    assert(((NSButton *)find(panel, @"merlai.suggestion.1")).hidden);

    tabs.selectedSegment = 1;
    [tabs sendAction:tabs.action to:tabs.target];
    assert(generation.hidden && !editor.hidden);
    assert(merlai_ui_test_draft_count(panel) == candidate.count);
    assert(window.firstResponder != prompt);

    NSArray<NSString *> *buttonIDs = @[@"merlai.editor-undo",
      @"merlai.editor-compare", @"merlai.editor-midi-drag"];
    for (NSString *identifier in buttonIDs) {
      NSView *button = find(panel, identifier);
      assert(button && !button.hidden);
      NSPoint center = [button convertPoint:NSMakePoint(NSMidX(button.bounds), NSMidY(button.bounds))
                                     toView:panel];
      NSView *hit = [panel hitTest:center];
      assert(hit == button || [hit isDescendantOf:button]);
    }

    for (int cycle = 0; cycle < 32; ++cycle) {
      tabs.selectedSegment = 0;
      [tabs sendAction:tabs.action to:tabs.target];
      assert(!generation.hidden && editor.hidden);
      assert([window makeFirstResponder:prompt]);
      [prompt selectAll:nil];
      responder = window.firstResponder;
      NSString *value = [NSString stringWithFormat:@"指示-%d-strings", cycle];
      [responder insertText:value replacementRange:NSMakeRange(NSNotFound, 0)];
      assert([prompt.string isEqualToString:value]);
      tabs.selectedSegment = 1;
      [tabs sendAction:tabs.action to:tabs.target];
      assert(generation.hidden && !editor.hidden && window.firstResponder != prompt);
    }

    // Candidate cards retain the latest five successful generations and
    // selecting a card changes only the preview/export target.
    for (uint8_t pitch = 73; pitch <= 78; ++pitch) {
      Phrase next = phrase; next.count = 1; next.notes[0].pitch = pitch;
      merlai_ui_test_set_candidate(panel, &next);
    }
    assert(merlai_ui_test_candidate_count(panel) == 5);
    auto *newestCandidate = (NSButton *)find(panel, @"merlai.candidate.0");
    auto *oldestCandidate = (NSButton *)find(panel, @"merlai.candidate.4");
    assert(newestCandidate && oldestCandidate && !newestCandidate.hidden && !oldestCandidate.hidden);
    [oldestCandidate sendAction:oldestCandidate.action to:oldestCandidate.target];
    merlai_ui_test_export_phrase(panel, &exported);
    assert(exported.count == 1 && exported.notes[0].pitch == 74);
    assert([[drag valueForKey:@"enabled"] boolValue]);

    [newestCandidate sendAction:newestCandidate.action to:newestCandidate.target];
    auto *compareCandidate = (NSButton *)find(panel, @"merlai.editor-compare");
    [compareCandidate sendAction:compareCandidate.action to:compareCandidate.target];
    assert([assistant.string containsString:@"候補比較"]);
    assert([assistant.string containsString:@"候補#6と候補#7"]);
    assert([assistant.string containsString:@"追加 1音・削除 1音"]);

    Phrase shifted = phrase;
    shifted.count = 1; shifted.notes[0].pitch = 78;
    shifted.notes[0].start += .25; shifted.notes[0].end += .25;
    merlai_ui_test_set_candidate(panel, &shifted);
    [compareCandidate sendAction:compareCandidate.action to:compareCandidate.target];
    assert([assistant.string containsString:@"移動 1音・追加 0音・削除 0音"]);

    merlai_ui_test_load_phrase(panel, &phrase);
    assert(merlai_ui_test_candidate_count(panel) == 0);
    assert(newestCandidate.hidden && oldestCandidate.hidden);
    NSArray *catalog = @[@{@"id": @"codex", @"displayName": @"Codex", @"available": @YES,
      @"models": @[@{@"id": @"model-a", @"displayName": @"Model A",
        @"supportedReasoningEfforts": @[@"low", @"high"], @"defaultReasoningEffort": @"low"},
        @{@"id": @"model-b", @"displayName": @"Model B", @"supportedReasoningEfforts": @[@"medium"]}]}];
    auto *provider = (NSPopUpButton *)find(panel, @"merlai.provider");
    auto *model = (NSPopUpButton *)find(panel, @"merlai.model");
    auto *effort = (NSPopUpButton *)find(panel, @"merlai.reasoning-effort");
    merlai_ui_test_providers(panel, catalog);
    [provider selectItemAtIndex:1]; [provider sendAction:provider.action to:provider.target];
    assert(model.numberOfItems == 3 && !effort.enabled);
    [model selectItemAtIndex:1]; [model sendAction:model.action to:model.target];
    assert(effort.numberOfItems == 3 && effort.enabled);
    [effort selectItemAtIndex:2];
    NSDictionary *request = merlai_ui_test_request(panel);
    assert([request[@"model"] isEqual:@"model-a"] && [request[@"reasoningEffort"] isEqual:@"high"]);
    merlai_ui_test_providers(panel, catalog);
    assert([model.selectedItem.representedObject isEqual:@"model-a"]);
    assert([effort.selectedItem.representedObject isEqual:@"high"]);
    [model selectItemAtIndex:2]; [model sendAction:model.action to:model.target];
    assert([effort.selectedItem.representedObject isEqual:@""] && effort.numberOfItems == 2);
    [model selectItemAtIndex:0]; [model sendAction:model.action to:model.target];
    assert(!effort.enabled && [merlai_ui_test_request(panel)[@"model"] isEqual:@""]);
    merlai_ui_test_providers(panel, @[@{@"id": @"codex", @"available": @YES, @"displayName": @"Codex", @"models": @[]}]);
    assert(model.numberOfItems == 1 && model.enabled && !effort.enabled);

    // Hidden generation keeps its start time, but owns no elapsed-time timer.
    auto *pollingView = (MerlaiPollingView *)panel;
    merlai_ui_test_generation_progress(panel, YES);
    NSDate *generationStart = [panel valueForKey:@"generationStarted"];
    NSTimer *generationTimer = [panel valueForKey:@"generationTimer"];
    assert(generationTimer.valid);
    pollingView.testWindowVisible = NO; [pollingView updatePolling];
    assert(!generationTimer.valid && ![panel valueForKey:@"generationTimer"]);
    pollingView.testWindowVisible = YES; [pollingView updatePolling];
    assert([[panel valueForKey:@"generationTimer"] isValid]);
    assert(generationStart == [panel valueForKey:@"generationStarted"]);
    pollingView.testWindowVisible = NO; [pollingView updatePolling];
    merlai_ui_test_generation_progress(panel, NO);
    pollingView.testWindowVisible = YES; [pollingView updatePolling];
    assert(![panel valueForKey:@"generationTimer"]);

    Phrase source{}; source.end = 4; source.count = 1;
    source.notes[0] = {0, 2, 60, 90, 0};
    NSData *encoded = EncodeSavedPhrase(source);
    Phrase restored{};
    assert(DecodeSavedPhrase(encoded, restored));
    assert(restored.count == 1 && restored.notes[0].end == 2);
    assert(DecodeSavedPhrase([NSData dataWithBytes:&source length:sizeof(source)], restored));
    assert(!DecodeSavedPhrase([encoded subdataWithRange:NSMakeRange(0, encoded.length - 1)], restored));
    source.notes[0].pitch = 255;
    assert(!DecodeSavedPhrase(EncodeSavedPhrase(source), restored));
    assert(!DecodeSavedPhrase(NSNull.null, restored));
    assert(restored.count == 1 && restored.notes[0].pitch == 60);
    source.count = Capacity + 1;
    assert(!EncodeSavedPhrase(source));
    assert(!DecodeSavedPhrase([NSData dataWithBytes:&source length:sizeof(source)], restored));

    NSView *arranger = merlai_ui_test_create();
    merlai_ui_test_load_phrase(arranger, &phrase);
    auto *arrangerKey = (NSPopUpButton *)find(arranger, @"merlai.key-scale");
    [arrangerKey selectItemWithTitle:@"Key: 自動推定"];
    assert([merlai_ui_test_context_request(arranger, &phrase)[@"payload"][@"keyRoot"] isEqual:NSNull.null]);
    Phrase tonal{};
    tonal.end = 10;
    const uint8_t pitches[] = {60, 62, 64, 65, 67, 69, 71};
    for (uint8_t pitch : pitches)
      tonal.notes[tonal.count++] = {0, pitch == 60 ? 4. : 1., pitch, 90, 0};
    NSDictionary *estimated = merlai_ui_test_context_request(arranger, &tonal)[@"payload"];
    assert([estimated[@"keyRoot"] isEqual:@0] && [estimated[@"scale"] isEqual:@1]);
    [arrangerKey selectItemAtIndex:0];
    uint64_t reserved = merlai_link_register();
    uint64_t contextId = merlai_link_register();
    merlai_link_rename(contextId, "Harmony fixture");
    Phrase context = phrase;
    context.start += 1;
    context.end += 1;
    context.notes[context.count] = context.notes[0];
    context.notes[context.count++].pitch = 67;
    context.notes[context.count] = context.notes[0];
    context.notes[context.count++].pitch = 64;
    merlai_link_publish(contextId, context);
    merlai_ui_test_refresh_sources(arranger);
    auto *sourcePicker = (NSPopUpButton *)find(arranger, @"merlai.source");
    for (NSMenuItem *item in sourcePicker.itemArray)
      if ([item.representedObject[@"id"] unsignedLongLongValue] == contextId)
        [sourcePicker selectItem:item];
    auto *addContext = (NSButton *)find(arranger, @"merlai.context-add");
    [addContext sendAction:addContext.action to:addContext.target];
    NSArray *wireContexts = merlai_ui_test_context_request(arranger, &phrase)[@"payload"][@"contexts"];
    assert(wireContexts.count == 2);
    assert([wireContexts[1][@"role"] isEqual:@"chords"]);
    assert([wireContexts[1][@"notes"][0][@"start"] doubleValue] == 1);
    auto *contextAnalysis = (NSButton *)find(arranger, @"merlai.tool.inspect-context");
    [contextAnalysis sendAction:contextAnalysis.action to:contextAnalysis.target];
    auto *arrangerAssistant = (NSTextView *)find(arranger, @"merlai.assistant-message");
    assert([arrangerAssistant.string containsString:@"chords:"]);
    assert([arrangerAssistant.string containsString:@"合計密度 1.50音/拍"]);
    assert([arrangerAssistant.string containsString:@"発音位置（16分音符単位）: 4箇所"]);
    assert([arrangerAssistant.string containsString:@"2拍目 C"]);
    merlai_link_unregister(contextId);
    merlai_link_unregister(reserved);
    auto *generateParts = (NSButton *)find(arranger, @"merlai.generate");
    [generateParts sendAction:generateParts.action to:generateParts.target];
    for (int i = 0; i < 100 && !generateParts.enabled; ++i) pumpPolling(.02);
    assert(generateParts.enabled && merlai_ui_test_candidate_count(arranger) == 2);
    auto *arrangedBass = (NSButton *)find(arranger, @"merlai.candidate.1");
    auto *arrangedChords = (NSButton *)find(arranger, @"merlai.candidate.0");
    assert([arrangedBass.title containsString:@"ベース"]);
    assert([arrangedChords.title containsString:@"コード"]);
    [arrangedBass sendAction:arrangedBass.action to:arrangedBass.target];
    Phrase bass{};
    merlai_ui_test_export_phrase(arranger, &bass);
    assert(bass.count && bass.start == phrase.start && bass.end == phrase.end);
    assert(merlai_ui_test_drag_writer(arranger));
    NSView *reopenedArranger = merlai_ui_test_create();
    merlai_ui_test_restore(reopenedArranger, merlai_ui_test_snapshot(arranger));
    assert([merlai_ui_test_context_request(reopenedArranger, &phrase)[@"payload"][@"contexts"] isEqual:wireContexts]);
    assert(merlai_ui_test_candidate_count(reopenedArranger) == 2);
    assert(merlai_ui_test_drag_writer(reopenedArranger));
    auto *continuation = (NSPopUpButton *)find(arranger, @"merlai.continuation-length");
    assert(continuation.numberOfItems == 16);
    assert([merlai_ui_test_continuation_request(arranger, &phrase)[@"payload"][@"targetSpan"]
      doubleValue] == 8);
    [continuation selectItemWithTitle:@"続き: 16小節追加"];
    NSMutableDictionary *meterState = [[NSPropertyListSerialization
      propertyListWithData:merlai_ui_test_snapshot(arranger) options:0 format:nil error:nil] mutableCopy];
    meterState[@"capturedMeter"] = @{@"tempo": @120, @"signature": @"6/8"};
    merlai_ui_test_restore(arranger, [NSPropertyListSerialization dataWithPropertyList:meterState
      format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil]);
    assert([continuation.selectedItem.title isEqual:@"続き: 16小節追加"]);
    assert([merlai_ui_test_continuation_request(arranger, &phrase)[@"payload"][@"targetSpan"]
      doubleValue] == 52);
    [(NSPopUpButton *)find(arranger, @"merlai.purpose") selectItemWithTitle:@"続きを生成"];
    auto *variation = (NSPopUpButton *)find(arranger, @"merlai.continuation-variation");
    [variation selectItemWithTitle:@"反復を優先"];
    merlai_ui_test_restore(arranger, merlai_ui_test_snapshot(arranger));
    assert(variation.indexOfSelectedItem == 1);
    assert([merlai_ui_test_continuation_request(arranger, &phrase)[@"payload"][@"variation"] isEqual:@0]);
    [generateParts sendAction:generateParts.action to:generateParts.target];
    for (int i = 0; i < 100 && !generateParts.enabled; ++i) pumpPolling(.02);
    Phrase continued{};
    merlai_ui_test_export_phrase(arranger, &continued);
    assert(generateParts.enabled && continued.count && continued.end - continued.start == 52);
    assert(continued.notes[continued.count - 1].end > phrase.end - phrase.start);
    assert(continued.notes[phrase.count].pitch == phrase.notes[0].pitch);
    assert(continued.notes[phrase.count].start == phrase.end - phrase.start);
    NSMutableDictionary *legacy = [[NSPropertyListSerialization
      propertyListWithData:merlai_ui_test_snapshot(reopenedArranger) options:0 format:nil error:nil] mutableCopy];
    legacy[@"current"] = EncodeSavedPhrase(bass);
    legacy[@"undo"] = @[EncodeSavedPhrase(phrase)];
    legacy[@"hasDraft"] = @NO;
    NSData *legacyData = [NSPropertyListSerialization dataWithPropertyList:legacy
      format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil];
    merlai_ui_test_restore(reopenedArranger, legacyData);
    assert(merlai_ui_test_candidate_count(reopenedArranger) == 2);
    Phrase migrated{};
    merlai_ui_test_export_phrase(reopenedArranger, &migrated);
    assert(migrated.count == bass.count && migrated.notes[0].pitch == bass.notes[0].pitch);
    assert(merlai_ui_test_drag_writer(reopenedArranger));

    Phrase dense = phrase;
    dense.count = 200;
    for (uint32_t i = 0; i < dense.count; ++i) dense.notes[i] = phrase.notes[i % phrase.count];
    merlai_ui_test_load_phrase(arranger, &dense);
    merlai_ui_test_set_candidate(arranger, &bass);
    [generateParts sendAction:generateParts.action to:generateParts.target];
    for (int i = 0; i < 100 && !generateParts.enabled; ++i) pumpPolling(.02);
    auto *generationMessage = (NSTextField *)find(arranger, @"merlai.message");
    assert(generateParts.enabled && [generationMessage.stringValue containsString:@"小節数を減らして"]);
    assert(merlai_ui_test_candidate_count(arranger) == 1);
    Phrase kept{};
    merlai_ui_test_export_phrase(arranger, &kept);
    assert(kept.count == bass.count && kept.notes[0].pitch == bass.notes[0].pitch);
    assert(merlai_ui_test_drag_writer(arranger));

    testPollingLifecycle(merlai_ui_test_create, merlai_ui_test_set_capture);
    puts("AU Cocoa UI focus, tab visibility, accessibility, and hit testing passed.");
  }
}
