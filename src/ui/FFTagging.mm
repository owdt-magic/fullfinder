#import "ui/FFTagging.h"

@implementation FFTagging

+ (NSArray<NSString*>*)tagsForPath:(NSString*)path {
    NSURL* url = [NSURL fileURLWithPath:path];
    NSArray<NSString*>* tags = nil;
    if ([url getResourceValue:&tags forKey:NSURLTagNamesKey error:nil] && tags) {
        return tags;
    }
    return @[];
}

+ (BOOL)setTags:(NSArray<NSString*>*)tags forPath:(NSString*)path {
    NSURL* url = [NSURL fileURLWithPath:path];
    return [url setResourceValue:(tags ?: @[]) forKey:NSURLTagNamesKey error:nil];
}

+ (BOOL)toggleTag:(NSString*)tag forPath:(NSString*)path {
    NSMutableArray<NSString*>* tags = [[self tagsForPath:path] mutableCopy];
    NSUInteger idx = [tags indexOfObject:tag];
    if (idx == NSNotFound) {
        [tags addObject:tag];
    } else {
        [tags removeObjectAtIndex:idx];
    }
    return [self setTags:tags forPath:path];
}

+ (NSArray<NSString*>*)standardTags {
    return @[ @"Red", @"Orange", @"Yellow", @"Green", @"Blue", @"Purple", @"Gray" ];
}

+ (NSColor*)colorForTag:(NSString*)tag {
    static NSDictionary<NSString*, NSColor*>* map;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        map = @{
            @"Red" : NSColor.systemRedColor,
            @"Orange" : NSColor.systemOrangeColor,
            @"Yellow" : NSColor.systemYellowColor,
            @"Green" : NSColor.systemGreenColor,
            @"Blue" : NSColor.systemBlueColor,
            @"Purple" : NSColor.systemPurpleColor,
            @"Gray" : NSColor.systemGrayColor,
        };
    });
    return map[tag] ?: NSColor.systemGrayColor;
}

@end
