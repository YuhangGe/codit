#![cfg(all(target_os = "macos", debug_assertions))]

#[test]
#[ignore = "requires a macOS graphical session"]
fn native_editor() {
  let dir = tempfile::tempdir().unwrap();
  let file = dir.path().join("main.rs");
  let source = format!("fn foo() {{ /* 你好你好 */ }}\n{}", "// test\n".repeat(100));
  std::fs::write(&file, &source).unwrap();
  std::fs::write(dir.path().join("test.toml"), "[package]\nname = 'codit'\n").unwrap();
  let binary = dir.path().join("z-图片.bin");
  let bytes = b"abc\0def";
  std::fs::write(&binary, bytes).unwrap();
  let markdown = dir.path().join("zz-preview.md");
  let markdown_source = "# 示例\n\n**Hello** world\n\n- [x] 完成\n";
  std::fs::write(&markdown, markdown_source).unwrap();
  let status = std::process::Command::new(env!("CARGO_BIN_EXE_codit"))
    .env("CODIT_SMOKE_TEST", &file)
    .arg(dir.path())
    .arg(&file)
    .status()
    .unwrap();
  assert!(status.success());
  assert_eq!(std::fs::read_to_string(markdown).unwrap(), markdown_source);
  assert_eq!(std::fs::read(binary).unwrap(), bytes);
  assert_eq!(
    std::fs::read_to_string(file).unwrap(),
    source.replace("foo", "bar")
  );
}
