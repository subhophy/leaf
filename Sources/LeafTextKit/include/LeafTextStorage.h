#import <AppKit/AppKit.h>

NS_ASSUME_NONNULL_BEGIN

/// A text storage that keeps its text in a plain attributed string. Subclasses change how the text is
/// laid out (`lineBreakBeforeIndex:withinRange:` and the like) and leave the storage as fast as
/// AppKit's own: the four primitives are forwarded here, in Objective-C, because a Swift
/// subclass bridges the whole string and each run's attributes on every call (measured: typing
/// ten times slower on a 700-line file).
@interface LeafTextStorage : NSTextStorage
@end

NS_ASSUME_NONNULL_END
