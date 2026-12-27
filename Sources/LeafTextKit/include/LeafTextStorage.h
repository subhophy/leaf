#import <AppKit/AppKit.h>

NS_ASSUME_NONNULL_BEGIN

/// A text storage that keeps its text in a plain attributed string. Subclasses change how the text is
/// laid out (`lineBreakBeforeIndex:withinRange:` and the like) and leave the storage as fast as
/// AppKit's own: the four primitives are forwarded here, in Objective-C, because a Swift
/// subclass bridges the whole string and each run's attributes on every call (measured: typing
/// ten times slower on a 700-line file).
@interface LeafTextStorage : NSTextStorage
/// Gives the text from `location` on the attributes of `painted`, the same characters, setting only those that differ.
- (void)takeAttributesOf:(NSAttributedString *)painted at:(NSInteger)location NS_SWIFT_NAME(takeAttributes(of:at:));
/// Gives every run what `made` makes of its attributes, asked once for each set of them.
- (void)mapAttributes:(NS_NOESCAPE NSDictionary<NSAttributedStringKey, id> *(^)(NSDictionary<NSAttributedStringKey, id> *))made;
/// Told of each replacement right before it is made, whoever makes it: the range, what is there, and what comes.
@property (nonatomic, copy, nullable) void (^willReplace)(NSRange range, NSString *old, NSString *replacement);
@end

NS_ASSUME_NONNULL_END
