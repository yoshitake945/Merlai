#pragma once
#include "Phrase.h"
#import <Foundation/Foundation.h>
#include <cmath>

// Project state supports both the legacy fixed-size struct and the compact encoding.
inline NSData *EncodeSavedPhrase(const Phrase &phrase) {
  if (phrase.count > Capacity) return nil;
  NSMutableData *data = [NSMutableData dataWithBytes:&phrase.count length:sizeof(phrase.count)];
  [data appendBytes:&phrase.start length:sizeof(double)];
  [data appendBytes:&phrase.end length:sizeof(double)];
  [data appendBytes:phrase.notes.data() length:phrase.count * sizeof(Note)];
  return data;
}
inline BOOL DecodeSavedPhrase(id value, Phrase &destination) {
  Phrase checked{};
  auto *phrase = &checked;
  if (![value isKindOfClass:NSData.class]) return NO;
  NSData *data = value;
  if (data.length == sizeof(Phrase)) {
    [data getBytes:phrase length:sizeof(Phrase)];
  } else {
    constexpr NSUInteger header = sizeof(uint32_t) + 2 * sizeof(double);
    if (data.length < header) return NO;
    [data getBytes:&phrase->count range:NSMakeRange(0, sizeof(uint32_t))];
    if (phrase->count > Capacity || data.length != header + phrase->count * sizeof(Note)) return NO;
    [data getBytes:&phrase->start range:NSMakeRange(sizeof(uint32_t), sizeof(double))];
    [data getBytes:&phrase->end range:NSMakeRange(sizeof(uint32_t) + sizeof(double), sizeof(double))];
    [data getBytes:phrase->notes.data() range:NSMakeRange(header, data.length - header)];
  }
  if (phrase->count > Capacity || !std::isfinite(phrase->start) ||
      !std::isfinite(phrase->end) || (phrase->count && phrase->end <= phrase->start)) return NO;
  for (uint32_t i = 0; i < phrase->count; ++i) {
    const auto &note = phrase->notes[i];
    if (!std::isfinite(note.start) || !std::isfinite(note.end) || note.start < 0 ||
        note.end < note.start || note.end > phrase->end - phrase->start + .001 ||
        note.pitch > 127 || note.channel > 15 || note.velocity > 127) return NO;
  }
  destination = checked;
  return YES;
}
