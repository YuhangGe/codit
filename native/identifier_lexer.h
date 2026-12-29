#pragma once
#include "ILexer.h"
#include "LexerModule.h"
#include "DefaultLexer.h"
#include "SciLexer.h"
#include <algorithm>
#include <string>
#include <string_view>

// Lexilla owns token boundaries and multiline state. Refine only bare names,
// on the same lines Scintilla has asked it to style. No document-wide index.
class IdentifierLexer final : public Lexilla::DefaultLexer {
    Scintilla::ILexer5 *base;
    int language;

    char classify(std::string_view text, size_t start, size_t end, char original) const {
        const auto word = text.substr(start, end - start);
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
        if (language == SCLEX_RUST && next == ':' && after.substr(0, 2) != "::") return Field;
        if (upper) {
            if (word.size() > 1 && word.find_first_of("abcdefghijklmnopqrstuvwxyz") == word.npos)
                return Constant;
            return Type;
        }
        return original;
    }

    void refine(Scintilla::IDocument *doc, Sci_Position start, Sci_Position end) const {
        const int name = language == SCLEX_RUST ? SCE_RUST_IDENTIFIER :
                         language == SCLEX_DART ? SCE_DART_IDENTIFIER :
                         language == SCLEX_PYTHON ? SCE_P_IDENTIFIER : SCE_C_IDENTIFIER;
        // Bound temporary storage even on a long jump or a minified file.
        constexpr Sci_Position chunk = 64 * 1024;
        std::string text, styles;
        while (start < end) {
            Sci_Position stop = end;
            if (end - start > chunk)
                stop = doc->LineStart(doc->LineFromPosition(start + chunk));
            if (stop <= start) {
                start = doc->LineStart(doc->LineFromPosition(start) + 1);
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
                if (style != name && !(language == SCLEX_PYTHON && style == SCE_P_ATTRIBUTE)) {
                    ++i;
                    continue;
                }
                size_t first = i++;
                while (i < size && styles[i] == style) ++i;
                char refined = classify(text, first, i, style);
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
    enum : char { Call = 40, Type, Field, Constant, Attribute };

    explicit IdentifierLexer(const Lexilla::LexerModule &module)
        : DefaultLexer(module.languageName, module.GetLanguage()),
          base(module.Create()), language(module.GetLanguage()) {}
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
