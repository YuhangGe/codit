#pragma once
#import <Cocoa/Cocoa.h>

@interface MarkdownPreview : NSScrollView
- (void)render:(NSData *)source relativeTo:(NSURL *)folder;
- (void)cancel;
@end
