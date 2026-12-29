#import "file_tree.h"
#import <CoreServices/CoreServices.h>
#include "editor.h"

@interface FileNode ()
@property(copy) NSArray<FileNode *> *children;
@property(copy) NSString *watchPath;
@end

@implementation FileNode
@end

static NSString *resolvedPath(NSString *path) {
    // Match the physical paths reported by FSEvents, including /private/var.
    char *resolved = realpath(path.fileSystemRepresentation, nullptr);
    NSString *result = resolved ? @(resolved) : path;
    free(resolved);
    return result.precomposedStringWithCanonicalMapping;
}

static NSArray<FileNode *> *readChildren(NSString *path, NSError **error) {
    NSFileManager *fs = NSFileManager.defaultManager;
    NSArray *names = [fs contentsOfDirectoryAtPath:path error:error];
    if (!names) return nil;
    NSMutableArray *nodes = [NSMutableArray arrayWithCapacity:names.count];
    for (NSString *name in names) {
        if ([name isEqual:@".DS_Store"]) continue;
        FileNode *node = [FileNode new];
        node.path = [path stringByAppendingPathComponent:name];
        BOOL dir = NO;
        [fs fileExistsAtPath:node.path isDirectory:&dir];
        node.directory = dir;
        [nodes addObject:node];
    }
    [nodes sortUsingComparator:^NSComparisonResult(FileNode *a, FileNode *b) {
        if (a.directory != b.directory) return a.directory ? NSOrderedAscending : NSOrderedDescending;
        return [a.path localizedStandardCompare:b.path];
    }];
    return nodes;
}

// Keep AppKit's item identities and the cached children of unchanged folders.
static BOOL mergeChildren(FileNode *parent, NSArray<FileNode *> *children) {
    NSMutableDictionary *previous = [NSMutableDictionary dictionaryWithCapacity:parent.children.count];
    for (FileNode *node in parent.children) previous[node.path] = node;
    NSMutableArray *merged = [NSMutableArray arrayWithCapacity:children.count];
    for (FileNode *node in children) {
        FileNode *old = previous[node.path];
        [merged addObject:old && old.directory == node.directory ? old : node];
    }
    if ([parent.children isEqualToArray:merged]) return NO;
    parent.children = merged;
    return YES;
}

@implementation FileTree {
    FileNode *root;
    FSEventStreamRef stream;
    NSHashTable<FileNode *> *loaded;
    NSMutableSet<FileNode *> *pending;
    BOOL reading;
}

static constexpr CGFloat arrowPadding = 5;

- (NSRect)frameOfOutlineCellAtRow:(NSInteger)row {
    NSRect frame = [super frameOfOutlineCellAtRow:row];
    return NSIsEmptyRect(frame) ? frame : NSOffsetRect(frame, arrowPadding, 0);
}
- (NSRect)frameOfCellAtColumn:(NSInteger)column row:(NSInteger)row {
    NSRect frame = [super frameOfCellAtColumn:column row:row];
    if (column == 0 && !NSIsEmptyRect(frame)) {
        FileNode *node = [self itemAtRow:row];
        CGFloat inset = 2 * arrowPadding - (node.directory ? 0 : FileIconAdvance);
        frame.origin.x += inset;
        frame.size.width = MAX(0, frame.size.width - inset);
    }
    return frame;
}
// Open a file on the first press. AppKit handles directory disclosure.
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (void)mouseDown:(NSEvent *)event {
    NSInteger row = [self rowAtPoint:[self convertPoint:event.locationInWindow fromView:nil]];
    FileNode *node = row < 0 ? nil : [self itemAtRow:row];
    if (!node || node.directory) {
        [super mouseDown:event];
        return;
    }
    [self selectRowIndexes:[NSIndexSet indexSetWithIndex:row] byExtendingSelection:NO];
    [self sendAction:self.action to:self.target];
}

- (NSArray<FileNode *> *)itemsForNode:(FileNode *)node {
    if (node && !node.children) {
        NSError *error = nil;
        node.watchPath = resolvedPath(node.path);
        node.children = readChildren(node.path, &error) ?: @[];
        [loaded addObject:node];
        if (error) codit_error(error.localizedDescription.UTF8String);
    }
    return node.children;
}

- (void)reloadDirectories:(NSArray<FileNode *> *)changed {
    if (!changed.count) return;
    FileNode *selection = self.selectedRow < 0 ? nil : [self itemAtRow:self.selectedRow];
    NSPoint origin = self.visibleRect.origin;
    NSInteger top = [self rowAtPoint:origin];
    FileNode *anchor = top < 0 || origin.y <= 0 ? nil : [self itemAtRow:top];
    CGFloat offset = anchor ? origin.y - NSMinY([self rectOfRow:top]) : 0;

    if ([changed containsObject:root]) {
        [self reloadData];
    } else {
        for (FileNode *node in changed) {
            if ([self rowForItem:node] >= 0 && [self isItemExpanded:node])
                [self reloadItem:node reloadChildren:YES];
        }
    }
    NSInteger row = selection ? [self rowForItem:selection] : -1;
    if (row >= 0) [self selectRowIndexes:[NSIndexSet indexSetWithIndex:row] byExtendingSelection:NO];
    else [self deselectAll:nil];
    row = anchor ? [self rowForItem:anchor] : -1;
    if (row >= 0) origin.y = NSMinY([self rectOfRow:row]) + offset;
    [self scrollPoint:origin];
}

// Coalesce bursts into 200 ms batches. At most one read runs per workspace,
// even when a build is continuously creating files.
- (void)scheduleRefresh {
    if (reading || !pending.count) return;
    reading = YES;
    [self performSelector:@selector(refreshPending) withObject:nil afterDelay:0.2];
}

- (void)refreshPending {
    FileNode *workspace = root;
    NSArray<FileNode *> *batch = pending.allObjects;
    [pending removeAllObjects];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSMutableArray *snapshots = [NSMutableArray arrayWithCapacity:batch.count];
        for (FileNode *node in batch) {
            @autoreleasepool {
                NSError *error = nil;
                NSArray *children = readChildren(node.path, &error);
                // Keep the last listing on transient I/O or permission errors.
                if ([error.domain isEqual:NSCocoaErrorDomain] &&
                    (error.code == NSFileReadNoSuchFileError || error.code == NSFileNoSuchFileError))
                    children = @[];
                [snapshots addObject:children ?: NSNull.null];
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (self->root != workspace) return;
            NSMutableArray *changed = [NSMutableArray array];
            for (NSUInteger i = 0; i < batch.count; ++i) {
                if (snapshots[i] != NSNull.null && mergeChildren(batch[i], snapshots[i]))
                    [changed addObject:batch[i]];
            }
            [self reloadDirectories:changed];
            self->reading = NO;
            [self scheduleRefresh];
        });
    });
}

static void events(ConstFSEventStreamRef source, void *context, size_t count, void *eventPaths,
                   const FSEventStreamEventFlags flags[], const FSEventStreamEventId[]) {
    FileTree *tree = (__bridge FileTree *)context;
    if (source != tree->stream) return;
    NSArray<NSString *> *paths = (__bridge NSArray *)eventPaths;
    NSMutableSet *affected = [NSMutableSet set];
    for (size_t i = 0; i < count; ++i) {
        if (flags[i] & (kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagRootChanged |
                        kFSEventStreamEventFlagUnmount | kFSEventStreamEventFlagMount)) {
            [tree->pending addObjectsFromArray:tree->loaded.allObjects];
            [tree scheduleRefresh];
            return;
        }
        if (!(flags[i] & (kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemRemoved |
                          kFSEventStreamEventFlagItemRenamed))) continue;
        NSString *path = paths[i].precomposedStringWithCanonicalMapping;
        [affected addObject:path.stringByDeletingLastPathComponent];
        if (flags[i] & kFSEventStreamEventFlagItemIsDir) [affected addObject:path];
    }
    if (!affected.count) return;
    for (FileNode *node in tree->loaded) {
        if ([affected containsObject:node.watchPath]) [tree->pending addObject:node];
    }
    [tree scheduleRefresh];
}

- (void)watchRoot:(FileNode *)node {
    [self stopWatching];
    root = node;
    loaded = [NSHashTable weakObjectsHashTable];
    pending = [NSMutableSet set];
    FSEventStreamContext context = {0, (__bridge void *)self, nullptr, nullptr, nullptr};
    stream = FSEventStreamCreate(nullptr, events, &context, (__bridge CFArrayRef)@[resolvedPath(node.path)],
        kFSEventStreamEventIdSinceNow, 0.05, kFSEventStreamCreateFlagUseCFTypes |
        kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagWatchRoot);
    if (stream) {
        FSEventStreamSetDispatchQueue(stream, dispatch_get_main_queue());
        if (FSEventStreamStart(stream)) return;
        FSEventStreamInvalidate(stream);
        FSEventStreamRelease(stream);
        stream = nullptr;
    }
    codit_error("无法监听目录变化，请重新打开目录以刷新。");
}

- (void)stopWatching {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(refreshPending) object:nil];
    if (stream) {
        FSEventStreamStop(stream);
        FSEventStreamInvalidate(stream);
        FSEventStreamRelease(stream);
        stream = nullptr;
    }
    root = nil;
    loaded = nil;
    pending = nil;
    reading = NO;
}

- (void)dealloc { [self stopWatching]; }
@end
