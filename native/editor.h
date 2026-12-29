#pragma once
#include <string>
#include "Scintilla.h"

enum SearchAction : int { Next, Previous, Replace, ReplaceAll, Preview, Count };
struct SearchOptions { bool matchCase, wholeWord, regex, preserveCase; };
struct SearchResult { intptr_t total; size_t index, replaced; };
constexpr int CODIT_UNSUPPORTED = -2;
enum class FileResult { Error, Text, Unsupported };

extern "C" {
int codit_run(const char *folder, const char *const *files, size_t count);
intptr_t codit_message(void *view, unsigned message, uintptr_t w, intptr_t l);
void codit_error(const char *message);
const char *codit_language(const char *path);
int codit_file(void *view, const char *path, bool save, bool bom);
SearchResult codit_search(void *view, SearchAction action, const char *query, const char *replacement,
                          SearchOptions options, size_t start, size_t end);
}

struct Editor {
    void *view = nullptr;
    std::string path;
    bool bom = false;
    const char *language = "纯文本";

    intptr_t send(unsigned msg, uintptr_t w = 0, intptr_t l = 0) const {
        return codit_message(view, msg, w, l);
    }
    bool modified() const { return view && send(SCI_GETMODIFY); }

    FileResult file(std::string name, bool save = false) {
        if (!view) return FileResult::Error;
        int result = codit_file(view, name.c_str(), save, bom);
        if (result == CODIT_UNSUPPORTED) {
            path = name;
            view = nullptr;
            return FileResult::Unsupported;
        }
        if (result < 0) return FileResult::Error;
        bom = result;
        path = name;
        const char *next = codit_language(path.c_str());
        if (!save || next != language) {
            language = next;
            highlight();
        }
        send(SCI_SETSAVEPOINT);
        return FileResult::Text;
    }

    std::string selection() const {
        auto size = send(SCI_GETSELTEXT);
        if (size <= 0 || size > 4096) return {};
        std::string text(size + 1, '\0');
        send(SCI_GETSELTEXT, 0, reinterpret_cast<intptr_t>(text.data()));
        text.pop_back();
        return text.find_first_of("\r\n") == std::string::npos ? text : "";
    }

    std::string status() const {
        auto pos = send(SCI_GETCURRENTPOS);
        auto line = send(SCI_LINEFROMPOSITION, pos);
        auto col = send(SCI_GETCOLUMN, pos);
        const char *eols[] = {"CRLF", "CR", "LF"};
        return std::string(language) + "     " + (bom ? "UTF-8 BOM" : "UTF-8") + "     " +
            eols[send(SCI_GETEOLMODE)] + "       行 " + std::to_string(line + 1) +
            "    列 " + std::to_string(col + 1);
    }

    void highlight();
};
