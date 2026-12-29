#import "markdown.h"
#import <ImageIO/ImageIO.h>
#include "dark2026.h"

// Matches src/markdown.rs. Rust calls the sink synchronously on the render queue.
struct MarkdownStyle {
    uint8_t heading, indent;
    bool bold, italic, strike, code, block, quote, image;
    uint32_t columns, row, column;
};
using Sink = bool (*)(void *, const uint8_t *, size_t, MarkdownStyle, const uint8_t *, size_t);
extern "C" void codit_markdown(const uint8_t *, size_t, void *, Sink);

static NSColor *rgb(int c) {
    return [NSColor colorWithSRGBRed:((c >> 16) & 255) / 255.0 green:((c >> 8) & 255) / 255.0
        blue:(c & 255) / 255.0 alpha:1];
}

@interface MarkdownRenderer : NSObject {
    NSTextTable *table;
    NSTextTableBlock *cell;
    NSMutableDictionary<NSNumber *, NSDictionary *> *styles;
}
@property(readonly) NSMutableAttributedString *output;
@property(copy) NSURL *folder;
@property(weak) NSOperation *job;
@end

@implementation MarkdownRenderer
- (instancetype)init {
    if ((self = [super init])) {
        _output = [NSMutableAttributedString new];
        styles = [NSMutableDictionary dictionary];
    }
    return self;
}

- (NSDictionary *)attributes:(MarkdownStyle)s {
    using namespace Dark2026;
    unsigned key = s.heading | s.indent << 3 | s.bold << 7 | s.italic << 8 |
        s.strike << 9 | s.code << 10 | s.block << 11 | s.quote << 12;
    if (!s.columns && styles[@(key)]) return styles[@(key)];
    CGFloat sizes[] = {14, 26, 21, 18, 16, 15, 14};
    CGFloat size = sizes[s.heading];
    NSFontWeight weight = s.heading || s.bold ? NSFontWeightSemibold : NSFontWeightRegular;
    NSFont *font = s.code || s.block ? [NSFont monospacedSystemFontOfSize:13 weight:weight]
                                    : [NSFont systemFontOfSize:size weight:weight];
    if (s.italic) {
        NSFontDescriptor *italic = [font.fontDescriptor fontDescriptorWithSymbolicTraits:
            font.fontDescriptor.symbolicTraits | NSFontDescriptorTraitItalic];
        font = [NSFont fontWithDescriptor:italic size:font.pointSize] ?: font;
    }
    NSMutableParagraphStyle *p = [NSMutableParagraphStyle new];
    p.lineSpacing = 4;
    p.paragraphSpacingBefore = s.heading ? 9 : 0;
    p.paragraphSpacing = s.indent ? 5 : 10;
    p.firstLineHeadIndent = s.indent ? (s.indent - 1) * 18 : 0;
    p.headIndent = s.indent * 18;
    if (s.columns) {
        if (!cell || cell.startingRow != s.row || cell.startingColumn != s.column) {
            if (!s.row && !s.column) {
                table = [NSTextTable new];
                table.numberOfColumns = s.columns;
                table.collapsesBorders = YES;
                table.layoutAlgorithm = NSTextTableFixedLayoutAlgorithm;
            }
            cell = [[NSTextTableBlock alloc] initWithTable:table startingRow:s.row
                rowSpan:1 startingColumn:s.column columnSpan:1];
            [cell setContentWidth:100. / s.columns type:NSTextBlockValueTypePercentage];
            [cell setWidth:6 type:NSTextBlockValueTypeAbsolute forLayer:NSTextBlockLayerPadding];
            [cell setWidth:1 type:NSTextBlockValueTypeAbsolute forLayer:NSTextBlockLayerBorder];
            [cell setBorderColor:rgb(inputBorder)];
            if (!s.row) cell.backgroundColor = rgb(widget);
        }
        p.textBlocks = @[cell];
        p.paragraphSpacing = p.lineSpacing = 0;
    } else if (s.block || s.quote) {
        NSTextBlock *block = [NSTextBlock new];
        [block setContentWidth:93 type:NSTextBlockValueTypePercentage];
        block.backgroundColor = rgb(panel);
        [block setWidth:9 type:NSTextBlockValueTypeAbsolute forLayer:NSTextBlockLayerPadding];
        [block setWidth:7 type:NSTextBlockValueTypeAbsolute forLayer:NSTextBlockLayerMargin edge:NSMaxYEdge];
        if (s.quote) {
            [block setWidth:3 type:NSTextBlockValueTypeAbsolute forLayer:NSTextBlockLayerBorder edge:NSMinXEdge];
            [block setBorderColor:rgb(active)];
        }
        p.textBlocks = @[block];
        p.paragraphSpacing = 0;
    }
    int color = s.code ? variable : s.block ? string : s.heading || s.bold ? identifier : foreground;
    NSMutableDictionary *attrs = [@{NSFontAttributeName:font, NSForegroundColorAttributeName:rgb(color),
        NSParagraphStyleAttributeName:p} mutableCopy];
    if (s.strike) attrs[NSStrikethroughStyleAttributeName] = @(NSUnderlineStyleSingle);
    if (s.code) attrs[NSBackgroundColorAttributeName] = rgb(widget);
    if (!s.columns) styles[@(key)] = attrs;
    return attrs;
}

// Only read relative raster images below the document folder. Limit decoding
// to thumbnail resolution and never follow network URLs or HTML resources.
- (NSAttributedString *)image:(NSString *)target {
    NSString *path = target.stringByRemovingPercentEncoding;
    if (!path.length || path.isAbsolutePath || [path containsString:@":"]) return nil;
    NSURL *url = [_folder URLByAppendingPathComponent:path].URLByResolvingSymlinksInPath;
    NSString *prefix = [_folder.URLByResolvingSymlinksInPath.path stringByAppendingString:@"/"];
    if (![url.path hasPrefix:prefix]) return nil;
    NSNumber *regular;
    if (![url getResourceValue:&regular forKey:NSURLIsRegularFileKey error:nil] || !regular.boolValue) return nil;
    CGImageSourceRef source = CGImageSourceCreateWithURL((__bridge CFURLRef)url, nullptr);
    if (!source) return nil;
    NSDictionary *opts = @{(__bridge NSString *)kCGImageSourceCreateThumbnailFromImageAlways:@YES,
        (__bridge NSString *)kCGImageSourceCreateThumbnailWithTransform:@YES,
        (__bridge NSString *)kCGImageSourceThumbnailMaxPixelSize:@520};
    CGImageRef bitmap = CGImageSourceCreateThumbnailAtIndex(source, 0, (__bridge CFDictionaryRef)opts);
    CFRelease(source);
    if (!bitmap) return nil;
    CGFloat w = CGImageGetWidth(bitmap), h = CGImageGetHeight(bitmap);
    CGFloat scale = MIN(1., 250. / MAX(w, h));
    NSTextAttachment *attachment = [NSTextAttachment new];
    attachment.image = [[NSImage alloc] initWithCGImage:bitmap size:NSMakeSize(w * scale, h * scale)];
    CGImageRelease(bitmap);
    return [NSAttributedString attributedStringWithAttachment:attachment];
}

- (void)append:(NSString *)text style:(MarkdownStyle)s target:(NSString *)target {
    if (s.image) {
        NSAttributedString *image = [self image:target];
        if (image) { [_output appendAttributedString:image]; return; }
        if (!text.length) text = @"[图片]";
    }
    NSDictionary *attrs = [self attributes:s];
    if (target.length && !s.image) {
        NSURL *url = [NSURL URLWithString:target];
        if ([@[@"https", @"http", @"mailto"] containsObject:url.scheme.lowercaseString]) {
            NSMutableDictionary *link = [attrs mutableCopy];
            link[NSLinkAttributeName] = url;
            attrs = link;
        }
    }
    [_output appendAttributedString:[[NSAttributedString alloc] initWithString:text attributes:attrs]];
}
@end

static bool appendRun(void *context, const uint8_t *data, size_t length, MarkdownStyle style,
                      const uint8_t *url, size_t urlLength) {
    @autoreleasepool {
        MarkdownRenderer *renderer = (__bridge MarkdownRenderer *)context;
        if (renderer.job.cancelled) return false;
        NSString *target = urlLength ? [[NSString alloc] initWithBytes:url length:urlLength encoding:NSUTF8StringEncoding] : nil;
        [renderer append:[[NSString alloc] initWithBytes:data length:length encoding:NSUTF8StringEncoding]
                   style:style target:target];
        return true;
    }
}

@implementation MarkdownPreview {
    NSTextView *text;
    NSOperation *pending;
}
- (instancetype)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.hasVerticalScroller = YES;
        self.verticalScrollElasticity = NSScrollElasticityNone;
        self.backgroundColor = rgb(Dark2026::background);
        text = [[NSTextView alloc] initWithFrame:self.contentView.bounds];
        text.editable = NO;
        text.selectable = YES;
        text.drawsBackground = NO;
        text.textContainerInset = NSMakeSize(16, 12);
        text.autoresizingMask = NSViewWidthSizable;
        text.verticallyResizable = YES;
        text.horizontallyResizable = NO;
        text.maxSize = NSMakeSize(CGFLOAT_MAX, CGFLOAT_MAX);
        text.textContainer.containerSize = NSMakeSize(frame.size.width, CGFLOAT_MAX);
        text.textContainer.widthTracksTextView = YES;
        text.layoutManager.allowsNonContiguousLayout = YES;
        text.linkTextAttributes = @{NSForegroundColorAttributeName:rgb(Dark2026::literal),
                                    NSUnderlineStyleAttributeName:@(NSUnderlineStyleSingle)};
        self.documentView = text;
    }
    return self;
}
- (void)cancel {
    [pending cancel];
    pending = nil;
}
- (void)render:(NSData *)source relativeTo:(NSURL *)folder {
    [self cancel];
    static NSOperationQueue *queue = [] {
        NSOperationQueue *q = [NSOperationQueue new];
        q.maxConcurrentOperationCount = 1;
        q.qualityOfService = NSQualityOfServiceUserInitiated;
        return q;
    }();
    __weak MarkdownPreview *owner = self;
    NSBlockOperation *operation = [NSBlockOperation new];
    __weak NSOperation *job = operation;
    [operation addExecutionBlock:^{
        @autoreleasepool {
            MarkdownRenderer *renderer = [MarkdownRenderer new];
            renderer.folder = folder;
            renderer.job = job;
            codit_markdown(static_cast<const uint8_t *>(source.bytes), source.length,
                           (__bridge void *)renderer, appendRun);
            if (job.cancelled) return;
            dispatch_async(dispatch_get_main_queue(), ^{
                MarkdownPreview *view = owner;
                if (!view || !job || view->pending != job) return;
                NSPoint origin = view.contentView.bounds.origin;
                [view->text.textStorage setAttributedString:renderer.output];
                [view->text scrollPoint:origin];
                view->pending = nil;
            });
        }
    }];
    pending = operation;
    [queue addOperation:operation];
}
@end
