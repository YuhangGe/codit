# Codit 开发约定

Codit 是轻量原生文本编辑器。文件读写和查找替换在 Rust 层，Scintilla 负责编辑，Lexilla 负责词法高亮。当前实现是 macOS AppKit。Windows 适配、构建和测试留到 Windows 环境继续。

## 修改前必读

**凡是涉及图标的变更，动手前必须先阅读 [DEVELOPMENT.md 的「图标方案」](DEVELOPMENT.md#图标方案)，并按该章节完成资源更新和验证。** 这包括应用标志、界面图标的增删或替换、渲染方式和图标打包逻辑。文件图标使用完整 Seti 字体，目录仅显示展开箭头。操作图标继续按需裁剪 Codicons。

## 原生依赖

Scintilla 和 Lexilla 的上游源码随仓库放在 `vendor/`，版本、发布包摘要和升级步骤见 [vendor/README.md](vendor/README.md)。构建使用 C++20，直接编译本地源码。保留上游文件原文，将 Codit 的改动放在 `native/`。发布包只链接 `build.rs` 中选定的词法器。

## 编辑器滚动

macOS 使用 AppKit 的原生滚动和惯性，编辑区禁用横向和纵向回弹。构建时 `build.rs` 在临时副本上应用 `native/scintilla-scroll.patch`，保留不足一行的纵向位移。升级 Scintilla 时检查补丁，并用 AppKit 测试验证滚动、行坐标、输入法定位和长行改变滚动范围时的行为。排版缓存采用 `SC_CACHE_PAGE`。

## 检查与文档

- Rust 代码用两个空格缩进。修改后运行 `cargo fmt --all`，再用 `./scripts/check.sh` 检查 rustfmt 和 Clippy。
- 运行 `cargo test`，有 macOS 桌面会话时再运行 `cargo test --test appkit -- --ignored`。更多检查见[开发指南](DEVELOPMENT.md#测试与检查)。
- [README.md](README.md) 面向使用者。研发、构建、打包和性能测量方法维护在 [DEVELOPMENT.md](DEVELOPMENT.md)。
- 发布时按实际产物更新 README 中的版本、体积和测试数据。不要提交 `build/` 或 `target/`。
