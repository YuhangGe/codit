#import <Cocoa/Cocoa.h>
#import <Carbon/Carbon.h>
#import "ScintillaView.h"
#include "editor.h"
#import "markdown.h"
#import "file_tree.h"
#include "dark2026.h"
#include "codicons.h"
#include "seti.h"
#include <algorithm>
#include <fnmatch.h>

extern "C" const uint8_t *codit_icon_font(bool seti, size_t *length);

static NSColor *rgb(int c) {
    return [NSColor colorWithSRGBRed:((c >> 16) & 255) / 255.0 green:((c >> 8) & 255) / 255.0
        blue:(c & 255) / 255.0 alpha:1];
}

// Private fonts, never registered with the system.
static CTFontRef loadIconFont(bool seti) {
    size_t length;
    const uint8_t *data = codit_icon_font(seti, &length);
    CGDataProviderRef provider = CGDataProviderCreateWithData(nullptr, data, length, nullptr);
    CGFontRef cg = CGFontCreateWithDataProvider(provider);
    CGDataProviderRelease(provider);
    if (!cg) return nullptr;
    CTFontRef font = CTFontCreateWithGraphicsFont(cg, seti ? 20 : 16, nullptr, nullptr);
    CGFontRelease(cg);
    return font;
}

// Seti reuses glyphs with different colors, e.g. C++ and Objective-C++.
static NSImage *iconImage(unichar code, int color) {
    static NSMutableDictionary<NSNumber *, NSImage *> *cache = [NSMutableDictionary dictionary];
    NSNumber *key = @((uint64_t(code) << 32) | uint32_t(color));
    NSImage *image = cache[key];
    if (image) return image;
    static CTFontRef fonts[2] = {};
    CTFontRef &font = fonts[color >= 0];
    if (!font) font = loadIconFont(color >= 0);
    CGGlyph glyph;
    if (!font || !CTFontGetGlyphsForCharacters(font, &code, &glyph, 1)) return nil;
    image = [[NSImage alloc] initWithSize:NSMakeSize(16, 16)];
    CGRect bounds;
    CGFloat fit = 1;
    if (color < 0) {
        bounds = CTFontGetBoundingRectsForGlyphs(font, kCTFontOrientationHorizontal, &glyph, nullptr, 1);
    } else {
        // Seti's font metrics include an empty point at (0,0). Center the actual outline.
        CGPathRef outline = CTFontCreatePathForGlyph(font, glyph, nullptr);
        if (!outline) return nil;
        bounds = CGPathGetPathBoundingBox(outline);
        CGPathRelease(outline);
        fit = MIN(1, 15 / MAX(bounds.size.width, bounds.size.height));
    }
    for (int scale : {1, 2}) {
        NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:nullptr
            pixelsWide:16*scale pixelsHigh:16*scale bitsPerSample:8 samplesPerPixel:4
            hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
        NSGraphicsContext *context = [NSGraphicsContext graphicsContextWithBitmapImageRep:rep];
        CGContextScaleCTM(context.CGContext, scale, scale);
        if (color >= 0) CGContextSetFillColorWithColor(context.CGContext, rgb(color).CGColor);
        CGContextScaleCTM(context.CGContext, fit, fit);
        CGPoint pos = CGPointMake(round((8-fit*CGRectGetMidX(bounds))*scale)/(scale*fit),
                                  round((8-fit*CGRectGetMidY(bounds))*scale)/(scale*fit));
        CTFontDrawGlyphs(font, &glyph, &pos, 1, context.CGContext);
        rep.size = image.size;
        [image addRepresentation:rep];
    }
    [image setTemplate:color < 0];
    cache[key] = image;
    return image;
}

static NSImage *codicon(unichar code) {
    return iconImage(code, -1);
}

static Seti::Icon fileSymbol(NSString *path) {
    auto lookup = [](const auto &table, const char *key) -> const Seti::Icon * {
        auto it = std::lower_bound(std::begin(table), std::end(table), key,
            [](const auto &entry, const char *value) { return strcmp(entry.key, value) < 0; });
        return it != std::end(table) && strcmp(it->key, key) == 0 ? &it->icon : nullptr;
    };
    NSString *filename = path.lastPathComponent.lowercaseString;
    const char *name = filename.UTF8String;
    if (!name || !*name) return Seti::fallback;
    if (auto icon = lookup(Seti::names, name)) return *icon;
    for (const auto &entry : Seti::patterns)
        if (fnmatch(entry.key, name, 0) == 0) return entry.icon;
    // Try compound suffixes such as "test.ts" before "ts", including dotfiles.
    for (auto dot = strchr(name, '.'); dot; dot = strchr(dot + 1, '.'))
        if (auto icon = lookup(Seti::suffixes, dot + 1)) return *icon;
    return Seti::fallback;
}

static NSImage *fileIcon(NSString *path) {
    auto symbol = fileSymbol(path);
    return iconImage(symbol.code, symbol.color);
}

intptr_t codit_message(void *view, unsigned message, uintptr_t w, intptr_t l) {
    return [(__bridge ScintillaView *)view message:message wParam:w lParam:l];
}

void codit_error(const char *message) {
    NSAlert *alert = [NSAlert new];
    alert.messageText = @"无法完成操作";
    alert.informativeText = @(message);
    [alert runModal];
}

@interface Tab : NSObject {
@public
    Editor editor;
}
@property(strong) ScintillaView *view;
@property BOOL previewing;
@property(strong) NSView *placeholder;
@property(readonly) NSView *page;
@property(readonly) NSURL *fileURL;
@property(strong) NSView *tile;
@property(strong) NSButton *title;
@property(strong) NSButton *close;
@property(copy) NSString *untitled;
@end

@implementation Tab
- (NSView *)page { return _view ?: _placeholder; }
- (NSURL *)fileURL { return [NSURL fileURLWithPath:@(editor.path.c_str())]; }
- (NSString *)name {
    return editor.path.empty() ? _untitled : @(editor.path.c_str()).lastPathComponent;
}
- (void)revealFile:(id)sender {
    [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[self.fileURL]];
}
- (void)openExternally:(id)sender {
    if (![NSWorkspace.sharedWorkspace openURL:self.fileURL])
        codit_error("无法用默认应用打开此文件，请在 Finder 中选择打开方式。");
}
- (NSView *)unsupportedPage {
    NSView *page = [NSView new];
    page.wantsLayer = YES;
    page.layer.backgroundColor = rgb(Dark2026::background).CGColor;

    NSImageView *icon = [NSImageView imageViewWithImage:
        [NSWorkspace.sharedWorkspace iconForFile:self.fileURL.path]];
    icon.imageScaling = NSImageScaleProportionallyUpOrDown;
    [icon.widthAnchor constraintEqualToConstant:64].active = YES;
    [icon.heightAnchor constraintEqualToConstant:64].active = YES;
    NSTextField *name = [NSTextField labelWithString:self.name];
    name.font = [NSFont systemFontOfSize:18 weight:NSFontWeightSemibold];
    name.lineBreakMode = NSLineBreakByTruncatingMiddle;
    name.toolTip = self.fileURL.path;
    [name.widthAnchor constraintLessThanOrEqualToConstant:480].active = YES;
    NSTextField *reason = [NSTextField labelWithString:@"暂不支持此文件格式。Codit 只能编辑 UTF-8 文本。"];
    reason.textColor = rgb(Dark2026::label);

    NSButton *reveal = [NSButton buttonWithTitle:@"在 Finder 中显示" target:self action:@selector(revealFile:)];
    NSButton *open = [NSButton buttonWithTitle:@"用默认应用打开" target:self action:@selector(openExternally:)];
    open.bezelColor = rgb(Dark2026::active);
    NSStackView *actions = [NSStackView stackViewWithViews:@[reveal, open]];
    actions.spacing = 12;
    NSStackView *stack = [NSStackView stackViewWithViews:@[icon, name, reason, actions]];
    stack.orientation = NSUserInterfaceLayoutOrientationVertical;
    stack.alignment = NSLayoutAttributeCenterX;
    stack.spacing = 10;
    [stack setCustomSpacing:22 afterView:reason];
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [page addSubview:stack];
    [stack.centerXAnchor constraintEqualToAnchor:page.centerXAnchor].active = YES;
    [stack.centerYAnchor constraintEqualToAnchor:page.centerYAnchor].active = YES;
    return page;
}
@end

static NSButton *icon(unichar symbol, NSString *label, id target, SEL action) {
    NSButton *button = [NSButton buttonWithImage:codicon(symbol) target:target action:action];
    button.accessibilityLabel = label;
    button.bordered = NO;
    button.toolTip = label;
    button.contentTintColor = rgb(Dark2026::muted);
    return button;
}

static NSTextField *label(NSString *text) {
    NSTextField *field = [NSTextField labelWithString:text];
    field.font = [NSFont systemFontOfSize:12];
    field.textColor = rgb(Dark2026::muted);
    field.lineBreakMode = NSLineBreakByTruncatingTail;
    return field;
}

@interface FindBar : NSView
@end

@implementation FindBar
- (void)resetCursorRects {
    [super resetCursorRects];
    // Cover Scintilla's I-beam. The text fields supply their own cursor rects.
    [self addCursorRect:self.visibleRect cursor:NSCursor.arrowCursor];
}
@end

@interface EditorWindow : NSWindowController <NSWindowDelegate, NSOutlineViewDataSource,
    NSOutlineViewDelegate, ScintillaNotificationProtocol, NSTextFieldDelegate, NSMenuItemValidation> {
    MarkdownPreview *preview;
    NSButton *previewButton;
    NSView *sidebar, *main, *bar, *strip;
    NSScrollView *files, *tabScroll;
    FileTree *tree;
    NSTextField *folderName, *status, *query, *replacement, *feedback;
    NSView *crumbs, *crumbLine, *findRow, *replaceRow;
    NSButton *matchCase, *wholeWord, *regexMode, *preserveCase, *selectionOnly, *disclosure;
    NSArray<NSButton *> *matchActions;
    NSRange searchRange;
    BOOL searching;
    FileNode *root;
    NSMutableArray<Tab *> *tabs;
    Tab *current;
    __weak Tab *startupTab;
    int untitled;
    BOOL findVisible;
    NSButton *addButton, *saveButton, *findButton;
}
- (void)buildWithFolder:(NSString *)folder paths:(NSArray<NSString *> *)paths;
- (void)showPath:(NSString *)path;
- (void)deleteCurrentLine:(id)sender;
- (BOOL)windowShouldClose:(NSWindow *)sender;
@end

@interface EditorContentView : SCIContentView
@end

@implementation EditorContentView
- (void)keyDown:(NSEvent *)event {
    // When AppKit skips the menu, Scintilla maps Command-Backspace to DelWordLeft.
    const auto modifiers = NSEventModifierFlagCommand | NSEventModifierFlagOption |
        NSEventModifierFlagShift | NSEventModifierFlagControl | NSEventModifierFlagFunction;
    if (event.keyCode == kVK_Delete && (event.modifierFlags & modifiers) == NSEventModifierFlagCommand &&
        !self.hasMarkedText) {
        [NSApp sendAction:@selector(deleteCurrentLine:) to:self.window.windowController from:self];
        return;
    }
    [super keyDown:event];
}
@end

@interface EditorView : ScintillaView
@end

@implementation EditorView
+ (Class)contentViewClass { return EditorContentView.class; }
@end

@interface App : NSObject <NSApplicationDelegate>
@property(readonly) NSMutableArray<EditorWindow *> *editors;
@property(readonly) NSMutableArray<NSArray<NSURL *> *> *startupRequests;
@end

extern "C" void codit_manage_cli(bool install, void (*report)(bool, const char *));
static void cliResult(bool success, const char *message) {
    NSString *detail = @(message);
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!detail.length) return;
        NSAlert *alert = [NSAlert new];
        alert.messageText = success ? @"命令行工具 codit" : @"无法更改命令行工具";
        alert.informativeText = detail;
        [alert runModal];
    });
}

@implementation App
- (instancetype)init {
    if ((self = [super init])) {
        _editors = [NSMutableArray array];
        _startupRequests = [NSMutableArray array];
    }
    return self;
}
- (void)manageCLI:(NSMenuItem *)sender {
    bool install = sender.tag == 1;
    static dispatch_queue_t queue = dispatch_queue_create("local.codit.cli", DISPATCH_QUEUE_SERIAL);
    dispatch_async(queue, ^{ codit_manage_cli(install, cliResult); });
}
- (void)menus {
    NSMenu *menu = [NSMenu new];
    NSApp.mainMenu = menu;
    auto section = [&](NSString *title) {
        NSMenuItem *item = [menu addItemWithTitle:title action:nil keyEquivalent:@""];
        item.submenu = [[NSMenu alloc] initWithTitle:title];
        return item.submenu;
    };
    NSMenu *app = section(@"Codit");
    [app addItemWithTitle:@"安装命令行工具“codit”…" action:@selector(manageCLI:) keyEquivalent:@""].tag = 1;
    [app addItemWithTitle:@"卸载命令行工具“codit”…" action:@selector(manageCLI:) keyEquivalent:@""];
    [app addItem:NSMenuItem.separatorItem];
    [app addItemWithTitle:@"隐藏 Codit" action:@selector(hide:) keyEquivalent:@"h"];
    [app addItemWithTitle:@"退出 Codit" action:@selector(terminate:) keyEquivalent:@"q"];
    NSMenu *file = section(@"文件");
    [file addItemWithTitle:@"新建窗口" action:@selector(newEditorWindow:) keyEquivalent:@"N"];
    [file addItemWithTitle:@"新建标签页" action:@selector(newTab:) keyEquivalent:@"n"];
    [file addItemWithTitle:@"打开文件…" action:@selector(openFile:) keyEquivalent:@"o"];
    [file addItemWithTitle:@"打开目录…" action:@selector(openFolder:) keyEquivalent:@"O"];
    [file addItem:NSMenuItem.separatorItem];
    [file addItemWithTitle:@"保存" action:@selector(save:) keyEquivalent:@"s"];
    [file addItemWithTitle:@"另存为…" action:@selector(saveAs:) keyEquivalent:@"S"];
    [file addItemWithTitle:@"关闭标签页" action:@selector(closeTabOrQuit:) keyEquivalent:@"w"];
    [file addItemWithTitle:@"关闭窗口" action:@selector(performClose:) keyEquivalent:@"W"];
    NSMenu *edit = section(@"编辑");
    [edit addItemWithTitle:@"撤销" action:@selector(undo:) keyEquivalent:@"z"];
    [edit addItemWithTitle:@"重做" action:@selector(redo:) keyEquivalent:@"Z"];
    [edit addItem:NSMenuItem.separatorItem];
    [edit addItemWithTitle:@"剪切" action:@selector(cut:) keyEquivalent:@"x"];
    [edit addItemWithTitle:@"复制" action:@selector(copy:) keyEquivalent:@"c"];
    [edit addItemWithTitle:@"粘贴" action:@selector(paste:) keyEquivalent:@"v"];
    [edit addItemWithTitle:@"删除整行" action:@selector(deleteCurrentLine:) keyEquivalent:@"\x7f"];
    [edit addItemWithTitle:@"全选" action:@selector(selectAll:) keyEquivalent:@"a"];
    NSMenu *search = section(@"查找");
    [search addItemWithTitle:@"查找" action:@selector(showFind:) keyEquivalent:@"f"];
    [search addItemWithTitle:@"查找和替换" action:@selector(showReplace:) keyEquivalent:@"f"]
        .keyEquivalentModifierMask = NSEventModifierFlagCommand | NSEventModifierFlagOption;
    [search addItemWithTitle:@"下一个" action:@selector(next:) keyEquivalent:@"g"];
    [search addItemWithTitle:@"上一个" action:@selector(previous:) keyEquivalent:@"G"];
    NSMenu *view = section(@"视图");
    [view addItemWithTitle:@"显示或隐藏目录" action:@selector(toggleSidebar:) keyEquivalent:@"b"];
    [view addItemWithTitle:@"Markdown 预览" action:@selector(togglePreview:) keyEquivalent:@"V"];
    [view addItemWithTitle:@"上一标签页" action:@selector(cycle:) keyEquivalent:@"{"].tag = -1;
    [view addItemWithTitle:@"下一标签页" action:@selector(cycle:) keyEquivalent:@"}"].tag = 1;
}

- (void)openWindowWithFolder:(NSString *)folder paths:(NSArray<NSString *> *)paths {
    NSWindow *previous = _editors.lastObject.window;
    NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 1100, 720)
        styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskResizable |
                  NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable
        backing:NSBackingStoreBuffered defer:NO];
    window.tabbingMode = NSWindowTabbingModeDisallowed;
    if (previous && !(previous.styleMask & NSWindowStyleMaskFullScreen)) {
        [window setFrame:previous.frame display:NO];
        [window cascadeTopLeftFromPoint:NSMakePoint(NSMinX(previous.frame) + 22, NSMaxY(previous.frame) - 22)];
    } else {
        [window center];
    }
    EditorWindow *editor = [[EditorWindow alloc] initWithWindow:window];
    [_editors addObject:editor];
    [editor buildWithFolder:folder paths:paths];
    [window makeKeyAndOrderFront:nil];
}

- (void)newEditorWindow:(id)sender {
    [self openWindowWithFolder:nil paths:@[]];
}

// Launch Services can deliver multiple batches before the app has finished launching.
// Keep each directory together with the files from its own invocation.
- (void)application:(NSApplication *)application openURLs:(NSArray<NSURL *> *)urls {
    if (_startupRequests) {
        [_startupRequests addObject:urls];
        return;
    }
    NSMutableArray<NSString *> *paths = [NSMutableArray array];
    NSString *folder = nil;
    for (NSURL *url in urls) {
        if (!url.isFileURL) continue;
        NSString *path = url.path;
        BOOL directory = NO;
        if ([NSFileManager.defaultManager fileExistsAtPath:path isDirectory:&directory] && directory)
            folder = path;
        else if (path.length) [paths addObject:path];
    }
    EditorWindow *editor = _editors.lastObject;
    if (folder || !editor) {
        [self openWindowWithFolder:folder paths:paths];
    } else {
        for (NSString *path in paths) [editor showPath:path];
        [editor.window makeKeyAndOrderFront:nil];
    }
}

- (void)applicationDidFinishLaunching:(NSNotification *)note {
    [self menus];
    NSArray<NSArray<NSURL *> *> *requests = _startupRequests;
    _startupRequests = nil;
    for (NSArray *urls in requests) [self application:NSApp openURLs:urls];
    if (!_editors.count) [self newEditorWindow:nil];
    [NSApp activateIgnoringOtherApps:YES];
#ifdef CODIT_DEBUG
    const char *fixture = getenv("CODIT_SMOKE_TEST");
    if (fixture && [requests.firstObject.lastObject.path isEqual:@(fixture)])
        [_editors.firstObject performSelector:@selector(smokeTest) withObject:nil afterDelay:0.2];
#endif
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)sender { return YES; }
- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)sender {
    // Checking a later window can cancel quitting. Keep all editors live until close.
    for (EditorWindow *editor in _editors.reverseObjectEnumerator.allObjects) {
        if (![editor windowShouldClose:editor.window]) return NSTerminateCancel;
    }
    return NSTerminateNow;
}
@end

@implementation EditorWindow
- (BOOL)validateMenuItem:(NSMenuItem *)item {
    SEL action = item.action;
    if (action == @selector(togglePreview:)) {
        item.state = current.previewing ? NSControlStateValueOn : NSControlStateValueOff;
        return [self canPreview];
    }
    if (action == @selector(closeTabOrQuit:)) {
        item.title = current ? @"关闭标签页" : @"退出 Codit";
        return YES;
    }
    if (action == @selector(cycle:)) return current != nil;
    if (action == @selector(deleteCurrentLine:)) return [self canDeleteCurrentLine];
    if (action == @selector(save:) || action == @selector(saveAs:) ||
        action == @selector(showFind:) || action == @selector(showReplace:) ||
        action == @selector(next:) || action == @selector(previous:))
        return current.view != nil;
    return YES;
}

- (void)buildWithFolder:(NSString *)folder paths:(NSArray<NSString *> *)paths {
    tabs = [NSMutableArray array];
    NSWindow *window = self.window;
    window.releasedWhenClosed = NO;
    window.contentMinSize = NSMakeSize(850, 400);
    window.delegate = self;
    window.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    window.titlebarAppearsTransparent = YES;
    window.backgroundColor = rgb(Dark2026::panel);

    NSView *content = window.contentView;
    content.wantsLayer = YES;
    content.layer.backgroundColor = rgb(Dark2026::panel).CGColor;
    sidebar = [NSView new];
    sidebar.wantsLayer = YES;
    sidebar.layer.backgroundColor = rgb(Dark2026::panel).CGColor;
    sidebar.hidden = YES;
    [content addSubview:sidebar];
    folderName = label(@"");
    folderName.textColor = rgb(Dark2026::label);
    folderName.font = [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold];
    folderName.frame = NSMakeRect(15, 0, 190, 19);
    [sidebar addSubview:folderName];
    files = [NSScrollView new];
    files.hasVerticalScroller = YES;
    files.drawsBackground = NO;
    tree = [FileTree new];
    NSTableColumn *column = [[NSTableColumn alloc] initWithIdentifier:@"file"];
    column.width = 216;
    [tree addTableColumn:column];
    tree.outlineTableColumn = column;
    tree.headerView = nil;
    tree.rowHeight = 22;
    tree.backgroundColor = NSColor.clearColor;
    tree.dataSource = self;
    tree.delegate = self;
    tree.target = self;
    tree.action = @selector(openRow:);
    tree.indentationPerLevel = 13;
    tree.style = NSTableViewStyleFullWidth;
    files.documentView = tree;
    [sidebar addSubview:files];

    main = [NSView new];
    [content addSubview:main];
    tabScroll = [NSScrollView new];
    tabScroll.drawsBackground = NO;
    strip = [NSView new];
    tabScroll.documentView = strip;
    [main addSubview:tabScroll];
    addButton = icon(Icons::add, @"新建标签页  ⌘N", self, @selector(newTab:));
    [main addSubview:addButton];
    previewButton = icon(Icons::open_preview, @"切换 Markdown 预览  ⇧⌘V", self, @selector(togglePreview:));
    previewButton.hidden = YES;
    [main addSubview:previewButton];
    status = label(@"");
    status.alignment = NSTextAlignmentRight;
    NSView *divider = [[NSView alloc] initWithFrame:NSMakeRect(0, 25, main.bounds.size.width, 1)];
    divider.wantsLayer = YES;
    divider.layer.backgroundColor = rgb(Dark2026::border).CGColor;
    divider.autoresizingMask = NSViewWidthSizable;
    [main addSubview:divider];
    [main addSubview:status];

    crumbs = [NSView new];
    crumbs.wantsLayer = YES;
    crumbs.layer.backgroundColor = rgb(Dark2026::background).CGColor;
    crumbs.layer.masksToBounds = YES;
    crumbLine = [NSView new];
    [crumbs addSubview:crumbLine];
    [main addSubview:crumbs];
    [self buildFindBar];

    auto tool = [&](unichar symbol, NSString *title, SEL action, int x) {
        NSButton *b = icon(symbol, title, self, action);
        b.frame = NSMakeRect(x, 0, 30, 29);
        [content addSubview:b];
        return b;
    };
    tool(Icons::layout_sidebar_left, @"切换目录栏  ⌘B", @selector(toggleSidebar:), 9);
    tool(Icons::folder_opened, @"打开目录  ⇧⌘O", @selector(openFolder:), 44);
    tool(Icons::go_to_file, @"打开文件  ⌘O", @selector(openFile:), 79);
    saveButton = tool(Icons::save, @"保存  ⌘S", @selector(save:), 114);
    findButton = tool(Icons::search, @"查找  ⌘F", @selector(showFind:), 149);

    [self layout];
    if (folder.length) [self setRoot:folder];
    for (NSString *path in paths) [self showPath:path];
    if (!current && !folder.length) {
        [self newTab:nil];
        startupTab = current;
    }
}

#ifdef CODIT_DEBUG
#include "../tests/appkit.inc"
#endif
- (void)buildFindBar {
    bar = [FindBar new];
    bar.wantsLayer = YES;
    bar.layer.backgroundColor = rgb(Dark2026::widget).CGColor;
    bar.layer.cornerRadius = 8;
    bar.layer.borderColor = rgb(Dark2026::border).CGColor;
    bar.layer.borderWidth = 1;
    bar.layer.shadowColor = NSColor.blackColor.CGColor;
    bar.layer.shadowOpacity = 0.35;
    bar.layer.shadowRadius = 6;
    bar.layer.shadowOffset = CGSizeMake(0, -3);
    bar.hidden = YES;
    [main addSubview:bar];

    findRow = [[NSView alloc] initWithFrame:NSMakeRect(26, 5, 404, 25)];
    replaceRow = [[NSView alloc] initWithFrame:findRow.frame];
    replaceRow.hidden = YES;
    [bar addSubview:findRow];
    [bar addSubview:replaceRow];
    auto input = [&](NSView *row, NSString *hint, CGFloat width) {
        NSView *box = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 222, 25)];
        box.wantsLayer = YES;
        box.layer.backgroundColor = rgb(Dark2026::panel).CGColor;
        box.layer.cornerRadius = 4;
        box.layer.borderWidth = 1;
        box.layer.borderColor = rgb(Dark2026::inputBorder).CGColor;
        [row addSubview:box];
        NSTextField *field = [NSTextField textFieldWithString:@""];
        field.placeholderString = hint;
        field.accessibilityLabel = hint;
        field.font = [NSFont systemFontOfSize:13];
        field.textColor = rgb(Dark2026::label);
        field.frame = NSMakeRect(5, 3, width, 19);
        field.bordered = NO;
        field.drawsBackground = NO;
        field.focusRingType = NSFocusRingTypeNone;
        field.delegate = self;
        [box addSubview:field];
        return field;
    };
    query = input(findRow, @"查找", 147);
    replacement = input(replaceRow, @"替换", 191);
    replacement.toolTip = @"正则替换支持 $1、$2 等捕获组，$0 表示整个匹配";
    auto button = [&](NSView *row, CGFloat x, unichar glyph, NSString *hint, SEL action) {
        NSButton *b = icon(glyph, hint, self, action);
        b.frame = NSMakeRect(x, 2, 21, 21);
        b.contentTintColor = rgb(Dark2026::label);
        if (action == @selector(toggleOption:)) {
            b.wantsLayer = YES;
            b.layer.cornerRadius = 4;
            b.layer.borderColor = rgb(Dark2026::active).CGColor;
            [b setButtonType:NSButtonTypeToggle];
            b.alternateImage = b.image;
        }
        [row addSubview:b];
        return b;
    };
    disclosure = button(bar, 4, Icons::chevron_right, @"展开或收起替换", @selector(toggleReplace:));
    matchCase = button(findRow, 154, Icons::case_sensitive, @"区分大小写", @selector(toggleOption:));
    wholeWord = button(findRow, 176, Icons::whole_word, @"全字匹配", @selector(toggleOption:));
    regexMode = button(findRow, 198, Icons::regex, @"使用正则表达式", @selector(toggleOption:));
    feedback = label(@"");
    feedback.frame = NSMakeRect(226, 4, 84, 17);
    feedback.textColor = rgb(Dark2026::label);
    [findRow addSubview:feedback];
    NSButton *up = button(findRow, 310, Icons::arrow_up, @"上一个匹配  ⇧↩", @selector(previous:));
    NSButton *down = button(findRow, 334, Icons::arrow_down, @"下一个匹配  ↩", @selector(next:));
    selectionOnly = button(findRow, 358, Icons::list_selection, @"仅在选区中查找", @selector(toggleOption:));
    button(findRow, 382, Icons::close, @"关闭查找  Esc", @selector(cancelOperation:));
    preserveCase = button(replaceRow, 198, Icons::preserve_case, @"保留大小写", @selector(toggleOption:));
    NSButton *one = button(replaceRow, 224, Icons::replace, @"替换  ↩", @selector(replace:));
    NSButton *all = button(replaceRow, 248, Icons::replace_all, @"全部替换", @selector(replaceAll:));
    matchActions = @[up, down, one, all];
}

- (void)updateCrumbs {
    crumbs.hidden = !current;
    crumbLine.subviews = @[];
    if (!current) return;
    NSString *path = @(current->editor.path.c_str());
    NSString *prefix = [root.path hasSuffix:@"/"] ? root.path : [root.path stringByAppendingString:@"/"];
    NSString *display = path.length ? path.stringByAbbreviatingWithTildeInPath : current.name;
    if (prefix.length && [path hasPrefix:prefix]) display = [path substringFromIndex:prefix.length];
    NSArray<NSString *> *parts = display.pathComponents;
    CGFloat x = 0;
    auto addIcon = [&](NSImage *icon) {
        NSImageView *image = [[NSImageView alloc] initWithFrame:NSMakeRect(x, 4, 14, 14)];
        image.image = icon;
        if (icon.isTemplate) image.contentTintColor = rgb(Dark2026::muted);
        [crumbLine addSubview:image];
        x += 18;
    };
    for (NSUInteger i = 0; i < parts.count; i++) {
        if (i) addIcon(codicon(Icons::chevron_right));
        if (i + 1 == parts.count) addIcon(fileIcon(path));
        NSTextField *part = label(parts[i]);
        part.font = [NSFont systemFontOfSize:13];
        [part sizeToFit];
        [part setFrameOrigin:NSMakePoint(x, floor((22 - part.frame.size.height) / 2))];
        [crumbLine addSubview:part];
        x += part.frame.size.width + 2;
    }
    [crumbLine setFrameSize:NSMakeSize(x, 22)];
    [self positionCrumbs];
}
- (void)positionCrumbs {
    [crumbLine setFrameOrigin:NSMakePoint(MIN(15, crumbs.bounds.size.width - crumbLine.frame.size.width - 10), 0)];
}

- (BOOL)canPreview {
    return current.view && !strcmp(current->editor.language, "Markdown");
}
- (void)togglePreview:(id)sender {
    if (![self canPreview]) return;
    current.previewing = !current.previewing;
    [self updatePreview];
    [self.window makeFirstResponder:current.view.content];
}
- (void)updatePreview {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(renderPreview) object:nil];
    [preview cancel];
    [preview removeFromSuperview];
    preview = nil;
    previewButton.hidden = ![self canPreview];
    if (previewButton.hidden) current.previewing = NO;
    if (current.previewing) {
        preview = [[MarkdownPreview alloc] initWithFrame:NSMakeRect(0, 0, 400, 500)];
        [main addSubview:preview positioned:NSWindowBelow relativeTo:bar];
    }
    previewButton.contentTintColor = rgb(preview ? Dark2026::active : Dark2026::muted);
    [self layout];
    if (preview) [self renderPreview];
}
- (void)schedulePreview {
    [preview cancel];
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(renderPreview) object:nil];
    [self performSelector:@selector(renderPreview) withObject:nil afterDelay:0.20];
}
- (void)renderPreview {
    if (!preview || !current.view) return;
    // Scintilla must only be accessed on the UI thread. Take one UTF-8 snapshot.
    size_t length = current->editor.send(SCI_GETLENGTH);
    NSMutableData *data = [NSMutableData dataWithLength:length + 1];
    current->editor.send(SCI_GETTEXT, length + 1, reinterpret_cast<intptr_t>(data.mutableBytes));
    data.length = length;
    [preview render:data relativeTo:current.fileURL.URLByDeletingLastPathComponent];
}

- (void)layout {
    CGFloat w = self.window.contentView.bounds.size.width, h = self.window.contentView.bounds.size.height;
    CGFloat left = sidebar.hidden ? 0 : 220;
    for (NSView *v in self.window.contentView.subviews)
        if ([v isKindOfClass:NSButton.class]) [v setFrameOrigin:NSMakePoint(v.frame.origin.x, h - 32)];
    sidebar.frame = NSMakeRect(0, 0, 220, h - 36);
    [folderName setFrameOrigin:NSMakePoint(15, h - 64)];
    files.frame = NSMakeRect(0, 0, 219, h - 73);
    main.frame = NSMakeRect(left, 0, w - left, h);
    w -= left;
    CGFloat right = w - 37;
    CGFloat start = left ? 0 : 190;
    tabScroll.frame = NSMakeRect(start, h - 36, right - start - (previewButton.hidden ? 0 : 34), 36);
    previewButton.frame = NSMakeRect(right - 34, h - 33, 34, 29);
    addButton.frame = NSMakeRect(right, h - 33, 34, 29);
    status.frame = NSMakeRect(5, 4, w - 20, 18);
    crumbs.frame = NSMakeRect(0, h - 58, w, 22);
    [self positionCrumbs];
    CGFloat editorWidth = preview ? floor(w / 2) : w;
    current.page.frame = NSMakeRect(0, 26, editorWidth, h - 84);
    preview.frame = NSMakeRect(editorWidth + 1, 26, w - editorWidth - 1, h - 84);
    CGFloat height = replaceRow.hidden ? 35 : 63;
    bar.frame = NSMakeRect(MAX(6, editorWidth - 451), h - 62 - height, 436, height);
    [findRow setFrameOrigin:NSMakePoint(26, height - 30)];
    disclosure.frame = NSMakeRect(4, 5, 20, height - 10);
    disclosure.image = codicon(replaceRow.hidden ? Icons::chevron_right : Icons::chevron_down);
}
- (void)windowDidResize:(NSNotification *)note { [self layout]; }

- (void)setRoot:(NSString *)path {
    root = [FileNode new];
    root.path = path;
    root.directory = YES;
    [tree watchRoot:root];
    folderName.stringValue = path.lastPathComponent;
    folderName.toolTip = path;
    sidebar.hidden = NO;
    // Drop only the untouched placeholder created with a blank window.
    if (current == startupTab && [self canReplaceBlankTab]) [self remove:current];
    if (!current) [self activate:nil];
    else [self updateCrumbs];
    [self layout];
    [tree reloadData];
}
- (void)toggleSidebar:(id)sender {
    if (!root) { [self openFolder:nil]; return; }
    sidebar.hidden = !sidebar.hidden;
    [self layout];
}
- (NSInteger)outlineView:(NSOutlineView *)v numberOfChildrenOfItem:(FileNode *)item {
    return [tree itemsForNode:item ?: root].count;
}
- (id)outlineView:(NSOutlineView *)v child:(NSInteger)i ofItem:(FileNode *)item {
    return [tree itemsForNode:item ?: root][i];
}
- (BOOL)outlineView:(NSOutlineView *)v isItemExpandable:(FileNode *)item { return item.directory; }
- (NSView *)outlineView:(NSOutlineView *)v viewForTableColumn:(NSTableColumn *)column item:(FileNode *)node {
    NSString *identifier = node.directory ? @"folder" : @"file";
    NSTableCellView *cell = [v makeViewWithIdentifier:identifier owner:self];
    if (!cell) {
        cell = [[NSTableCellView alloc] initWithFrame:NSMakeRect(0, 0, 175, v.rowHeight)];
        cell.identifier = identifier;
        if (!node.directory) {
            NSImageView *image = [[NSImageView alloc] initWithFrame:NSMakeRect(0, 3, 16, 16)];
            [cell addSubview:image];
            cell.imageView = image;
        }
        CGFloat x = node.directory ? 0 : FileIconAdvance;
        NSTextField *text = label(@"");
        text.frame = NSMakeRect(x, 2, 174 - x, 19);
        text.font = [NSFont systemFontOfSize:13];
        text.textColor = rgb(Dark2026::label);
        text.autoresizingMask = NSViewWidthSizable;
        [cell addSubview:text];
        cell.textField = text;
    }
    cell.textField.stringValue = node.path.lastPathComponent;
    cell.toolTip = node.path;
    if (!node.directory) cell.imageView.image = fileIcon(node.path);
    return cell;
}
- (void)openRow:(id)sender {
    if (tree.selectedRow < 0) return;
    FileNode *node = [tree itemAtRow:tree.selectedRow];
    if (!node.directory) [self showPath:node.path];
    else if ([tree isItemExpanded:node]) [tree collapseItem:node];
    else [tree expandItem:node];
}

- (void)openFolder:(id)sender {
    NSOpenPanel *panel = NSOpenPanel.openPanel;
    panel.canChooseFiles = NO;
    panel.canChooseDirectories = YES;
    if ([panel runModal] == NSModalResponseOK) [self setRoot:panel.URL.path];
}
- (void)openFile:(id)sender {
    NSOpenPanel *panel = NSOpenPanel.openPanel;
    panel.allowsMultipleSelection = YES;
    if ([panel runModal] == NSModalResponseOK)
        for (NSURL *url in panel.URLs) [self showPath:url.path];
}

- (Tab *)existing:(NSString *)path {
    if (!path.length) return nil;
    NSString *key = path.stringByResolvingSymlinksInPath;
    for (Tab *t in tabs) {
        if (!t->editor.path.empty() &&
            [@(t->editor.path.c_str()).stringByResolvingSymlinksInPath isEqual:key]) return t;
    }
    return nil;
}
- (void)newTab:(id)sender { [self showPath:@""]; }

- (BOOL)canReplaceBlankTab {
    return tabs.count == 1 && current && current->editor.path.empty() &&
        !current->editor.modified() && !current->editor.send(SCI_CANREDO);
}

- (void)showPath:(NSString *)path {
    Tab *found = [self existing:path];
    if (found) { [self activate:found]; return; }
    Tab *t = [Tab new];
    t.view = [[EditorView alloc] initWithFrame:NSMakeRect(0, 26, 600, 400)];
    t.view.scrollView.horizontalScrollElasticity = NSScrollElasticityNone;
    t.view.scrollView.verticalScrollElasticity = NSScrollElasticityNone;
    // Pixel scrolling can put the first line number above the ruler's top edge.
    t.view.scrollView.verticalRulerView.clipsToBounds = YES;
    t->editor.view = (__bridge void *)t.view;
    switch (t->editor.file(path.UTF8String)) {
        case FileResult::Error: return;
        case FileResult::Unsupported:
            t.view = nil;
            t.placeholder = [t unsupportedPage];
            break;
        case FileResult::Text:
            t.view.delegate = self;
            break;
    }
    if (!path.length) t.untitled = [NSString stringWithFormat:@"未命名 %d", ++untitled];
    t.tile = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 158, 36)];
    t.tile.wantsLayer = YES;
    t.title = [NSButton buttonWithTitle:t.name target:self action:@selector(pick:)];
    t.title.bordered = NO;
    t.title.image = fileIcon(path);
    t.title.imagePosition = NSImageLeading;
    t.title.frame = NSMakeRect(9, 0, 118, 35);
    t.title.font = [NSFont systemFontOfSize:13];
    t.title.cell.lineBreakMode = NSLineBreakByTruncatingMiddle;
    t.close = icon(Icons::close, @"关闭标签页", self, @selector(closeTab:));
    t.close.frame = NSMakeRect(131, 5, 23, 25);
    [t.tile addSubview:t.title];
    [t.tile addSubview:t.close];
    NSView *accent = [[NSView alloc] initWithFrame:NSMakeRect(0, 34, 158, 2)];
    accent.wantsLayer = YES;
    accent.layer.backgroundColor = rgb(Dark2026::active).CGColor;
    [t.tile addSubview:accent];
    [strip addSubview:t.tile];
    if (path.length && [self canReplaceBlankTab]) [self remove:current];
    [tabs addObject:t];
    [self activate:t];
    if (!t.view) return;
    // Cocoa may shift the clip view when attaching a newly sized document.
    // Reset only here, never when reactivating an existing tab.
    t->editor.send(SCI_SETFIRSTVISIBLELINE, 0);
    [t.view.scrollView.contentView scrollToPoint:NSZeroPoint];
}

- (void)updateTitle {
    if (!current) return;
    BOOL dirty = current->editor.modified();
    self.window.title = [current.name stringByAppendingString:@" — Codit"];
    self.window.documentEdited = dirty;
    current.title.title = dirty ? [@"●  " stringByAppendingString:current.name] : current.name;
    if (dirty) {
        NSFont *font = current.title.font;
        NSFont *dot = [NSFont systemFontOfSize:font.pointSize / 2];
        NSMutableAttributedString *title = [current.title.attributedTitle mutableCopy];
        // Keep the dot vertically centered and reserve its original width.
        CGFloat gap = [@"●" sizeWithAttributes:@{NSFontAttributeName:font}].width
                    - [@"●" sizeWithAttributes:@{NSFontAttributeName:dot}].width;
        [title addAttributes:@{NSFontAttributeName:dot, NSKernAttributeName:@(gap),
                               NSBaselineOffsetAttributeName:@(font.capHeight / 4)}
                       range:NSMakeRange(0, 1)];
        current.title.attributedTitle = title;
    }
    current.title.toolTip = @(current->editor.path.c_str());
    current.title.image = fileIcon(current.title.toolTip);
    status.stringValue = current.view ? @(current->editor.status().c_str()) : @"";
}
- (void)notification:(SCNotification *)n {
    if (!current.view) return;
    bool edited = n->nmhdr.code == SCN_MODIFIED && (n->modificationType & (SC_MOD_INSERTTEXT | SC_MOD_DELETETEXT));
    if (preview && edited && !searching) [self schedulePreview];
    if (!searching && edited) {
        if (selectionOnly.state) [self clearScope];
        if (!bar.hidden) feedback.stringValue = @"";
    }
    if (n->nmhdr.code == SCN_UPDATEUI && (n->updated & (SC_UPDATE_SELECTION | SC_UPDATE_CONTENT)))
        status.stringValue = @(current->editor.status().c_str());
    if (n->nmhdr.code == SCN_SAVEPOINTLEFT || n->nmhdr.code == SCN_SAVEPOINTREACHED)
        [self updateTitle];
}
- (void)activate:(Tab *)tab {
    [current.page removeFromSuperview];
    current = tab;
    [self updatePreview];
    [self clearScope];
    [self updateCrumbs];
    saveButton.enabled = findButton.enabled = current.view != nil;
    feedback.stringValue = @"";
    bar.hidden = !findVisible || !current.view;
    if (!current) {
        [self.window makeFirstResponder:nil];
        self.window.title = @"Codit";
        self.window.documentEdited = NO;
        status.stringValue = @"";
        findVisible = NO;
        [strip setFrameSize:NSMakeSize(0, 36)];
        [tree deselectAll:nil];
        return;
    }
    [main addSubview:current.page positioned:NSWindowBelow relativeTo:bar];
    [self layout];
    if (root) {
        NSString *path = @(current->editor.path.c_str());
        NSInteger row = tree.selectedRow;
        FileNode *selected = row < 0 ? nil : [tree itemAtRow:row];
        if (![selected.path isEqual:path]) {
            [tree deselectAll:nil];
            for (NSInteger i = 0; i < tree.numberOfRows; ++i) {
                FileNode *node = [tree itemAtRow:i];
                if ([node.path isEqual:path]) {
                    [tree selectRowIndexes:[NSIndexSet indexSetWithIndex:i] byExtendingSelection:NO];
                    [tree scrollRowToVisible:i];
                    break;
                }
            }
        }
    }
    CGFloat x = 0;
    for (Tab *t in tabs) {
        [t.tile setFrameOrigin:NSMakePoint(x, 0)];
        t.tile.subviews.lastObject.hidden = t != current;
        t.tile.layer.backgroundColor = (t == current ? rgb(Dark2026::background) : NSColor.clearColor).CGColor;
        t.title.contentTintColor = t == current ? rgb(Dark2026::label) : rgb(Dark2026::muted);
        x += 159;
    }
    [strip setFrameSize:NSMakeSize(x, 36)];
    [strip scrollRectToVisible:current.tile.frame];
    [self updateTitle];
    [self.window makeFirstResponder:current.view.content];
    if (!bar.hidden) [self search:Count];
}
- (void)pick:(id)sender {
    for (Tab *t in tabs) if (t.title == sender) { [self activate:t]; return; }
}
- (BOOL)canDeleteCurrentLine {
    SCIContentView *content = current.view.content;
    return content && self.window.firstResponder == content && ![content hasMarkedText];
}
- (void)deleteCurrentLine:(id)sender {
    if (![self canDeleteCurrentLine]) return;
    Editor &editor = current->editor;
    auto line = editor.send(SCI_LINEFROMPOSITION, editor.send(SCI_GETCURRENTPOS));
    if (line > 0 && line == editor.send(SCI_GETLINECOUNT) - 1) {
        // The last line has no following newline. Remove the preceding LF or CRLF with it.
        auto start = editor.send(SCI_GETLINEENDPOSITION, line - 1);
        editor.send(SCI_DELETERANGE, start, editor.send(SCI_GETLENGTH) - start);
    } else {
        editor.send(SCI_LINEDELETE);
    }
    editor.send(SCI_SCROLLCARET);
}
- (void)cycle:(NSMenuItem *)item {
    NSInteger n = tabs.count;
    if (n < 2) return;
    [self activate:tabs[([tabs indexOfObject:current] + n + item.tag) % n]];
}
- (BOOL)writeTab:(Tab *)t saveAs:(BOOL)saveAs {
    if (!t.view) return NO;
    NSString *path = @(t->editor.path.c_str());
    if (saveAs || !path.length) {
        NSSavePanel *panel = NSSavePanel.savePanel;
        panel.nameFieldStringValue = t.name;
        if (root) panel.directoryURL = [NSURL fileURLWithPath:root.path];
        if ([panel runModal] != NSModalResponseOK) return NO;
        path = panel.URL.path;
        Tab *other = [self existing:path];
        if (other && other != t) {
            codit_error("目标文件已在其他标签页中打开");
            return NO;
        }
    }
    BOOL pathChanged = ![path isEqual:@(t->editor.path.c_str())];
    if (t->editor.file(path.UTF8String, true) != FileResult::Text) return NO;
    if (pathChanged) [self updatePreview];
    [self updateTitle];
    [self updateCrumbs];
    return YES;
}
- (void)save:(id)sender { [self writeTab:current saveAs:NO]; }
- (void)saveAs:(id)sender { [self writeTab:current saveAs:YES]; }
- (BOOL)canClose:(Tab *)t {
    if (!t->editor.modified()) return YES;
    [self activate:t];
    NSAlert *alert = [NSAlert new];
    alert.messageText = [NSString stringWithFormat:@"要保存对“%@”的更改吗？", t.name];
    [alert addButtonWithTitle:@"保存"];
    [alert addButtonWithTitle:@"取消"];
    [alert addButtonWithTitle:@"不保存"];
    switch ([alert runModal]) {
        case NSAlertFirstButtonReturn: return [self writeTab:t saveAs:NO];
        case NSAlertThirdButtonReturn: return YES;
        default: return NO;
    }
}
- (void)remove:(Tab *)t {
    t.view.delegate = nil;
    [t.page removeFromSuperview];
    [t.tile removeFromSuperview];
    [tabs removeObject:t];
    if (current == t) current = nil;
}
- (void)closeTabOrQuit:(id)sender {
    if (current) [self closeTab:sender];
    else [NSApp terminate:sender];
}
- (void)closeTab:(id)sender {
    if (!current) return;
    Tab *target = current;
    for (Tab *t in tabs) if (t.close == sender) target = t;
    if (![self canClose:target]) return;
    NSUInteger idx = [tabs indexOfObject:target];
    [self remove:target];
    Tab *next = idx < tabs.count ? tabs[idx] : tabs.lastObject;
    [self activate:current ?: next];
}
- (void)windowDidBecomeMain:(NSNotification *)note {
    // The most recently used editor also handles file-only requests while inactive.
    App *app = (App *)NSApp.delegate;
    if (app.editors.lastObject != self) {
        NSUInteger index = [app.editors indexOfObjectIdenticalTo:self];
        if (index == NSNotFound) return;
        [app.editors addObject:self];
        [app.editors removeObjectAtIndex:index];
    }
}
- (BOOL)windowShouldClose:(NSWindow *)sender {
    for (Tab *t in tabs) {
        if (t->editor.modified()) [sender makeKeyAndOrderFront:nil];
        if (![self canClose:t]) return NO;
    }
    return YES;
}
- (void)windowWillClose:(NSNotification *)note {
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    [preview cancel];
    [tree stopWatching];
    for (Tab *t in tabs) t.view.delegate = nil;
    App *app = (App *)NSApp.delegate;
    [app.editors removeObject:self];
}

- (void)showFind:(id)sender {
    if (!current.view) return;
    if (bar.hidden) replaceRow.hidden = YES;
    if (!selectionOnly.state) {
        std::string selected = current->editor.selection();
        if (!selected.empty()) query.stringValue = @(selected.c_str());
    }
    findVisible = YES;
    bar.hidden = NO;
    [self layout];
    [query selectText:nil];
    [self search:Count];
}
- (void)showReplace:(id)sender {
    if (!current.view) return;
    [self showFind:sender];
    replaceRow.hidden = NO;
    [self layout];
}
- (void)toggleReplace:(id)sender {
    replaceRow.hidden = !replaceRow.hidden;
    if (replaceRow.hidden && replacement.currentEditor) [query selectText:nil];
    [self layout];
}
- (void)cancelOperation:(id)sender {
    findVisible = NO;
    bar.hidden = YES;
    [self clearScope];
    [self.window makeFirstResponder:current.view.content];
}
- (void)styleOption:(NSButton *)option {
    option.layer.borderWidth = option.state ? 1 : 0;
    option.layer.backgroundColor = option.state
        ? [rgb(Dark2026::active) colorWithAlphaComponent:0.25].CGColor : nullptr;
    option.contentTintColor = option.state ? NSColor.whiteColor : rgb(Dark2026::label);
}
- (void)clearScope {
    selectionOnly.state = NSControlStateValueOff;
    [self styleOption:selectionOnly];
}
- (void)toggleOption:(NSButton *)option {
    if (!current.view) return;
    if (option == selectionOnly && option.state) {
        size_t start = current->editor.send(SCI_GETSELECTIONSTART);
        size_t end = current->editor.send(SCI_GETSELECTIONEND);
        if (start == end) {
            [self clearScope];
            feedback.stringValue = @"请先选择文本";
            return;
        }
        searchRange = NSMakeRange(start, end - start);
    }
    [self styleOption:option];
    if (option != preserveCase) [self search:Preview];
}
- (void)controlTextDidBeginEditing:(NSNotification *)note {
    NSTextField *field = note.object;
    field.superview.layer.borderColor = rgb(Dark2026::active).CGColor;
}
- (void)controlTextDidEndEditing:(NSNotification *)note {
    NSTextField *field = note.object;
    field.superview.layer.borderColor = rgb(Dark2026::inputBorder).CGColor;
}
- (void)controlTextDidChange:(NSNotification *)note {
    if (note.object == query) {
        [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(preview) object:nil];
        if ([(NSTextView *)query.currentEditor hasMarkedText]) return;
        [self performSelector:@selector(preview) withObject:nil afterDelay:0.10];
    }
}
- (void)preview {
    if (!bar.hidden) [self search:Preview];
}
- (BOOL)control:(NSControl *)control textView:(NSTextView *)view doCommandBySelector:(SEL)selector {
    if (selector == @selector(cancelOperation:)) { [self cancelOperation:nil]; return YES; }
    if (selector == @selector(insertNewline:) || selector == @selector(insertNewlineIgnoringFieldEditor:)) {
        if (control == replacement) [self replace:nil];
        else if (NSApp.currentEvent.modifierFlags & NSEventModifierFlagShift) [self previous:nil];
        else [self next:nil];
        return YES;
    }
    if (selector == @selector(insertTab:) && control == query && !replaceRow.hidden) {
        [replacement selectText:nil];
        return YES;
    }
    return NO;
}
- (void)search:(SearchAction)action {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(preview) object:nil];
    if (!current.view) return;
    if (bar.hidden && !query.stringValue.length) { [self showFind:nil]; return; }
    Editor &editor = current->editor;
    size_t length = editor.send(SCI_GETLENGTH);
    NSRange range = selectionOnly.state ? searchRange : NSMakeRange(0, length);
    SearchOptions options = {matchCase.state == NSControlStateValueOn, wholeWord.state == NSControlStateValueOn,
        regexMode.state == NSControlStateValueOn, preserveCase.state == NSControlStateValueOn};
    searching = YES;
    SearchResult result = codit_search(editor.view, action, query.stringValue.UTF8String,
        replacement.stringValue.UTF8String, options, range.location, NSMaxRange(range));
    searching = NO;
    if (preview && result.replaced) [self schedulePreview];
    if (selectionOnly.state && result.replaced)
        searchRange.length = searchRange.length + editor.send(SCI_GETLENGTH) - length;
    feedback.textColor = rgb(result.total < 0 ? Dark2026::invalid : Dark2026::label);
    for (NSButton *button in matchActions) button.enabled = query.stringValue.length && result.total >= 0;
    if (!query.stringValue.length) feedback.stringValue = @"无结果";
    else if (result.total < 0) feedback.stringValue = @"正则表达式无效";
    else if (result.replaced) feedback.stringValue = [NSString stringWithFormat:@"已替换 %zu 处", result.replaced];
    else if (!result.total) feedback.stringValue = @"未找到匹配项";
    else if (!result.index) feedback.stringValue = [NSString stringWithFormat:@"共 %zd 处", result.total];
    else feedback.stringValue = [NSString stringWithFormat:@"%zu / %zd", result.index, result.total];
    feedback.toolTip = feedback.stringValue;
    status.stringValue = @(editor.status().c_str());
    if (bar.hidden && result.total <= 0) NSBeep();
}
- (void)next:(id)sender { [self search:Next]; }
- (void)previous:(id)sender { [self search:Previous]; }
- (void)replace:(id)sender { [self search:Replace]; }
- (void)replaceAll:(id)sender { [self search:ReplaceAll]; }
@end

int codit_run(const char *folder, const char *const *files, size_t count) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
        // cargo run launches an unbundled executable without an Info.plist.
        NSString *project = NSProcessInfo.processInfo.environment[@"CARGO_MANIFEST_DIR"];
        if (project && !NSBundle.mainBundle.bundleIdentifier) {
            NSString *path = [project stringByAppendingPathComponent:@"assets/Codit.icns"];
            NSImage *icon = [[NSImage alloc] initWithContentsOfFile:path];
            if (icon) NSApp.applicationIconImage = icon;
        }
        __attribute__((objc_precise_lifetime)) App *app = [App new];
        NSMutableArray *urls = [NSMutableArray array];
        if (*folder) [urls addObject:[NSURL fileURLWithPath:@(folder) isDirectory:YES]];
        for (size_t i = 0; i < count; ++i)
            [urls addObject:[NSURL fileURLWithPath:@(files[i]) isDirectory:NO]];
        if (urls.count) [app.startupRequests addObject:urls];
        NSApp.delegate = app;
        [NSApp run];
        NSApp.delegate = nil;
    }
    return 0;
}
