#import <Cocoa/Cocoa.h>

@interface FileNode : NSObject
@property(copy) NSString *path;
@property BOOL directory;
@end

@interface FileTree : NSOutlineView
- (void)watchRoot:(FileNode *)root;
- (void)stopWatching;
- (NSArray<FileNode *> *)itemsForNode:(FileNode *)node;
@end
