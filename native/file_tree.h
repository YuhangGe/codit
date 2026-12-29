#import <Cocoa/Cocoa.h>

@interface FileNode : NSObject
@property(copy) NSString *path;
@property BOOL directory;
@end

// Files use the disclosure column for their icon so sibling labels align.
static constexpr CGFloat FileIconAdvance = 19;

@interface FileTree : NSOutlineView
- (void)watchRoot:(FileNode *)root;
- (void)stopWatching;
- (NSArray<FileNode *> *)itemsForNode:(FileNode *)node;
@end
