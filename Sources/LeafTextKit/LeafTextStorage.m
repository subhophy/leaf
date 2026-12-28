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

// After each edit AppKit cleans up the edited paragraphs' attributes. Its own version also checks
// glyph info (NSGlyphInfo, a font's glyph chosen by hand), and to do so asks how far "no glyph info"
// runs, which here is to the end of the file: every colour run after the edit was visited, on every
// keystroke and again for every recolouring. Plain-text source never holds glyph info, so this
// does exactly the documented clean-up (fonts, paragraph styles, attachments) and no more.
- (void)fixAttributesInRange:(NSRange)range {
    [self fixFontAttributeInRange:range];
    [self fixParagraphStyleAttributeInRange:range];
    [self fixAttachmentAttributeInRange:range];
}

- (void)replaceCharactersInRange:(NSRange)range withString:(NSString *)str {
    if (_willReplace) _willReplace(range, [_backing.string substringWithRange:range], str);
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

// Run by run in both, here rather than in Swift, which bridges each run's attributes to compare them: that took most
// of each keystroke in a long stretch without a blank line. Runs alike mostly share one dictionary.
- (void)takeAttributesOf:(NSAttributedString *)painted at:(NSInteger)location {
    NSUInteger i = 0, n = painted.length, first = NSNotFound, last = 0;
    while (i < n) {
        NSRange want, have;
        NSDictionary *wanted = [painted attributesAtIndex:i effectiveRange:&want];
        NSDictionary *had = [_backing attributesAtIndex:location + i effectiveRange:&have];
        NSUInteger end = MIN(NSMaxRange(want), NSMaxRange(have) - location);
        if (wanted != had && ![wanted isEqualToDictionary:had]) {
            [_backing setAttributes:wanted range:NSMakeRange(location + i, end - i)];
            if (first == NSNotFound) first = i;
            last = end;
        }
        i = end;
    }
    if (first == NSNotFound) return;
    [self beginEditing];
    [self edited:NSTextStorageEditedAttributes range:NSMakeRange(location + first, last - first) changeInLength:0];
    [self endEditing];
}

- (void)mapAttributes:(NS_NOESCAPE NSDictionary<NSAttributedStringKey, id> *(^)(NSDictionary<NSAttributedStringKey, id> *))made {
    NSMapTable *known = [NSMapTable mapTableWithKeyOptions:NSPointerFunctionsStrongMemory | NSPointerFunctionsObjectPointerPersonality
                                              valueOptions:NSPointerFunctionsStrongMemory];
    NSUInteger i = 0, n = _backing.length;
    if (n == 0) return;
    while (i < n) {
        NSRange run;
        NSDictionary *had = [_backing attributesAtIndex:i effectiveRange:&run], *wanted = [known objectForKey:had];
        [_backing setAttributes:wanted ?: made(had) range:NSMakeRange(i, NSMaxRange(run) - i)];
        // Kept as the text holds it: given any other dictionary, it looks for its own like it, run after run.
        if (!wanted) [known setObject:[_backing attributesAtIndex:i effectiveRange:NULL] forKey:had];
        i = NSMaxRange(run);
    }
    [self beginEditing];
    [self edited:NSTextStorageEditedAttributes range:NSMakeRange(0, n) changeInLength:0];
    [self endEditing];
}

@end
