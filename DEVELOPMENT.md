# Codit 开发指南

[运行](#运行) · [测试与检查](#测试与检查) · [构建与打包](#构建与打包) · [代码结构](#代码结构) · [图标方案](#图标方案) · [性能数据](#性能数据)

## 运行

当前支持 macOS 12 及以上。需要 Rust 1.88 或更高版本，以及支持 C++20 的 Xcode Command Line Tools。以下命令均在仓库根目录执行。

```sh
cargo run -- . src/main.rs Cargo.toml
```

这条命令会以当前项目为根目录，打开两个文件标签。也可以用 `cargo run -- .` 验证只打开目录时的空白状态。开发时直接运行的可执行文件没有应用包内的两张自定义指针图像，Scintilla 会回退到系统指针，终端可能出现相应提示。

Scintilla 5.7.0 和 Lexilla 5.6.0 的源码已包含在 [vendor/](vendor/README.md) 中。`build.rs` 直接编译本地源码并静态链接，只编译选定的词法器。首次运行 `cargo fetch --locked` 缓存 Rust 依赖后，可用 `cargo run --offline -- .` 离线运行。常规构建无需安装 VS Code、额外字体或 Python 依赖。

## 测试与检查

项目通过 [rust-toolchain.toml](rust-toolchain.toml) 声明 stable 工具链和 rustfmt、Clippy 组件。Rust 代码统一使用两个空格缩进，格式配置见 [rustfmt.toml](rustfmt.toml)。

```sh
cargo fmt --all
./scripts/check.sh
```

`cargo fmt --all` 会格式化 Rust 源码、构建脚本和测试。[检查脚本](scripts/check.sh) 只检查格式并运行所有目标的 Clippy 检查，警告视为错误。也可以分开运行 `cargo fmt --all -- --check` 和 `cargo clippy --locked --all-targets -- -D warnings`。

```sh
cargo test --locked
cargo test --locked --test appkit -- --ignored
```

最后一条命令需要可用的 macOS 桌面会话。测试会用临时文件打开窗口、切换焦点并模拟快捷键，覆盖编辑、高亮、平滑滚动、查找替换、Markdown 预览、目录监听和多窗口交互。运行时请让测试窗口保持前台。

修改界面后，用上面的运行命令检查目录树、标签、工具栏和查找面板。涉及应用图标、鼠标指针或命令行安装时，还要在打包后的应用中验证。

## 构建与打包

### 应用包

```sh
./scripts/package-macos.sh
open target/release/Codit.app
```

默认产物是 `target/release/Codit.app`。如果设置了 `CARGO_TARGET_DIR`，应用位于该目录的 `release/` 下。打包脚本从 `vendor/scintilla/cocoa/res/` 读取两张指针图像并生成 TIFF。当前使用本机架构和临时签名（ad hoc），未做 Apple 公证。

### DMG 安装包

```sh
./scripts/package-dmg.sh
open build
```

可以直接运行这条打包命令。脚本在临时目录中新建应用包，加入指向 `/Applications` 的符号链接，再用系统的 `diskutil` 或 `hdiutil` 生成 LZMA 压缩的只读镜像。镜像校验通过后才替换同名产物，临时目录会自动清理。

输出路径为 `build/Codit-<版本>-<架构>.dmg`。版本来自 `Cargo.toml`，架构取自实际可执行文件。`build/` 和 `target/` 都由 Git 忽略。

发布前挂载镜像，检查 Codit 和「应用程序」快捷方式。将应用复制到本地后启动，验证图标、指针、文件打开和 CLI 安装。检查 `Contents/Resources/`，确认字体只嵌入可执行文件一次，未附带额外的字体副本、SVG 集合或 npm 包。

## 代码结构

| 模块 | 实现与约定 |
| --- | --- |
| 编辑器与窗口 | `native/macos.mm` 使用 AppKit 管理菜单、窗口、标签和查找面板。Scintilla 负责文本编辑，`src/editor.rs` 与 `native/editor.h` 连接 Rust 和原生接口。 |
| 文件与目录 | `src/document.rs` 处理 UTF-8、BOM 和换行符。保存时直接写入目标文件，保留已有文件的硬链接和符号链接。`native/file_tree.mm` 使用 FSEvents 合并目录变化，已打开的文本不会自动重载。 |
| 查找替换 | `src/search.rs` 使用 Rust regex。正则模式下 `^` 和 `$` 按行匹配，替换支持 `$0`、`$1`、`$2`、`$$`、`\n` 和 `\t`。查找表达式不支持前后断言和反向引用。 |
| Markdown | `src/markdown.rs` 用 pulldown-cmark 解析，`native/markdown.mm` 用 AppKit TextKit 排版。编辑停顿 200 毫秒后更新预览，切换标签时取消后台任务。仅加载文档目录及子目录内的相对路径图片，跳过内嵌 HTML。 |
| 终端命令 | `src/cli.rs` 管理指向应用可执行文件的符号链接。安装时检查登录 Shell 的 PATH，优先采用 `~/.local/bin`，其次为 `/usr/local/bin`，必要时才请求管理员授权。不会改写 Shell 配置或覆盖其他同名命令。 |
| 主题与高亮 | 深色主题参考 [VS Code Dark 2026](https://github.com/microsoft/vscode/blob/main/extensions/theme-defaults/themes/2026-dark.json)。配色在 `native/dark2026.h`，Lexilla 样式映射在 `native/highlight.cpp`，标识符细分在 `native/identifier_lexer.h`。 |

### 字体与高亮

macOS 编辑区直接使用系统自带的 Menlo Regular，字号 18 pt，行高 27 pt。通过 `SCI_SETFONTQUALITY` 设置 `SC_EFF_QUALITY_LCD_OPTIMIZED`，让 Scintilla 的 Cocoa 后端为正文和行号启用字体平滑。无需随应用分发 Menlo。文件树、标签页、面包屑和查找输入框使用 13 pt 系统字体，文件树行高 22 pt，状态栏字号 12 pt。

Dark 2026 的部分细分颜色继承自 Dark+。构建时对 Scintilla 的 Cocoa 绘制代码应用 `native/scintilla-colors.patch`，让文字和 AppKit 界面共用 sRGB 色值。升级后用 `native/macos.mm` 核对头文件、类型、参数、数字和控制流的颜色。

`IdentifierLexer` 只给词法器判为运算符的括号分层着色，按行缓存起始嵌套深度，避免增量着色时重新扫描文件开头。标识符分类依据词法和相邻字符，无法覆盖 VS Code 的全部语义高亮。

### 直接写入与授权保存

普通保存和另存为都直接写入目标文件，不创建临时文件。新文件使用排他创建。已有文件先检查文件身份、长度和修改时间，写完新内容后再截掉旧尾部。原地写入不具备原子性，进程中断或磁盘写满时可能留下不完整的内容。

只有打开已有文件时写入权限不足，才由 `native/authorized_open.mm` 通过 Authorization Services 申请解析符号链接后的单文件读写权限。`/usr/libexec/authopen` 用 `-extauth -stdoutpipe -o 2` 返回未截断的文件描述符。授权凭据只经过本地套接字，获取描述符后释放授权。取消时不设置 Scintilla 保存点。

仅授权保存会在内存中保留原内容，写入报错时尝试恢复。测试系统授权时，在临时目录用 `chmod 444` 设置一个已有文本文件，分别验证取消和允许保存，检查原权限和内容。自动化测试使用预先打开的描述符，不弹出系统授权框。

### 编辑器滚动

macOS 使用 AppKit 原生滚动和惯性，编辑区禁用横向和纵向回弹。构建时 `build.rs` 对临时副本应用 `native/scintilla-scroll.patch`，保留不足一行的纵向位移。排版缓存采用 `SC_CACHE_PAGE`。升级 Scintilla 后，检查滚动、行坐标、输入法定位，以及遇到更宽的行时画面能否保持原位。源码来源、校验值和升级步骤见 [原生依赖说明](vendor/README.md)。

## 图标方案

### 应用标志

应用标志为深色渐变底的冰蓝色 C。[Codit.svg](assets/Codit.svg) 是可编辑源文件。导出 `assets/Codit.png` 时，将 SVG 居中绘制到 1024 × 1024 的透明画布，绘制区域为 848 × 848，四边各留 88 像素。

`assets/Codit.icns` 包含 16、32、128、256、512 点各自的 1× 和 2× 版本。修改应用标志时同步更新 SVG、PNG 和 ICNS。打包脚本只复制 ICNS。用下面的命令检查各尺寸。

```sh
mkdir -p target
iconutil -c iconset assets/Codit.icns -o target/Codit.iconset
```

### 文件图标

文件树、标签页、面包屑共用 VS Code 的 [Seti](https://github.com/microsoft/vscode/tree/main/extensions/theme-seti) 深色文件图标。完整的 `assets/seti.woff` 约 36.4 KiB，保留全部字形，覆盖 Codit 尚未提供词法高亮的文件类型。目录只显示展开箭头和名称，工具栏的打开目录按钮继续使用 Codicons。

`scripts/import-seti.py` 从 VS Code 1.151.1 自带的 Seti 主题和内置语言声明生成 `native/seti.h`，同时复制字体。脚本校验字体和主题 JSON 的 SHA-256。更新时执行下方命令并一起提交脚本、头文件和字体。常规构建与运行无需安装 VS Code。升级来源版本时复核映射、摘要和 [Seti 许可](THIRD_PARTY_LICENSES.txt)。

```sh
python3 scripts/import-seti.py "/Applications/Visual Studio Code.app"
```

匹配时忽略大小写，先查文件名和通配规则，再从最长的复合后缀开始尝试，未匹配时使用 Seti 默认图标。图标按字形和颜色缓存，避免 `.mm` 与 `.cpp` 等同形异色的图标互相影响。新增文件类型时优先核对映射，无须为图标增加词法器。

### 工具栏和操作图标

按钮和面包屑分隔符使用 [Microsoft Codicons](https://github.com/microsoft/vscode-codicons) 的 TrueType 字体子集。裁剪可以减少包体和首次加载开销。当前 19 个图标合计约 4.1 KiB，唯一额外字形是字体必需的 `.notdef`。Codicons 只打包源码实际引用的字形。

Rust 在 `src/main.rs` 中通过 `include_bytes!` 嵌入两种字体。AppKit 的 `iconImage()` 使用 Core Text 私有加载，按需生成并缓存 1× 和 2× 图像。Codicons 使用模板图像按主题着色，Seti 保留原色。不要注册系统字体或为每个目录行重复绘制字形。

**增删 Codicons 时**，在 `native/macos.mm` 中显式引用 `Icons::名称`。名称取自官方 CSS 类，去掉 `codicon-` 前缀，再把连字符换成下划线。例如 `codicon-folder-opened` 对应 `Icons::folder_opened`。如果引用移入新文件或新增平台，将对应源文件加入 [裁剪脚本](scripts/subset-icons.py) 的扫描范围，取所有实际引用的合集。

```sh
python3 -m venv target/icons-venv
target/icons-venv/bin/python -m pip install fonttools==4.60.2
target/icons-venv/bin/python scripts/subset-icons.py
```

脚本下载固定版本的官方 npm 包并校验 SHA-256。将生成的 `assets/codicons.ttf` 和 `native/codicons.h` 一起提交，不要手改码点。升级 Codicons 时同步检查版本、校验值以及[第三方许可](THIRD_PARTY_LICENSES.txt)中的 CC BY 4.0 署名。最后按[测试与检查](#测试与检查)验证显示和打包结果。

## 性能数据

README 中的体积按十进制 MB 计算。DMG 取镜像文件字节数，应用取镜像内 `Codit.app` 中所有普通文件的字节数之和。压缩后的大小在不同构建间可能略有变化。发布时按实际产物更新。

1.0.0 的测试环境为 Apple M3、24 GB 内存、macOS 27.3.1。将 DMG 中的应用复制到本地，直接启动包内可执行文件，只传入 `src/cli.rs`（测试时为 10,825 字节）。预热一次后独立启动 5 次，每次从创建进程前计时，用 Core Graphics 约每 5 毫秒检查一次可见窗口，记录首个可见主窗口出现的时间。窗口出现 2 秒后用 `proc_pid_rusage` 读取 `ri_phys_footprint`。两项各取中位数。该测试不包括首次下载后的系统检查，也不衡量首帧完整绘制时间。
