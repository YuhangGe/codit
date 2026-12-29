#pragma once
#include "ILexer.h"
#include "LexerModule.h"
#include "DefaultLexer.h"
#include "SciLexer.h"
#include <algorithm>
#include <string>
#include <string_view>
#include <vector>

// Lexilla owns token boundaries and multiline state. Refine bare names
// and brackets on the same lines Scintilla has asked it to style.
class IdentifierLexer final : public Lexilla::DefaultLexer {
    Scintilla::ILexer5 *base;
    int language;
    bool nativeCpp;
    // Lexilla owns the document's line state. Keep nesting separately so
    // incremental requests can resume without re-reading earlier text.
    std::vector<unsigned> lineDepth{0};

    char classify(std::string_view text, size_t start, size_t end, char original, std::string_view styles) const {
        const auto word = text.substr(start, end - start);
        if (nativeCpp && original == SCE_C_WORD) {
            if (word == "if" || word == "else" || word == "return" || word == "while" ||
                word == "for" || word == "do" || word == "switch" || word == "case" ||
                word == "default" || word == "break" || word == "continue" || word == "goto" ||
                word == "try" || word == "throw" || word == "catch") return Control;
            return original;
        }
        size_t left = start, right = end;
        while (left && (text[left - 1] == ' ' || text[left - 1] == '\t')) --left;
        while (right < text.size() && (text[right] == ' ' || text[right] == '\t')) ++right;
        const auto before = text.substr(0, left);
        const auto after = text.substr(right);
        const char prev = before.empty() ? 0 : before.back();
        const char next = after.empty() ? 0 : after.front();
        const bool upper = word.front() >= 'A' && word.front() <= 'Z';
        const bool member = prev == '.' ||
            (language == SCLEX_CPP && prev == '>' && left >= 2 && text[left - 2] == '-');

        if (language == SCLEX_RUST) {
            if (left >= 2 && before.substr(left - 2) == "#[") return Attribute;
            if (left >= 3 && before.substr(left - 3) == "#![") return Attribute;
            if (next == '<' && left >= 2 && before.substr(left - 2) == "fn") return Call;
        }
        if (prev == '@') return Attribute;
        if (next == '(' || (language == SCLEX_RUST && after.substr(0, 3) == "::<"))
            return Call;
        if (member) return Field;
        if (nativeCpp) {
            if (upper && word.ends_with("Ref")) return original;
            // Parameter declarations such as (bool enabled, size_t *length).
            if (next == ',' || next == ')') {
                while (left && (text[left - 1] == '*' || text[left - 1] == '&' ||
                                text[left - 1] == ' ' || text[left - 1] == '\t')) --left;
                if (left && (styles[left - 1] == SCE_C_GLOBALCLASS || styles[left - 1] == Type))
                    return Parameter;
            }
        }
        if (language == SCLEX_RUST && next == ':' && after.substr(0, 2) != "::") return Field;
        if (upper) {
            if (word.size() > 1 && word.find_first_of("abcdefghijklmnopqrstuvwxyz") == word.npos)
                return Constant;
            return Type;
        }
        return original;
    }

    void refine(Scintilla::IDocument *doc, Sci_Position start, Sci_Position end) {
        const int name = language == SCLEX_RUST ? SCE_RUST_IDENTIFIER :
                         language == SCLEX_DART ? SCE_DART_IDENTIFIER :
                         language == SCLEX_PYTHON ? SCE_P_IDENTIFIER :
                         language == SCLEX_JSON ? -1 : SCE_C_IDENTIFIER;
        const int op = language == SCLEX_RUST ? SCE_RUST_OPERATOR :
                       language == SCLEX_DART ? SCE_DART_OPERATOR :
                       language == SCLEX_PYTHON ? SCE_P_OPERATOR :
                       language == SCLEX_JSON ? SCE_JSON_OPERATOR : SCE_C_OPERATOR;
        size_t line = doc->LineFromPosition(start);
        lineDepth.resize(doc->LineFromPosition(end) + 1);
        unsigned depth = lineDepth[line];
        // Bound temporary storage even on a long jump or a minified file.
        constexpr Sci_Position chunk = 64 * 1024;
        std::string text, styles;
        while (start < end) {
            Sci_Position stop = end;
            if (end - start > chunk)
                stop = doc->LineStart(doc->LineFromPosition(start + chunk));
            if (stop <= start) {
                start = doc->LineStart(++line);
                if (line < lineDepth.size()) lineDepth[line] = depth;
                continue;
            }
            const size_t size = stop - start;
            text.resize(size);
            styles.resize(size);
            doc->GetCharRange(text.data(), start, size);
            for (size_t i = 0; i < size; ++i) styles[i] = doc->StyleAt(start + i);
            bool changed = false;
            for (size_t i = 0; i < size;) {
                char style = styles[i];
                const char ch = text[i];
                if (ch == '\n' || (ch == '\r' && (i + 1 == size || text[i + 1] != '\n'))) {
                    if (++line < lineDepth.size()) lineDepth[line] = depth;
                }
                // LexCPP recognises angle-bracket paths for #include only.
                if (nativeCpp && style == SCE_C_PREPROCESSOR && ch == '#' && text.compare(i, 7, "#import") == 0) {
                    const auto path = text.find_first_not_of(" \t", i + 7);
                    if (path != text.npos && text[path] == '<') {
                        const auto close = text.find_first_of(">\r\n", path + 1);
                        if (close != text.npos && text[close] == '>') {
                            std::fill(styles.begin() + path, styles.begin() + close + 1, SCE_C_STRING);
                            i = close + 1;
                            changed = true;
                            continue;
                        }
                    }
                }
                if (style == op || (language == SCLEX_DART && style == SCE_DART_OPERATOR_STRING)) {
                    if (ch == '(' || ch == '{' || ch == '[') {
                        styles[i] = Bracket1 + depth++ % 3;
                        changed = true;
                    } else if (depth && (ch == ')' || ch == '}' || ch == ']')) {
                        styles[i] = Bracket1 + --depth % 3;
                        changed = true;
                    }
                    ++i;
                    continue;
                }
                if (style != name && !(language == SCLEX_PYTHON && style == SCE_P_ATTRIBUTE) &&
                    !(nativeCpp && style == SCE_C_WORD)) {
                    ++i;
                    continue;
                }
                size_t first = i++;
                while (i < size && styles[i] == style) ++i;
                char refined = classify(text, first, i, style, styles);
                if (refined != style) {
                    std::fill(styles.begin() + first, styles.begin() + i, refined);
                    changed = true;
                }
            }
            if (changed) {
                doc->StartStyling(start);
                doc->SetStyles(size, styles.data());
            }
            start = stop;
        }
        doc->StartStyling(end);
    }

public:
    // Keep clear of the lexer styles (0..27) and Scintilla's predefined styles (32..39).
    enum : char { Call = 40, Type, Field, Constant, Attribute, Control, Parameter, Bracket1, Bracket2, Bracket3 };

    IdentifierLexer(const Lexilla::LexerModule &module, bool native)
        : DefaultLexer(module.languageName, module.GetLanguage()),
          base(module.Create()), language(module.GetLanguage()), nativeCpp(native) {}
    ~IdentifierLexer() override { base->Release(); }
    Sci_Position SCI_METHOD WordListSet(int index, const char *words) override {
        return base->WordListSet(index, words);
    }
    Sci_Position SCI_METHOD PropertySet(const char *key, const char *value) override {
        return base->PropertySet(key, value);
    }
    const char *SCI_METHOD PropertyGet(const char *key) override { return base->PropertyGet(key); }
    void SCI_METHOD Fold(Sci_PositionU start, Sci_Position len, int initial, Scintilla::IDocument *doc) override {
        base->Fold(start, len, initial, doc);
    }
    void SCI_METHOD Lex(Sci_PositionU start, Sci_Position len, int initial, Scintilla::IDocument *doc) override {
        base->Lex(start, len, initial, doc);
        Sci_Position from = start;
        // The Python lexer also recolours the previous line on each edit.
        if (language == SCLEX_PYTHON && start > 0)
            from = doc->LineStart(std::max<Sci_Position>(0, doc->LineFromPosition(start) - 1));
        if (language == SCLEX_DART && start > 0) {
            // Match LexDart::BacktrackToStart for multiline string interpolation.
            constexpr int interpolation = 1 << 2; // DartLineStateMaskInterpolation
            auto line = doc->LineFromPosition(start);
            while (line > 0 && (doc->GetLineState(line - 1) & interpolation))
                from = doc->LineStart(--line);
        }
        refine(doc, from, start + len);
    }
};
