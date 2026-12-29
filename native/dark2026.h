#pragma once

// VS Code extensions/theme-defaults/themes/2026-dark.json, sRGB.
namespace Dark2026 {
constexpr int background = 0x121314;
constexpr int foreground = 0xbbbebf;
constexpr int lineNumber = 0x858889;
constexpr int currentLine = 0x242526;
constexpr int selection = 0x276782;
constexpr int panel = 0x191a1b;
constexpr int widget = 0x202122;
constexpr int inputBorder = 0x343536;
constexpr int border = 0x2a2b2c;
constexpr int label = 0xbfbfbf;
constexpr int muted = 0x8c8c8c;
constexpr int active = 0x3994bc;

// TextMate token scopes mapped to Lexilla's language-specific style IDs.
constexpr int keyword = 0xff7b72;
constexpr int literal = 0x79c0ff;
constexpr int string = 0xa5d6ff;
constexpr int comment = 0x8b949e;
constexpr int function = 0xd2a8ff;
constexpr int variable = 0xffa657;
constexpr int tag = 0x7ee787;
constexpr int identifier = 0xc9d1d9;
constexpr int invalid = 0xffa198;

// More specific scopes inherited from Dark+ and the dark bracket palette.
constexpr int control = 0xc586c0;
constexpr int storage = 0x569cd6;
constexpr int type = 0x4ec9b0;
constexpr int number = 0xb5cea8;
constexpr int punctuation = 0xd4d4d4;
constexpr int bracket1 = 0xffd700;
constexpr int bracket2 = 0xda70d6;
constexpr int bracket3 = 0x179fff;
constexpr int indentGuide = 0x343536; // #8384854d over the editor background
}
