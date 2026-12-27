#import <Cocoa/Cocoa.h>

// Real macOS Finder tags, read and written through NSURL resource
// values (backed by the com.apple.metadata:_kMDItemUserTags xattr),
// so tags set here show up in Finder and vice versa.
@interface FFTagging : NSObject

+ (NSArray<NSString*>*)tagsForPath:(NSString*)path;
+ (BOOL)setTags:(NSArray<NSString*>*)tags forPath:(NSString*)path;
+ (BOOL)toggleTag:(NSString*)tag forPath:(NSString*)path;

// The seven standard Finder color tags, in label order.
+ (NSArray<NSString*>*)standardTags;
+ (NSColor*)colorForTag:(NSString*)tag;  // gray dot for custom tags

@end
