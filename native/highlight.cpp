#include "editor.h"
#include "identifier_lexer.h"
#include "dark2026.h"
#include <initializer_list>

// Register just the linked Lexilla modules, without loading a separate DLL.
using Lexilla::LexerModule;
extern const LexerModule lmRust, lmPython, lmCPP, lmDart, lmJSON, lmTOML, lmYAML, lmProps,
    lmBash, lmHTML, lmXML, lmCss, lmSQL, lmMarkdown;

static constexpr int colour(int rgb) {
    return ((rgb & 255) << 16) | (rgb & 0xff00) | (rgb >> 16);
}

void Editor::highlight() {
    using namespace Dark2026;
    send(SCI_SETCODEPAGE, SC_CP_UTF8);
    send(SCI_SETTABWIDTH, 4);
    send(SCI_SETUSETABS, false);
    // Reuse visible line layouts across scroll frames without caching the whole file.
    send(SCI_SETLAYOUTCACHE, SC_CACHE_PAGE);
    send(SCI_SETSCROLLWIDTH, 1);
    send(SCI_SETSCROLLWIDTHTRACKING, true);
    send(SCI_SETMARGINWIDTHN, 1, 0);
    send(SCI_SETMARGINLEFT, 0, 22);
#ifdef _WIN32
    const char *font = "Consolas";
    send(SCI_STYLESETSIZE, STYLE_DEFAULT, 12);
#else
    const char *font = "Menlo";
    // Scintilla's Cocoa backend enables font smoothing for this mode.
    send(SCI_SETFONTQUALITY, SC_EFF_QUALITY_LCD_OPTIMIZED);
    send(SCI_STYLESETSIZE, STYLE_DEFAULT, 18);
#endif
    send(SCI_STYLESETFONT, STYLE_DEFAULT, reinterpret_cast<intptr_t>(font));
    send(SCI_STYLESETBACK, STYLE_DEFAULT, colour(background));
    send(SCI_STYLESETFORE, STYLE_DEFAULT, colour(foreground));
    send(SCI_STYLECLEARALL);
    send(SCI_STYLESETFORE, STYLE_LINENUMBER, colour(lineNumber));
    send(SCI_STYLESETBACK, STYLE_LINENUMBER, colour(background));
    send(SCI_SETMARGINWIDTHN, 0, 5 + send(SCI_TEXTWIDTH, STYLE_LINENUMBER,
        reinterpret_cast<intptr_t>(send(SCI_GETLINECOUNT) >= 10000 ? "_999999_" : "_9999_")));
    send(SCI_SETSELECTIONLAYER, SC_LAYER_UNDER_TEXT);
    send(SCI_SETELEMENTCOLOUR, SC_ELEMENT_SELECTION_BACK, colour(Dark2026::selection) | 0xdd000000u);
    send(SCI_SETELEMENTCOLOUR, SC_ELEMENT_SELECTION_INACTIVE_BACK, colour(Dark2026::selection) | 0x60000000u);
    send(SCI_SETCARETFORE, colour(foreground));
    send(SCI_SETCARETWIDTH, 2);
    send(SCI_SETCARETLINEVISIBLE, true);
    send(SCI_SETCARETLINEBACK, colour(currentLine));
    // Menlo 18 measures 21 points on Cocoa. Match the 27-point VS Code line.
    send(SCI_SETEXTRAASCENT, 3);
    send(SCI_SETEXTRADESCENT, 3);
    send(SCI_STYLESETFORE, STYLE_INDENTGUIDE, colour(indentGuide));
    send(SCI_SETINDENTATIONGUIDES, SC_IV_REAL);

    auto style = [&](int rgb, std::initializer_list<int> ids) {
        for (int id : ids) send(SCI_STYLESETFORE, id, colour(rgb));
    };
    auto words = [&](int index, const char *list) {
        send(SCI_SETKEYWORDS, index, reinterpret_cast<intptr_t>(list));
    };
    auto property = [&](const char *key, const char *value = "1") {
        send(SCI_SETPROPERTY, reinterpret_cast<uintptr_t>(key), reinterpret_cast<intptr_t>(value));
    };
    const std::string_view lang(language);
    const bool native = lang == "C/C++" || lang == "Objective-C";
    auto lexer = [&](const LexerModule &module, const char *keywords = "") {
        bool refine = &module == &lmRust || &module == &lmCPP ||
                      &module == &lmPython || &module == &lmDart || &module == &lmJSON;
        auto *instance = refine ? new IdentifierLexer(module, native) : module.Create();
        send(SCI_SETILEXER, 0, reinterpret_cast<intptr_t>(instance));
        if (*keywords) words(0, keywords);
        if (refine) {
            style(function, {IdentifierLexer::Call});
            style(native ? type : variable, {IdentifierLexer::Type});
            style(control, {IdentifierLexer::Control});
            style(variable, {IdentifierLexer::Parameter});
            style(bracket1, {IdentifierLexer::Bracket1});
            style(bracket2, {IdentifierLexer::Bracket2});
            style(bracket3, {IdentifierLexer::Bracket3});
            style(literal, {IdentifierLexer::Field, IdentifierLexer::Constant});
            style(tag, {IdentifierLexer::Attribute});
        }
    };
    const char *javascript =
        "as async await break case catch class const continue debugger default delete do else export extends "
        "finally for from function if import in instanceof let new of return static super switch this "
        "throw try typeof var void while with yield";
    const char *jsTypes =
        "Array ArrayBuffer BigInt Boolean Date Error Function Map Math Number Object Promise Proxy RegExp Set "
        "String Symbol URL WeakMap WeakSet JSON Intl";
    if (lang == "Rust") {
        lexer(lmRust,
            "as async await break const continue crate dyn else enum extern fn for if impl in let loop match "
            "mod move mut pub ref return self static struct super trait type unsafe use where while yield "
            "abstract become box do final gen macro override priv try typeof unsized virtual");
        words(1, "true false Some None Ok Err");
        words(2, "bool char f32 f64 i8 i16 i32 i64 i128 isize str u8 u16 u32 u64 u128 usize");
        words(3, "Self Box String Vec Option Result");
        style(keyword, {SCE_RUST_WORD});
        style(number, {SCE_RUST_NUMBER});
        style(literal, {SCE_RUST_WORD2, SCE_RUST_WORD3});
        style(variable, {SCE_RUST_WORD4});
        style(function, {SCE_RUST_MACRO});
        style(tag, {SCE_RUST_LIFETIME});
        style(identifier, {SCE_RUST_IDENTIFIER});
        style(invalid, {SCE_RUST_LEXERROR});
        style(comment, {SCE_RUST_COMMENTBLOCK, SCE_RUST_COMMENTLINE, SCE_RUST_COMMENTBLOCKDOC, SCE_RUST_COMMENTLINEDOC});
        style(string, {SCE_RUST_STRING, SCE_RUST_STRINGR, SCE_RUST_CHARACTER, SCE_RUST_BYTESTRING,
            SCE_RUST_BYTESTRINGR, SCE_RUST_BYTECHARACTER, SCE_RUST_CSTRING, SCE_RUST_CSTRINGR});
    } else if (lang == "Python") {
        lexer(lmPython,
            "and as assert async await break class continue def del elif else except finally for from global "
            "if import in is lambda nonlocal not or pass raise return try while with yield match case");
        words(1, "False None True NotImplemented Ellipsis self cls bool bytes bytearray complex dict float "
                 "frozenset int list memoryview object range set slice str tuple type");
        property("lexer.python.keywords2.no.sub.identifiers");
        property("lexer.python.identifier.attributes");
        property("lexer.python.decorator.attributes");
        style(comment, {SCE_P_COMMENTLINE, SCE_P_COMMENTBLOCK});
        style(keyword, {SCE_P_WORD});
        style(tag, {SCE_P_DECORATOR});
        style(variable, {SCE_P_CLASSNAME});
        style(function, {SCE_P_DEFNAME});
        style(identifier, {SCE_P_IDENTIFIER});
        style(number, {SCE_P_NUMBER});
        style(literal, {SCE_P_WORD2, SCE_P_ATTRIBUTE});
        style(invalid, {SCE_P_STRINGEOL});
        style(string, {SCE_P_STRING, SCE_P_CHARACTER, SCE_P_TRIPLE, SCE_P_TRIPLEDOUBLE, SCE_P_FSTRING,
            SCE_P_FCHARACTER, SCE_P_FTRIPLE, SCE_P_FTRIPLEDOUBLE});
    } else if (lang == "Dart") {
        lexer(lmDart,
            "abstract as assert async await base break case catch class const continue covariant default "
            "deferred do else enum export extends extension external factory final finally for get hide if "
            "implements import in interface is late library mixin new of on operator part required rethrow "
            "return sealed set show static super switch sync this throw try typedef var void when while with yield");
        words(1, "true false null");
        words(3, "bool double dynamic int num BigInt DateTime Duration Function Future FutureOr Iterable "
                 "List Map Never Null Object Record RegExp Set Stream String StringBuffer Symbol Type Uri");
        style(keyword, {SCE_DART_KW_PRIMARY});
        style(number, {SCE_DART_NUMBER});
        style(literal, {SCE_DART_KW_SECONDARY, SCE_DART_ESCAPECHAR,
            SCE_DART_SYMBOL_IDENTIFIER, SCE_DART_SYMBOL_OPERATOR});
        style(variable, {SCE_DART_KW_TYPE, SCE_DART_IDENTIFIER_STRING, SCE_DART_OPERATOR_STRING});
        style(tag, {SCE_DART_METADATA, SCE_DART_KEY});
        style(identifier, {SCE_DART_IDENTIFIER});
        style(comment, {SCE_DART_COMMENTLINE, SCE_DART_COMMENTLINEDOC, SCE_DART_COMMENTBLOCK,
            SCE_DART_COMMENTBLOCKDOC});
        style(string, {SCE_DART_STRING_SQ, SCE_DART_STRING_DQ, SCE_DART_TRIPLE_STRING_SQ,
            SCE_DART_TRIPLE_STRING_DQ, SCE_DART_RAWSTRING_SQ, SCE_DART_RAWSTRING_DQ,
            SCE_DART_TRIPLE_RAWSTRING_SQ, SCE_DART_TRIPLE_RAWSTRING_DQ});
        style(invalid, {SCE_DART_STRINGEOL});
    } else if (lang == "JSON") {
        lexer(lmJSON, "true false null");
        property("lexer.json.allow.comments");
        property("lexer.json.escape.sequence");
        style(number, {SCE_JSON_NUMBER});
        style(literal, {SCE_JSON_KEYWORD, SCE_JSON_ESCAPESEQUENCE});
        style(invalid, {SCE_JSON_ERROR, SCE_JSON_STRINGEOL});
        style(tag, {SCE_JSON_PROPERTYNAME, SCE_JSON_LDKEYWORD});
        style(string, {SCE_JSON_STRING, SCE_JSON_URI, SCE_JSON_COMPACTIRI});
        style(comment, {SCE_JSON_LINECOMMENT, SCE_JSON_BLOCKCOMMENT});
    } else if (lang == "TOML") {
        lexer(lmTOML, "true false inf nan");
        style(variable, {SCE_TOML_TABLE});
        style(literal, {SCE_TOML_KEYWORD, SCE_TOML_NUMBER, SCE_TOML_DATETIME, SCE_TOML_ESCAPECHAR});
        style(tag, {SCE_TOML_KEY, SCE_TOML_IDENTIFIER});
        style(string, {SCE_TOML_STRING_SQ, SCE_TOML_STRING_DQ, SCE_TOML_TRIPLE_STRING_SQ, SCE_TOML_TRIPLE_STRING_DQ});
        style(comment, {SCE_TOML_COMMENT});
        style(invalid, {SCE_TOML_ERROR});
    } else if (lang == "YAML") {
        lexer(lmYAML, "true false yes no on off null True False Null TRUE FALSE NULL");
        style(comment, {SCE_YAML_COMMENT});
        style(tag, {SCE_YAML_IDENTIFIER});
        style(literal, {SCE_YAML_KEYWORD, SCE_YAML_NUMBER});
        style(keyword, {SCE_YAML_DOCUMENT});
        style(variable, {SCE_YAML_REFERENCE});
        style(string, {SCE_YAML_TEXT});
        style(invalid, {SCE_YAML_ERROR});
    } else if (lang == "INI") {
        lexer(lmProps);
        style(variable, {SCE_PROPS_SECTION});
        style(tag, {SCE_PROPS_KEY});
        style(literal, {SCE_PROPS_DEFVAL});
        style(comment, {SCE_PROPS_COMMENT});
    } else if (lang == "Shell") {
        lexer(lmBash, "if then else elif fi for while in do done case esac function select until time "
            "break continue declare export local readonly return exit set shift source trap unset echo cd "
            "eval exec printf read test true false typeset");
        style(keyword, {SCE_SH_WORD});
        style(string, {SCE_SH_STRING, SCE_SH_CHARACTER, SCE_SH_HERE_Q});
        style(comment, {SCE_SH_COMMENTLINE});
        style(variable, {SCE_SH_PARAM, SCE_SH_SCALAR});
        style(literal, {SCE_SH_NUMBER, SCE_SH_HERE_DELIM});
        style(function, {SCE_SH_BACKTICKS});
        style(invalid, {SCE_SH_ERROR});
    } else if (lang == "HTML" || lang == "XML") {
        lexer(lang == "HTML" ? lmHTML : lmXML);
        words(1, javascript);
        style(tag, {SCE_H_TAG, SCE_H_TAGUNKNOWN, SCE_H_TAGEND, SCE_H_XMLSTART, SCE_H_XMLEND});
        style(literal, {SCE_H_ATTRIBUTE, SCE_H_ATTRIBUTEUNKNOWN, SCE_H_NUMBER, SCE_H_ENTITY, SCE_HJ_NUMBER});
        style(comment, {SCE_H_COMMENT, SCE_H_SGML_COMMENT, SCE_HJ_COMMENT, SCE_HJ_COMMENTLINE, SCE_HJ_COMMENTDOC});
        style(string, {SCE_H_SINGLESTRING, SCE_H_DOUBLESTRING, SCE_H_VALUE, SCE_H_CDATA,
            SCE_HJ_DOUBLESTRING, SCE_HJ_SINGLESTRING, SCE_HJ_TEMPLATELITERAL, SCE_HJ_REGEX});
        style(keyword, {SCE_H_SGML_COMMAND, SCE_HJ_KEYWORD});
        style(identifier, {SCE_HJ_WORD});
    } else if (lang == "CSS") {
        lexer(lmCss);
        style(tag, {SCE_CSS_TAG});
        style(variable, {SCE_CSS_CLASS, SCE_CSS_ID, SCE_CSS_ATTRIBUTE, SCE_CSS_VARIABLE});
        style(function, {SCE_CSS_PSEUDOCLASS, SCE_CSS_UNKNOWN_PSEUDOCLASS, SCE_CSS_PSEUDOELEMENT,
            SCE_CSS_EXTENDED_PSEUDOCLASS, SCE_CSS_EXTENDED_PSEUDOELEMENT});
        style(keyword, {SCE_CSS_IMPORTANT, SCE_CSS_DIRECTIVE, SCE_CSS_GROUP_RULE});
        style(literal, {SCE_CSS_IDENTIFIER, SCE_CSS_UNKNOWN_IDENTIFIER, SCE_CSS_IDENTIFIER2,
            SCE_CSS_IDENTIFIER3, SCE_CSS_EXTENDED_IDENTIFIER});
        style(string, {SCE_CSS_VALUE, SCE_CSS_DOUBLESTRING, SCE_CSS_SINGLESTRING});
        style(comment, {SCE_CSS_COMMENT});
    } else if (lang == "Markdown") {
        lexer(lmMarkdown);
        for (int i = SCE_MARKDOWN_HEADER1; i <= SCE_MARKDOWN_HEADER6; ++i) {
            style(literal, {i});
            send(SCI_STYLESETBOLD, i, true);
        }
        style(identifier, {SCE_MARKDOWN_STRONG1, SCE_MARKDOWN_STRONG2, SCE_MARKDOWN_EM1, SCE_MARKDOWN_EM2});
        for (int id : {SCE_MARKDOWN_STRONG1, SCE_MARKDOWN_STRONG2}) send(SCI_STYLESETBOLD, id, true);
        for (int id : {SCE_MARKDOWN_EM1, SCE_MARKDOWN_EM2}) send(SCI_STYLESETITALIC, id, true);
        style(keyword, {SCE_MARKDOWN_ULIST_ITEM, SCE_MARKDOWN_OLIST_ITEM, SCE_MARKDOWN_HRULE});
        style(comment, {SCE_MARKDOWN_STRIKEOUT});
        style(tag, {SCE_MARKDOWN_BLOCKQUOTE});
        style(string, {SCE_MARKDOWN_LINK});
        style(literal, {SCE_MARKDOWN_CODE, SCE_MARKDOWN_CODE2, SCE_MARKDOWN_CODEBK});
    } else if (lang == "SQL") {
        lexer(lmSQL, "select from where order by group having limit offset as and or not in is like ilike "
            "join left right inner outer cross full natural on using insert into values update set delete "
            "create table drop alter distinct asc desc union all except intersect case when then else end "
            "with recursive over partition window rows range between exists returning default primary key "
            "foreign references unique constraint check index view database schema begin commit rollback "
            "transaction explain analyze grant revoke cascade if add column truncate replace conflict do");
        words(1, "int integer bigint smallint double precision real float decimal numeric boolean text varchar "
                 "char date datetime timestamp time uuid json jsonb blob serial");
        words(4, "count sum avg min max coalesce nullif now current_timestamp current_date lower upper length "
                 "cast concat trim round abs substr substring extract row_number rank dense_rank lag lead");
        words(5, "null true false");
        property("lexer.sql.backticks.identifier");
        style(comment, {SCE_SQL_COMMENT, SCE_SQL_COMMENTLINE, SCE_SQL_COMMENTDOC,
            SCE_SQL_COMMENTLINEDOC, SCE_SQL_SQLPLUS_COMMENT});
        style(keyword, {SCE_SQL_WORD});
        style(variable, {SCE_SQL_WORD2});
        style(function, {SCE_SQL_USER1});
        style(literal, {SCE_SQL_NUMBER, SCE_SQL_USER2, SCE_SQL_QUOTEDIDENTIFIER});
        style(identifier, {SCE_SQL_IDENTIFIER});
        style(string, {SCE_SQL_STRING, SCE_SQL_CHARACTER, SCE_SQL_QOPERATOR});
    } else if (lang == "纯文本") {
        send(SCI_SETILEXER);
    } else {
        if (lang == "Go") {
            lexer(lmCPP, "break default func interface select case defer go map struct chan else goto "
                "package switch const fallthrough if range type continue for import return var");
            words(1, "true false nil iota");
            words(3, "any bool byte comparable complex64 complex128 error float32 float64 int int8 int16 "
                     "int32 int64 rune string uint uint8 uint16 uint32 uint64 uintptr");
            property("lexer.cpp.backquoted.strings", "1");
        } else if (lang == "JavaScript" || lang == "TypeScript") {
            const char *ts = " abstract any asserts boolean constructor declare enum implements infer interface "
                "is keyof module namespace never number object override private protected public readonly "
                "require satisfies string symbol type unknown bigint unique out";
            const std::string keywords = std::string(javascript) + (lang == "TypeScript" ? ts : "");
            lexer(lmCPP, keywords.c_str());
            words(1, "true false null undefined NaN Infinity");
            words(3, jsTypes);
            property("lexer.cpp.backquoted.strings", "2");
        } else if (lang == "Java") {
            lexer(lmCPP, "abstract assert break case catch class const continue default do else enum extends "
                "final finally for goto if implements import instanceof interface native new package private "
                "protected public return static strictfp super switch synchronized this throw throws transient "
                "try volatile while record sealed permits var yield");
            words(1, "true false null");
            words(3, "boolean byte char double float int long short void String Object");
            property("lexer.cpp.triplequoted.strings");
        } else {
            const std::string cpp = "alignas alignof and asm auto break case catch class concept const consteval constexpr "
                "constinit const_cast continue co_await co_return co_yield decltype default delete do dynamic_cast "
                "else enum explicit export final for friend goto if inline mutable namespace new noexcept "
                "operator or override private protected public register reinterpret_cast requires return sizeof "
                "static_assert static_cast struct switch template this thread_local throw try typedef typeid "
                "typename union using virtual volatile while";
            const bool objc = lang == "Objective-C";
            const char *objcWords = " interface implementation end property protocol synthesize selector "
                                    "import autoreleasepool self super";
            lexer(lmCPP, objc ? (cpp + objcWords).c_str() : cpp.c_str());
            words(1, objc ? "static extern true false nullptr NULL nil YES NO" :
                            "static extern true false nullptr NULL");
            words(3, "bool char char8_t char16_t char32_t double float int long short signed unsigned void wchar_t "
                     "size_t intptr_t uintptr_t int8_t int16_t int32_t int64_t uint8_t uint16_t uint32_t uint64_t "
                     "string string_view vector map set array optional unique_ptr shared_ptr weak_ptr id BOOL");
            property("styling.within.preprocessor");
        }
        words(2, "brief param return returns throws see since deprecated example type typedef template");
        words(5, "TODO FIXME NOTE BUG HACK XXX");
        property("lexer.cpp.track.preprocessor", "0");
        property("lexer.cpp.update.preprocessor", "0");
        property("lexer.cpp.escape.sequence");
        style(comment, {SCE_C_COMMENT, SCE_C_COMMENTLINE, SCE_C_COMMENTDOC, SCE_C_COMMENTLINEDOC,
            SCE_C_PREPROCESSORCOMMENT, SCE_C_PREPROCESSORCOMMENTDOC, SCE_C_COMMENTDOCKEYWORDERROR});
        style(tag, {SCE_C_COMMENTDOCKEYWORD});
        style(variable, {SCE_C_GLOBALCLASS, SCE_C_TASKMARKER});
        style(number, {SCE_C_NUMBER});
        style(literal, {SCE_C_WORD2, SCE_C_ESCAPESEQUENCE, SCE_C_USERLITERAL});
        style(keyword, {SCE_C_WORD, SCE_C_PREPROCESSOR});
        style(identifier, {SCE_C_IDENTIFIER});
        if (native) {
            style(control, {SCE_C_PREPROCESSOR});
            style(storage, {SCE_C_WORD2});
            style(keyword, {SCE_C_GLOBALCLASS});
            style(punctuation, {SCE_C_OPERATOR});
        }
        style(string, {SCE_C_STRING, SCE_C_CHARACTER, SCE_C_STRINGRAW, SCE_C_VERBATIM,
            SCE_C_TRIPLEVERBATIM, SCE_C_REGEX});
        style(invalid, {SCE_C_STRINGEOL});
    }
    // Let Scintilla request further lines as needed, including after edits.
    send(SCI_SETIDLESTYLING, SC_IDLESTYLING_TOVISIBLE);
    send(SCI_CLEARDOCUMENTSTYLE);
    send(SCI_COLOURISE, 0, send(SCI_POSITIONFROMLINE, 80));
}
