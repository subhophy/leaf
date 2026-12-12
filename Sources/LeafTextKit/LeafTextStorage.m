#import "LeafTextStorage.h"

@implementation LeafTextStorage {
    NSMutableAttributedString *_backing;   // not a text storage: that would process every edit twice
}

- (instancetype)init {
    if ((self = [super init])) _backing = [[NSMutableAttributedString alloc] init];
    return self;
}

- (NSString *)string { return _backing.string; }

- (NSDictionary<NSAttributedStringKey, id> *)attributesAtIndex:(NSUInteger)location effectiveRange:(NSRangePointer)range {
    return [_backing attributesAtIndex:location effectiveRange:range];
}

// AppKit asks these after every edit (glyph info, fonts, paragraph styles). NSAttributedString's
// own versions step through the runs one at a time, from the start of the file each time; the
// backing string finds a run directly, so each edit costs the same in a long file as in a short one.
- (NSDictionary<NSAttributedStringKey, id> *)attributesAtIndex:(NSUInteger)location longestEffectiveRange:(NSRangePointer)range inRange:(NSRange)limit {
    return [_backing attributesAtIndex:location longestEffectiveRange:range inRange:limit];
}

- (id)attribute:(NSAttributedStringKey)name atIndex:(NSUInteger)location effectiveRange:(NSRangePointer)range {
    return [_backing attribute:name atIndex:location effectiveRange:range];
}

- (id)attribute:(NSAttributedStringKey)name atIndex:(NSUInteger)location longestEffectiveRange:(NSRangePointer)range inRange:(NSRange)limit {
    return [_backing attribute:name atIndex:location longestEffectiveRange:range inRange:limit];
}

- (void)replaceCharactersInRange:(NSRange)range withString:(NSString *)str {
    [self beginEditing];
    [_backing replaceCharactersInRange:range withString:str];
    [self edited:NSTextStorageEditedCharacters range:range changeInLength:(NSInteger)str.length - (NSInteger)range.length];
    [self endEditing];
}

- (void)setAttributes:(NSDictionary<NSAttributedStringKey, id> *)attrs range:(NSRange)range {
    [self beginEditing];
    [_backing setAttributes:attrs range:range];
    [self edited:NSTextStorageEditedAttributes range:range changeInLength:0];
    [self endEditing];
}

@end
