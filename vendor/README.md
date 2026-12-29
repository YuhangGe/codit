# 编辑器源码

这里收录的源文件随 Git 仓库一起分发，Codit 构建时直接编译。下载的压缩包和编译产物留在仓库之外。两个项目的许可证分别保存在 [Scintilla](scintilla/License.txt) 和 [Lexilla](lexilla/License.txt) 目录内，应用打包时附带根目录的 `THIRD_PARTY_LICENSES.txt`。

| 组件 | 发布包 | SHA-256 |
| --- | --- | --- |
| Scintilla 5.7.0 | [scintilla570.tgz](https://sourceforge.net/projects/scintilla/files/scintilla/5.7.0/scintilla570.tgz/download) | `cc9a20bb7ce9fdd8f4ef32a7ba69fa252fcab47f80a149acaa4f5dd597ea1d01` |
| Lexilla 5.6.0 | [lexilla560.tgz](https://sourceforge.net/projects/scintilla/files/lexilla/5.6.0/lexilla560.tgz/download) | `25a093ead6b57eb0babbc0b6726e2b6919b1449441a86c476184ee1d24ecd730` |

## 收录范围

两个库都保留原始的 `version.txt`、`License.txt` 和 `include/`。版本文件分别为 `570` 和 `560`。

- Scintilla 还保留 `src/`、`cocoa/*.h`、`cocoa/*.mm`、`cocoa/res/` 和 `win32/`。当前只构建 macOS，打包脚本从 `cocoa/res/` 读取两个指针图像。
- Lexilla 还保留 `lexlib/` 和 `lexers/`。新增语言时，在 `build.rs` 显式选择要编译的词法器，并同步更新 `native/highlight.cpp`。当前构建只编译 12 个词法器源文件。

## 升级步骤

1. 从 [Scintilla](https://www.scintilla.org/ScintillaDownload.html) 和 [Lexilla](https://www.scintilla.org/LexillaDownload.html) 的发布页核对版本。下载源码包到临时目录，用 `shasum -a 256` 核对并记录摘要。
2. 按上面的收录范围从新的解压目录替换两套源码，清理上游已移除的文件。检查版本、许可证、编译标准和系统版本要求。
3. 检查 `native/scintilla-scroll.patch` 和 `native/scintilla-colors.patch`。构建脚本只对 `OUT_DIR/scintilla/` 下的副本应用补丁，保留这里的上游原文。同步更新本页和[开发指南](../DEVELOPMENT.md#运行)中的版本信息。
4. 在已缓存 Rust 依赖的环境下，从项目根目录用独立的构建目录验证离线测试和打包。AppKit 测试需要 macOS 桌面会话。

```sh
export CARGO_TARGET_DIR="$(mktemp -d)"
export CARGO_NET_OFFLINE=true
cargo test --locked -- --include-ignored
scripts/package-macos.sh
```
