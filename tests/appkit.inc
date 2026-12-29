- (void)smokeTest {
    NSWindow *window = self.window;
    #define CHECK(condition) if (!(condition)) { fprintf(stderr, "Failed: %s\n", #condition); exit(1); }
    CHECK(tree.numberOfRows == 4 && tabs.count == 1);
    CHECK([current.name isEqual:@"main.rs"]);
    CHECK(current.view.scrollView.horizontalScrollElasticity == NSScrollElasticityNone);
    CHECK(current.view.scrollView.verticalScrollElasticity == NSScrollElasticityNone);
    CHECK(current->editor.send(SCI_GETFIRSTVISIBLELINE) == 0);
    CHECK(current->editor.send(SCI_STYLEGETSIZE, STYLE_DEFAULT) == 18);
    CHECK(current->editor.send(SCI_GETFONTQUALITY) == SC_EFF_QUALITY_LCD_OPTIMIZED);
    CHECK(current->editor.send(SCI_TEXTHEIGHT) == 27);
    CHECK(tree.rowHeight == 22 && current.title.font.pointSize == 13);
    CHECK(query.font.pointSize == 13 && status.font.pointSize == 12);
    CHECK(current->editor.send(SCI_GETSTYLEAT, 0) == 6); // SCE_RUST_WORD
    CHECK(current->editor.send(SCI_STYLEGETBACK, STYLE_DEFAULT) == 0x141312);
    CHECK(current->editor.send(SCI_STYLEGETFORE, 6) == 0x727bff);
    CHECK(codicon(Icons::save) != nil && codicon(Icons::save) == codicon(Icons::save));
    NSImage *rustIcon = fileIcon(@"main.rs");
    CHECK(rustIcon && !rustIcon.isTemplate && rustIcon.representations.count == 2);
    CHECK(fileIcon(@"/src/lib.RS") == rustIcon && current.title.image == rustIcon);
    CHECK([(NSImageView *)crumbLine.subviews.firstObject image] == rustIcon);
    CHECK([(NSTableCellView *)[tree viewAtColumn:0 row:0 makeIfNecessary:YES] imageView].image == rustIcon);
    CHECK(fileSymbol(@"edit.cpp").code == fileSymbol(@"view.mm").code);
    CHECK(fileSymbol(@"edit.cpp").color == 0x519aba && fileSymbol(@"view.mm").color == 0xcbcb41);
    CHECK(fileIcon(@"edit.cpp") != fileIcon(@"view.mm"));
    CHECK(fileSymbol(@"edit.h").color == 0xa074c4);
    CHECK(fileIcon(@"README.md") != fileIcon(@"other.md"));
    CHECK(fileIcon(@"spec.test.ts") != fileIcon(@"spec.ts"));
    CHECK(fileIcon(@".zshrc") == fileIcon(@"test.sh"));
    CHECK(fileIcon(@"Dockerfile.dev") == fileIcon(@"Dockerfile"));
    CHECK(fileIcon(@"unknown.codit_test") == fileIcon(@"") && fileIcon(@"") != nil);
    // Small trackpad deltas must survive adjustment, crossing a line boundary,
    // and the scrollbar update triggered when a newly visible line is wider.
    {
        NSClipView *clip = current.view.scrollView.contentView;
        SCIContentView *content = current.view.content;
        Editor &editor = current->editor;
        CHECK(editor.send(SCI_GETLAYOUTCACHE) == SC_CACHE_PAGE);
        NSInteger height = editor.send(SCI_TEXTHEIGHT);
        NSInteger pos = editor.send(SCI_POSITIONFROMLINE, 2);
        NSRange range = [current.view.string rangeOfString:@"// test"];
        NSRect before = [content firstRectForCharacterRange:range actualRange:nullptr];
        CGEventRef wheel = CGEventCreateScrollWheelEvent(nullptr, kCGScrollEventUnitPixel, 1, -3);
        NSEvent *event = [NSEvent eventWithCGEvent:wheel];
        CFRelease(wheel);
        CHECK(event.hasPreciseScrollingDeltas);
        NSInteger dy = 0;
        while (dy <= height) {
            [current.view.scrollView scrollWheel:event];
            [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
            dy += 3;
            CHECK(clip.bounds.origin.y == dy);
            CHECK(editor.send(SCI_GETFIRSTVISIBLELINE) == dy / height);
            CHECK(editor.send(SCI_POINTYFROMPOSITION, 0, pos) == 2 * height - dy);
        }
        NSInteger x = editor.send(SCI_POINTXFROMPOSITION, 0, pos);
        NSInteger y = editor.send(SCI_POINTYFROMPOSITION, 0, pos);
        CHECK(editor.send(SCI_POSITIONFROMPOINT, x, y) == pos);
        CHECK(editor.send(SCI_POSITIONFROMPOINT, x, y - 1) == editor.send(SCI_POSITIONFROMLINE, 1));
        NSRect after = [content firstRectForCharacterRange:range actualRange:nullptr];
        CHECK(after.origin.y - before.origin.y == dy);
        NSInteger width = editor.send(SCI_GETSCROLLWIDTH);
        editor.send(SCI_SETSCROLLWIDTH, width + (NSInteger)clip.bounds.size.width + 250);
        CHECK(clip.bounds.origin.y == dy);
        editor.send(SCI_SETXOFFSET, 100);
        CHECK(clip.bounds.origin.x == 100 && clip.bounds.origin.y == dy);
        editor.send(SCI_SETXOFFSET, 0);
        CHECK(clip.bounds.origin.x == 0 && clip.bounds.origin.y == dy);
        editor.send(SCI_SETSCROLLWIDTH, width);
        // A nearly hidden line must not paint its number over the breadcrumbs.
        CGFloat bottom = NSHeight(content.bounds) - NSHeight(clip.bounds);
        [clip scrollToPoint:NSMakePoint(0, bottom - 3)];
        CHECK(clip.bounds.origin.y == bottom - 3);
        CHECK(current.view.scrollView.verticalRulerView.clipsToBounds);
        [clip scrollToPoint:NSMakePoint(0, bottom)];
        [clip scrollToPoint:NSZeroPoint];
        CHECK(editor.send(SCI_GETFIRSTVISIBLELINE) == 0);
    }
    // Inspect the same Scintilla styles used to draw the native editor.
    ScintillaView *scratch = [[ScintillaView alloc] initWithFrame:NSMakeRect(0, 0, 640, 480)];
    Editor probe;
    probe.view = (__bridge void *)scratch;
    std::string sample;
    auto load = [&](const char *language, const std::string &text) {
        probe.language = language;
        sample = text;
        probe.send(SCI_SETTEXT, 0, reinterpret_cast<intptr_t>(sample.c_str()));
        probe.highlight();
    };
    auto matches = [&](const char *token, int rgb) {
        size_t pos = sample.find(token);
        if (pos == sample.npos) return false;
        auto style = probe.send(SCI_GETSTYLEAT, pos);
        int value = probe.send(SCI_STYLEGETFORE, style);
        return value == ((rgb & 255) << 16 | (rgb & 0xff00) | (rgb >> 16));
    };
    load("Rust", R"rust(#[derive(Debug)]
struct Record<'a> { path: &'a str }
fn read(path: &Record) { path.open(); } // skip()
let raw = r#"ignore.call()"#;
let cstr = c"native";
)rust");
    CHECK(matches("derive", Dark2026::tag) && matches("Record", Dark2026::variable));
    CHECK(matches("'a", Dark2026::tag) && matches("path:", Dark2026::literal));
    CHECK(matches("read", Dark2026::function) && matches("open", Dark2026::function));
    CHECK(matches("skip", Dark2026::comment) && matches("ignore", Dark2026::string));
    CHECK(matches("native", Dark2026::string));
    load("Rust", "fn convert<T>(value: T) -> Output { value.into() }");
    CHECK(matches("convert", Dark2026::function) && matches("Output", Dark2026::variable));
    load("Rust", std::string(90, '\n') + "fn later() {}");
    CHECK(probe.send(SCI_GETENDSTYLED) < probe.send(SCI_GETLENGTH));
    probe.send(SCI_COLOURISE, probe.send(SCI_GETENDSTYLED), -1);
    CHECK(matches("later", Dark2026::function));
    load("Rust", "let x = item.value();");
    CHECK(matches("value", Dark2026::function));
    probe.send(SCI_DELETERANGE, sample.find('('), 2);
    probe.send(SCI_COLOURISE, 0, -1);
    CHECK(matches("value", Dark2026::literal));
    load("Rust", "fn f() {\n    let s = \"}\"; // }\n    call([1]);\n}");
    probe.send(SCI_COLOURISE, probe.send(SCI_POSITIONFROMLINE, 2), -1);
    CHECK(matches("([", Dark2026::bracket2) && matches("[1", Dark2026::bracket3));
    probe.send(SCI_DELETERANGE, sample.find('{'), 1);
    sample.erase(sample.find('{'), 1);
    probe.send(SCI_COLOURISE, probe.send(SCI_GETENDSTYLED), -1);
    CHECK(matches("([", Dark2026::bracket1) && matches("[1", Dark2026::bracket2));
    load("Python", "class Person:\n    def show(self):\n        return f'hello {self.name.upper()}'\n");
    CHECK(matches("Person", Dark2026::variable) && matches("show", Dark2026::function));
    CHECK(matches("hello", Dark2026::string) && matches("name", Dark2026::literal));
    CHECK(matches("upper", Dark2026::function));
    load("TypeScript", "interface User { title: string }\nconst msg = `hello ${user.title.trim()}`;");
    CHECK(matches("interface", Dark2026::keyword) && matches("hello", Dark2026::string));
    CHECK(matches("title.trim", Dark2026::literal) && matches("trim", Dark2026::function));
    load("JavaScript", "const entry = data.get('key');");
    CHECK(matches("get", Dark2026::function) && matches("key", Dark2026::string));
    load("Go", "func main() { fmt.Println(`plain.call()`) }");
    CHECK(matches("main", Dark2026::function) && matches("Println", Dark2026::function));
    CHECK(matches("plain", Dark2026::string));
    load("Java", "class Main { boolean enabled = true; }");
    CHECK(matches("Main", Dark2026::variable) && matches("true", Dark2026::literal));
    load(codit_language("/home/user/.zshrc"), "# setup\nexport EDITOR=codit\necho $EDITOR\n");
    CHECK(matches("setup", Dark2026::comment) && matches("export", Dark2026::keyword));
    CHECK(matches("$EDITOR", Dark2026::variable));
    load(codit_language("lib/main.dart"), R"dart(/// Greeting
class Greeter {
    @override
    String toString() => 'hello $name ${count + 1}';
    final pattern = r'$raw';
}
)dart");
    CHECK(matches("Greeting", Dark2026::comment) && matches("class", Dark2026::keyword));
    CHECK(matches("Greeter", Dark2026::variable) && matches("override", Dark2026::tag));
    CHECK(matches("String", Dark2026::variable) && matches("toString", Dark2026::function));
    CHECK(matches("hello", Dark2026::string) && matches("name", Dark2026::variable));
    CHECK(matches("1", Dark2026::number) && matches("$raw", Dark2026::string));
    load("Dart", "final text = '${format(\n  value\n)}';\n");
    CHECK(matches("format", Dark2026::function));
    probe.send(SCI_COLOURISE, sample.find("  value"), -1);
    CHECK(matches("format", Dark2026::function));
    load("C/C++", "constexpr size_t size = 1; // TODO: check()\n");
    CHECK(matches("constexpr", Dark2026::keyword) && matches("size_t", Dark2026::keyword));
    CHECK(matches("check", Dark2026::comment));
    load("Objective-C", R"objc(#include <algorithm>
#import <Cocoa/Cocoa.h>
static NSColor *rgb(int c) {
    // }
    if (c) return [NSColor colorWithRed:((c >> 16) & 255)];
})objc");
    CHECK(matches("#include", Dark2026::control) && matches("<algorithm>", Dark2026::string));
    CHECK(matches("<Cocoa/Cocoa.h>", Dark2026::string));
    CHECK(matches("static", Dark2026::storage) && matches("NSColor", Dark2026::type));
    CHECK(matches("rgb", Dark2026::function) && matches("c) {", Dark2026::variable));
    CHECK(matches("return", Dark2026::control) && matches("16", Dark2026::number));
    CHECK(matches("{", Dark2026::bracket1) && matches("[NSColor", Dark2026::bracket2));
    CHECK(matches("((c", Dark2026::bracket3) && matches("(c >>", Dark2026::bracket1));
    CHECK(matches(")]", Dark2026::bracket3));
    load("SQL", "SELECT COUNT(*) FROM `users` WHERE active = TRUE;");
    CHECK(matches("COUNT", Dark2026::function) && matches("TRUE", Dark2026::literal));
    load("HTML", "<script>const greeting = 'hi';</script>");
    CHECK(matches("const", Dark2026::keyword) && matches("hi", Dark2026::string));
    load("JSON", R"json({"key":"a\nb"})json");
    CHECK(matches("key", Dark2026::tag) && matches("\\n", Dark2026::literal));
    load("纯文本", "read(path)");
    CHECK(probe.send(SCI_GETSTYLEAT, 0) == 0);
    Tab *first = current;
    CHECK(!crumbs.hidden && crumbLine.subviews.count == 2);
    CHECK([[(NSTextField *)crumbLine.subviews.lastObject stringValue] isEqual:first.name]);
    NSRect frame = first.view.frame;
    [self showFind:nil];
    CHECK(!bar.hidden && replaceRow.hidden && NSContainsRect(first.view.frame, bar.frame));
    CHECK([main.subviews indexOfObject:bar] > [main.subviews indexOfObject:first.page]);
    [disclosure performClick:nil];
    CHECK(!replaceRow.hidden && NSEqualRects(frame, first.view.frame));
    [self cancelOperation:nil];
    CHECK(bar.hidden && NSEqualRects(frame, first.view.frame));
    [self showReplace:nil];
    CHECK(!bar.hidden && !replaceRow.hidden);
    query.stringValue = @"[";
    [regexMode performClick:nil];
    CHECK(regexMode.state && [feedback.stringValue isEqual:@"正则表达式无效"]);
    [self replaceAll:nil];
    CHECK(!first->editor.modified());
    query.stringValue = @"(你)(好)";
    [self preview];
    CHECK([feedback.stringValue isEqual:@"1 / 2"]);
    replacement.stringValue = @"$2$1!";
    [self replace:nil];
    CHECK([first.view.string containsString:@"好你!你好"]);
    CHECK(first->editor.selection() == "你好");
    first->editor.send(SCI_UNDO);
    [self replaceAll:nil];
    CHECK([first.view.string containsString:@"好你!好你!"]);
    first->editor.send(SCI_UNDO);
    query.stringValue = @"^";
    replacement.stringValue = @"→";
    [self replaceAll:nil];
    CHECK([first.view.string hasPrefix:@"→fn foo"]);
    CHECK([first.view.string containsString:@"\n→// test\n→// test"]);
    first->editor.send(SCI_UNDO);
    CHECK(!first->editor.modified());
    query.stringValue = @"你好";
    [regexMode performClick:nil];
    [selectionOnly performClick:nil];
    CHECK(selectionOnly.state && [feedback.stringValue isEqual:@"1 / 1"]);
    replacement.stringValue = @"A";
    [self replaceAll:nil];
    CHECK([first.view.string containsString:@"A你好"] && searchRange.length == 1);
    [self replaceAll:nil];
    CHECK([first.view.string containsString:@"A你好"]);
    first->editor.send(SCI_UNDO);
    CHECK(!first->editor.modified() && !selectionOnly.state);
    first->editor.send(SCI_GOTOPOS, 0);
    query.stringValue = @"你好";
    [self next:nil];
    CHECK(first->editor.selection() == "你好");
    [self previous:nil];
    CHECK(first->editor.selection() == "你好");
    replacement.stringValue = @"你好!";
    [self replaceAll:nil];
    CHECK([feedback.stringValue isEqual:@"已替换 2 处"]);
    CHECK(first->editor.modified());
    CHECK([first.title.title hasPrefix:@"●"]);
    NSFont *dotFont = [first.title.attributedTitle attribute:NSFontAttributeName atIndex:0 effectiveRange:nullptr];
    CHECK(dotFont.pointSize == first.title.font.pointSize / 2);
    CHECK([first.view.string containsString:@"你好!你好!"]);
    first->editor.send(SCI_SETFIRSTVISIBLELINE, 25);
    auto clickRow = [&](NSInteger row) {
        NSPoint point = [tree convertPoint:NSMakePoint(65, NSMidY([tree rectOfRow:row])) toView:nil];
        NSEvent *event = [NSEvent mouseEventWithType:NSEventTypeLeftMouseDown location:point modifierFlags:0
            timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:window.windowNumber
            context:nil eventNumber:1 clickCount:1 pressure:1];
        [window sendEvent:event];
    };
    clickRow(2);
    Tab *unsupported = current;
    CHECK(tabs.count == 2 && current.placeholder.superview == main && !current.view);
    CHECK([current.fileURL.lastPathComponent isEqual:@"z-图片.bin"]);
    CHECK(!saveButton.enabled && !findButton.enabled && bar.hidden && !window.documentEdited);
    CHECK(![self writeTab:current saveAs:NO] && ![self writeTab:current saveAs:YES]);
    [self showFind:nil];
    [self replaceAll:nil];
    clickRow(2);
    CHECK(tabs.count == 2 && current == unsupported && bar.hidden);
    [self activate:first];
    CHECK(first->editor.modified() && !bar.hidden && saveButton.enabled && findButton.enabled);
    [unsupported.close performClick:nil];
    CHECK(tabs.count == 1 && current == first && !unsupported.page.superview);
    clickRow(1);
    CHECK(tabs.count == 2 && !current->editor.modified());
    CHECK(current.view.scrollView.horizontalScrollElasticity == NSScrollElasticityNone);
    CHECK(current.view.scrollView.verticalScrollElasticity == NSScrollElasticityNone);
    CHECK(current->editor.send(SCI_GETSTYLEAT, 0) != 0);
    [self showPath:first.fileURL.path];
    CHECK(tabs.count == 2 && current == first && current->editor.modified());
    CHECK(first->editor.send(SCI_GETFIRSTVISIBLELINE) == 25);
    first->editor.send(SCI_UNDO);
    CHECK(!first->editor.modified() && [first.view.string containsString:@"你好你好"]);
    replacement.stringValue = @"";
    [self replaceAll:nil];
    CHECK(![first.view.string containsString:@"你好"]);
    first->editor.send(SCI_UNDO);
    query.stringValue = @"FOO";
    matchCase.state = NSControlStateValueOn;
    [self next:nil];
    CHECK([feedback.stringValue isEqual:@"未找到匹配项"]);
    matchCase.state = NSControlStateValueOff;
    [self next:nil];
    CHECK(first->editor.selection() == "foo");
    replacement.stringValue = @"bar";
    [self replace:nil];
    CHECK([first.view.string containsString:@"fn bar"]);
    [self save:nil];
    CHECK(!first->editor.modified());
    CHECK([first.title.title isEqual:first.name]);
    [self closeTab:nil];
    CHECK(tabs.count == 1 && current != first);
    [self showFind:nil];
    [current.close performClick:nil];
    CHECK(!current && !tabs.count && !strip.subviews.count && crumbs.hidden);
    CHECK(window.visible && [window.title isEqual:@"Codit"] && !window.documentEdited);
    CHECK(bar.hidden && !status.stringValue.length && !saveButton.enabled && !findButton.enabled);
    CHECK(tree.numberOfRows == 4 && tree.selectedRow == -1);
    [self closeTab:nil];
    [self cycle:nil];
    [self save:nil];
    [self showFind:nil];
    [self next:nil];
    CHECK(!tabs.count && bar.hidden);
    [addButton performClick:nil];
    CHECK(tabs.count == 1 && current->editor.path.empty() && saveButton.enabled && findButton.enabled);
    {
        Editor &editor = current->editor;
        auto backspace = [&](NSEventModifierFlags flags) {
            return [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint
                modifierFlags:flags timestamp:NSProcessInfo.processInfo.systemUptime
                windowNumber:window.windowNumber context:nil characters:@"\x7f"
                charactersIgnoringModifiers:@"\x7f" isARepeat:NO keyCode:51];
        };
        auto deleteLine = [&](NSInteger pos, NSString *expected, bool direct = false) {
            NSString *before = current.view.string;
            editor.send(SCI_GOTOPOS, pos);
            NSEvent *event = backspace(NSEventModifierFlagCommand);
            if (direct) [current.view.content keyDown:event];
            else [NSApp sendEvent:event];
            CHECK([current.view.string isEqual:expected]);
            editor.send(SCI_UNDO);
            CHECK([current.view.string isEqual:before]);
        };
        editor.send(SCI_SETTEXT, 0, reinterpret_cast<intptr_t>("one\r\ntwo words\r\nlast"));
        deleteLine(1, @"two words\r\nlast");
        deleteLine(7, @"one\r\nlast");
        deleteLine(18, @"one\r\ntwo words");
        // A physical Command-Backspace can reach Scintilla without invoking the menu.
        deleteLine(14, @"one\r\nlast", true);
        deleteLine(18, @"one\r\ntwo words", true);
        editor.send(SCI_GOTOPOS, 14);
        [current.view.content keyDown:backspace(NSEventModifierFlagOption)];
        CHECK([current.view.string isEqual:@"one\r\ntwo \r\nlast"]);
        editor.send(SCI_SETTEXT, 0, reinterpret_cast<intptr_t>("one\n"));
        deleteLine(4, @"one");
        editor.send(SCI_SETTEXT, 0, reinterpret_cast<intptr_t>("single"));
        deleteLine(3, @"");
        [self showFind:nil];
        CHECK(query.currentEditor && ![self canDeleteCurrentLine]);
        [NSApp sendEvent:backspace(NSEventModifierFlagCommand)];
        CHECK([current.view.string isEqual:@"single"]);
        [self cancelOperation:nil];
        editor.send(SCI_SETSAVEPOINT);
    }
    [current.close performClick:nil];
    CHECK(!current && !tabs.count);
    clickRow(2);
    CHECK(tabs.count == 1 && !current.view && current.placeholder);
    [self closeTab:nil];
    CHECK(!current && !tabs.count);
    clickRow(1);
    CHECK(tabs.count == 1 && [current.name isEqual:@"test.toml"]);
    CHECK(previewButton.hidden && !preview);
    Tab *toml = current;
    clickRow(3);
    CHECK(!previewButton.hidden && !preview && !current->editor.modified());
    Tab *md = current;
    [previewButton performClick:nil];
    CHECK(preview && NSMaxX(current.page.frame) < NSMinX(preview.frame));
    auto waitForPreview = [&](NSString *needle) {
        NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:3];
        while (deadline.timeIntervalSinceNow > 0) {
            NSTextView *text = preview.documentView;
            if ([text.string containsString:needle]) return true;
            [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
        }
        return false;
    };
    CHECK(waitForPreview(@"Hello world"));
    NSTextView *rendered = preview.documentView;
    CHECK(!rendered.editable && [rendered.string hasPrefix:@"示例"]);
    CHECK([rendered.string containsString:@"☑  完成"]);
    CHECK(!current->editor.modified());
    current->editor.send(SCI_APPENDTEXT, 9, reinterpret_cast<intptr_t>("**draft**"));
    CHECK(waitForPreview(@"draft") && ![rendered.string containsString:@"**draft**"]);
    CHECK(current->editor.modified());
    [self activate:toml];
    CHECK(previewButton.hidden && !preview);
    [self activate:md];
    CHECK(preview && waitForPreview(@"draft"));
    current->editor.send(SCI_UNDO);
    CHECK(!current->editor.modified());
    [self togglePreview:nil];
    CHECK(!preview && NSEqualRects(current.page.frame, frame));
    // Use real filesystem events. No explicit reload between operations.
    auto waitForTree = [&](auto ready) {
        NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:5];
        while (deadline.timeIntervalSinceNow > 0) {
            if (ready()) return true;
            [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
        }
        return false;
    };
    NSFileManager *fs = NSFileManager.defaultManager;
    NSString *folder = [root.path stringByAppendingPathComponent:@"目录"];
    FileNode *selected = [tree itemAtRow:3];
    [tree selectRowIndexes:[NSIndexSet indexSetWithIndex:3] byExtendingSelection:NO];
    CHECK([fs createDirectoryAtPath:folder withIntermediateDirectories:NO attributes:nil error:nil]);
    CHECK(waitForTree([&] { return tree.numberOfRows == 5; }));
    CHECK(tree.selectedRow == 4 && [tree itemAtRow:4] == selected);
    FileNode *directory = [tree itemAtRow:0];
    CHECK([directory.path isEqual:folder]);
    NSTableCellView *folderRow = [tree viewAtColumn:0 row:0 makeIfNecessary:YES];
    NSTableCellView *fileRow = [tree viewAtColumn:0 row:1 makeIfNecessary:YES];
    CHECK(!folderRow.imageView && fileRow.imageView.image);
    CHECK(NSMinX([folderRow.textField convertRect:folderRow.textField.bounds toView:tree]) ==
          NSMinX([fileRow.textField convertRect:fileRow.textField.bounds toView:tree]));
    [tree expandItem:directory];
    NSString *newFile = [folder stringByAppendingPathComponent:@"newFile.txt"];
    NSString *renamed = [folder stringByAppendingPathComponent:@"renamed.txt"];
    CHECK([fs createFileAtPath:newFile contents:nil attributes:nil]);
    CHECK(waitForTree([&] { return tree.numberOfRows == 6; }));
    CHECK([fs moveItemAtPath:newFile toPath:renamed error:nil]);
    CHECK(waitForTree([&] { return [[(FileNode *)[tree itemAtRow:1] path] isEqual:renamed]; }));
    CHECK([fs removeItemAtPath:renamed error:nil]);
    CHECK(waitForTree([&] { return tree.numberOfRows == 5; }));
    for (int i = 0; i < 120; ++i) {
        NSString *name = [NSString stringWithFormat:@"item%d", i];
        CHECK([fs createFileAtPath:[folder stringByAppendingPathComponent:name] contents:nil attributes:nil]);
    }
    CHECK(waitForTree([&] { return tree.numberOfRows == 125; }));
    [tree scrollPoint:NSMakePoint(0, NSMinY([tree rectOfRow:15]) + 5)];
    auto topItem = [&] { return [tree itemAtRow:[tree rowAtPoint:tree.visibleRect.origin]]; };
    FileNode *anchor = topItem();
    CHECK(anchor == [tree itemAtRow:15]);
    NSString *other = [root.path stringByAppendingPathComponent:@"aaa"];
    CHECK([fs createDirectoryAtPath:other withIntermediateDirectories:NO attributes:nil error:nil]);
    CHECK(waitForTree([&] { return tree.numberOfRows == 126; }));
    CHECK([tree isItemExpanded:directory] && topItem() == anchor);
    CHECK(tree.selectedRow == 125 && [tree itemAtRow:125] == selected);
    CHECK(current == md && !current->editor.modified() && tabs.count == 2);
    [tree collapseItem:directory];
    CHECK([fs createFileAtPath:newFile contents:nil attributes:nil]);
    CHECK(waitForTree([&] { return [tree itemsForNode:directory].count == 121; }));
    CHECK(![tree isItemExpanded:directory]);
    [tree expandItem:directory];
    CHECK(tree.numberOfRows == 127);
    CHECK([fs removeItemAtPath:folder error:nil]);
    CHECK(waitForTree([&] { return tree.numberOfRows == 5; }));
    CHECK(tree.selectedRow == 4 && [tree itemAtRow:4] == selected);

    // External moves update only the tree. An edited tab keeps its own path and buffer.
    current->editor.send(SCI_APPENDTEXT, 5, reinterpret_cast<intptr_t>("draft"));
    NSString *moved = [other stringByAppendingPathComponent:@"moved.md"];
    CHECK([fs moveItemAtPath:selected.path toPath:moved error:nil]);
    CHECK(waitForTree([&] { return tree.numberOfRows == 4; }));
    CHECK(tree.selectedRow == -1 && current == md && current->editor.modified());
    CHECK([current.view.string hasSuffix:@"draft"] && [current.fileURL.path isEqual:selected.path]);
    current->editor.send(SCI_UNDO);
    [self setRoot:other];
    CHECK(tree.numberOfRows == 1);
    CHECK([fs moveItemAtPath:moved toPath:selected.path error:nil]);
    CHECK(waitForTree([&] { return tree.numberOfRows == 0; }));
    CHECK(current == md && !current->editor.modified());

    // A directory creates a separate project, including all files in its batch.
    App *app = (App *)NSApp.delegate;
    CHECK(app.editors.count == 1);
    current->editor.send(SCI_APPENDTEXT, 5, reinterpret_cast<intptr_t>("draft"));
    NSURL *projectURL = current.fileURL.URLByDeletingLastPathComponent;
    NSURL *tomlURL = [projectURL URLByAppendingPathComponent:@"test.toml"];
    [app application:NSApp openURLs:@[projectURL, tomlURL]];
    EditorWindow *second = app.editors.lastObject;
    CHECK(app.editors.count == 2 && second != self && second.window.visible && window.visible);
    CHECK([second->root.path isEqual:projectURL.path] && second->tree.numberOfRows == 5);
    CHECK(second->tabs.count == 1 && [second->current.name isEqual:@"test.toml"]);
    CHECK([root.path isEqual:other] && current == md && current->editor.modified());
    [app application:NSApp openURLs:@[current.fileURL]];
    CHECK(app.editors.count == 2 && second->tabs.count == 2 && second->current != md);
    CHECK([second->current.name isEqual:md.name] && !second->current->editor.modified());
    CHECK([NSApp sendAction:@selector(showFind:) to:nil from:nil]);
    CHECK(!second->bar.hidden && bar.hidden);
    [window makeKeyAndOrderFront:nil];
    CHECK(waitForTree([&] { return app.editors.lastObject == self; }));
    [app application:NSApp openURLs:@[tomlURL]];
    CHECK(current == toml && tabs.count == 2 && md->editor.modified());
    [second.window performClose:nil];
    CHECK(app.editors.count == 1 && app.editors.firstObject == self && window.visible);
    [self activate:md];
    CHECK([current.view.string hasSuffix:@"draft"]);
    current->editor.send(SCI_UNDO);
    CHECK(!current->editor.modified());
    CHECK([fs createFileAtPath:moved contents:nil attributes:nil]);
    CHECK(waitForTree([&] { return tree.numberOfRows == 1; }));
    NSMenu *fileMenu = [NSApp.mainMenu itemWithTitle:@"文件"].submenu;
    NSInteger newWindowIndex = [fileMenu indexOfItemWithTitle:@"新建窗口"];
    CHECK(fileMenu && newWindowIndex >= 0);
    [fileMenu performActionForItemAtIndex:newWindowIndex];
    EditorWindow *blank = app.editors.lastObject;
    CHECK(app.editors.count == 2 && blank != self && blank->tabs.count == 1);
    CHECK(!blank->root && blank->current->editor.path.empty() && !blank->current->editor.modified());
    [blank setRoot:projectURL.path];
    CHECK(blank->tabs.count == 0 && !blank->current && blank->tree.numberOfRows == 5);
    CHECK(!blank->saveButton.enabled && !blank->findButton.enabled && blank->crumbs.hidden);
    auto shortcut = [&](NSString *key, unsigned short code) {
        NSEventModifierFlags flags = NSEventModifierFlagCommand;
        if ([key isEqual:key.uppercaseString]) flags |= NSEventModifierFlagShift;
        NSEvent *event = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint
            modifierFlags:flags
            timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:app.editors.lastObject.window.windowNumber
            context:nil characters:key charactersIgnoringModifiers:key isARepeat:NO keyCode:code];
        return [NSApp.mainMenu performKeyEquivalent:event];
    };
    CHECK(shortcut(@"W", 13) && app.editors.count == 1);
    CHECK(shortcut(@"N", 45) && app.editors.count == 2);
    EditorWindow *draftWindow = app.editors.lastObject;
    Tab *draft = draftWindow->current;
    draft->editor.send(SCI_APPENDTEXT, 5, reinterpret_cast<intptr_t>("draft"));
    [draftWindow setRoot:projectURL.path];
    CHECK(draftWindow->current == draft && draft->editor.modified());
    draft->editor.send(SCI_UNDO);
    [draftWindow setRoot:other];
    CHECK(draftWindow->current == draft && draft->editor.send(SCI_CANREDO));
    [draftWindow.window performClose:nil];
    CHECK(app.editors.count == 1 && current == md);
    [app application:NSApp openURLs:@[projectURL]];
    EditorWindow *folderWindow = app.editors.lastObject;
    CHECK(app.editors.count == 2 && folderWindow != self && folderWindow->tree.numberOfRows == 5);
    CHECK(!folderWindow->current && !folderWindow->tabs.count && !folderWindow->strip.subviews.count);
    CHECK(folderWindow->crumbs.hidden && folderWindow->previewButton.hidden && folderWindow->bar.hidden);
    CHECK(!folderWindow->status.stringValue.length && !folderWindow->saveButton.enabled);
    [app application:NSApp openURLs:@[tomlURL, current.fileURL]];
    CHECK(folderWindow->tabs.count == 2);
    CHECK(shortcut(@"w", 13) && folderWindow->tabs.count == 1);
    CHECK(shortcut(@"w", 13) && !folderWindow->tabs.count);
    CHECK(app.editors.count == 2 && folderWindow.window.visible);
    // With the active window empty the next Cmd-W must terminate the whole app.
    CHECK(shortcut(@"w", 13));
    CHECK(false); // Successful termination never returns.
    #undef CHECK
}
