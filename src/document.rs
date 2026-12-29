use std::{
  ffi::{CStr, CString, c_char},
  fs::File,
  io::{self, BufRead, BufReader, Read, Seek, Write},
  os::unix::{
    fs::{MetadataExt, OpenOptionsExt},
    io::FromRawFd,
  },
  path::Path,
};

const BOM: &[u8] = b"\xef\xbb\xbf";

pub enum Document {
  Text { text: CString, bom: bool },
  Unsupported,
}

pub fn read(path: &Path) -> io::Result<Document> {
  if !path.metadata()?.is_file() {
    return Ok(Document::Unsupported);
  }
  let mut reader = BufReader::new(File::open(path)?);
  // Reject common binaries before loading the entire file. A UTF-8 sequence
  // split across the buffer boundary is valid until proven otherwise.
  let prefix = reader.fill_buf()?;
  if prefix.contains(&0) || std::str::from_utf8(prefix).is_err_and(|e| e.error_len().is_some()) {
    return Ok(Document::Unsupported);
  }
  let mut bytes = Vec::new();
  reader.read_to_end(&mut bytes)?;
  if std::str::from_utf8(&bytes).is_err() {
    return Ok(Document::Unsupported);
  }
  let bom = bytes.starts_with(BOM);
  if bom {
    bytes.drain(..BOM.len());
  }
  Ok(match CString::new(bytes) {
    Ok(text) => Document::Text { text, bom },
    Err(_) => Document::Unsupported,
  })
}

pub fn write(path: &Path, text: &[u8], bom: bool) -> io::Result<()> {
  write_with(path, text, bom, authorized_open)
}

fn write_with(
  path: &Path,
  text: &[u8],
  bom: bool,
  authorize: impl FnOnce(&Path) -> io::Result<File>,
) -> io::Result<()> {
  std::str::from_utf8(text).map_err(|_| io::Error::other("文本含无效 UTF-8"))?;
  if text.contains(&0) {
    return Err(io::Error::other("文本中含 NUL 字符"));
  }
  let original = match path.metadata() {
    Ok(meta) if meta.is_file() => meta,
    Ok(_) => return Err(io::Error::other("目标不是普通文件")),
    Err(e) if e.kind() == io::ErrorKind::NotFound => {
      // Create only the selected file. Never overwrite a concurrent creation.
      let mut file = File::options()
        .write(true)
        .create_new(true)
        .mode(0o600)
        .open(path)?;
      return write_contents(&mut file, text, bom);
    }
    Err(e) => return Err(e),
  };

  // Open without truncation so a cancelled prompt or a changed target is harmless.
  let target = path.canonicalize()?;
  let (mut file, authorized) = match File::options()
    .write(true)
    .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK)
    .open(&target)
  {
    Ok(file) => (file, false),
    Err(e) if e.kind() == io::ErrorKind::PermissionDenied => (authorize(&target)?, true),
    Err(e) => return Err(e),
  };
  for meta in [file.metadata()?, path.metadata()?] {
    if meta.dev() != original.dev()
      || meta.ino() != original.ino()
      || meta.len() != original.len()
      || meta.modified()? != original.modified()?
    {
      return Err(io::Error::other("保存期间文件已变化，请重新检查文件。"));
    }
  }
  if !authorized {
    return write_contents(&mut file, text, bom);
  }

  // Keep a rollback copy in memory only for privileged writes.
  let mut backup = Vec::new();
  file.read_to_end(&mut backup)?;
  file.rewind()?;
  if let Err(error) = write_contents(&mut file, text, bom) {
    if file
      .rewind()
      .and_then(|()| write_contents(&mut file, &backup, false))
      .is_err()
    {
      return Err(io::Error::other(format!(
        "保存失败且无法恢复原文件，请另存为。{error}"
      )));
    }
    return Err(error);
  }
  Ok(())
}

fn write_contents(file: &mut File, text: &[u8], bom: bool) -> io::Result<()> {
  if bom {
    file.write_all(BOM)?;
  }
  file.write_all(text)?;
  // Trim any old tail only after all new bytes have been written.
  let end = file.stream_position()?;
  file.set_len(end)?;
  file.sync_all()
}

fn authorized_open(path: &Path) -> io::Result<File> {
  unsafe extern "C" {
    fn codit_authorized_open(path: *const c_char) -> i32;
  }
  let name = CString::new(
    path
      .to_str()
      .ok_or_else(|| io::Error::other("文件路径不是有效的 UTF-8"))?,
  )?;
  match unsafe { codit_authorized_open(name.as_ptr()) } {
    -2 => Err(io::Error::from_raw_os_error(libc::ECANCELED)),
    -1 => Err(io::Error::other(format!(
      "未能取得写入权限，无法保存“{}”。",
      path.display()
    ))),
    // authopen transferred ownership of this non-truncating descriptor.
    fd => Ok(unsafe { File::from_raw_fd(fd) }),
  }
}

fn language(path: &Path) -> &'static CStr {
  let extension = path
    .extension()
    .unwrap_or_default()
    .to_string_lossy()
    .to_ascii_lowercase();
  match extension.as_str() {
    "rs" => c"Rust",
    "c" | "h" | "cc" | "cpp" | "cxx" | "hpp" => c"C/C++",
    "m" | "mm" => c"Objective-C",
    "go" => c"Go",
    "java" => c"Java",
    "dart" => c"Dart",
    "js" | "mjs" | "jsx" | "cjs" => c"JavaScript",
    "ts" | "tsx" => c"TypeScript",
    "py" | "pyw" => c"Python",
    "json" | "jsonc" => c"JSON",
    "toml" => c"TOML",
    "yaml" | "yml" => c"YAML",
    "ini" | "cfg" | "conf" | "properties" | "env" => c"INI",
    "sh" | "zsh" | "bash" => c"Shell",
    "html" | "htm" => c"HTML",
    "xml" | "svg" | "plist" => c"XML",
    "css" => c"CSS",
    "md" | "markdown" => c"Markdown",
    "sql" => c"SQL",
    _ => match path.file_name().and_then(|name| name.to_str()) {
      Some(".env") => c"INI",
      Some(
        ".zshrc" | ".zshenv" | ".zprofile" | ".zlogin" | ".zlogout" | ".bashrc" | ".bash_profile"
        | ".bash_login" | ".bash_logout" | ".bash_aliases" | ".profile" | ".envrc",
      ) => c"Shell",
      _ => c"纯文本",
    },
  }
}

#[unsafe(no_mangle)]
unsafe extern "C" fn codit_language(path: *const c_char) -> *const c_char {
  language(Path::new(
    unsafe { CStr::from_ptr(path) }.to_str().unwrap_or_default(),
  ))
  .as_ptr()
}

#[cfg(test)]
mod tests {
  use super::*;
  use std::fs;
  use std::os::unix::fs::{PermissionsExt, symlink};

  #[test]
  fn shell_config_and_dart_languages() {
    for name in [
      ".zshrc",
      ".zshenv",
      ".zprofile",
      ".zlogin",
      ".zlogout",
      ".bashrc",
      ".bash_profile",
      ".bash_login",
      ".bash_logout",
      ".bash_aliases",
      ".profile",
      ".envrc",
    ] {
      assert_eq!(language(&Path::new("home").join(name)), c"Shell", "{name}");
    }
    assert_eq!(language(Path::new("backup.zshrc")), c"纯文本");
    assert_eq!(language(Path::new(".env")), c"INI");
    assert_eq!(language(Path::new("lib/main.DART")), c"Dart");
  }

  #[test]
  fn round_trip() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("配置.Toml");
    let input = "\u{feff}name = '测试'\r\n";
    fs::write(&path, input).unwrap();
    let Document::Text { text, bom } = read(&path).unwrap() else {
      panic!("expected UTF-8 text");
    };
    assert!(bom);
    assert_eq!(text.to_str().unwrap(), &input[3..]);
    assert_eq!(language(&path), c"TOML");
    write(&path, text.as_bytes(), bom).unwrap();
    assert_eq!(fs::read_to_string(path).unwrap(), input);
  }

  #[test]
  fn distinguish_unsupported_content_from_io_errors() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("data");
    assert_eq!(read(&path).err().unwrap().kind(), io::ErrorKind::NotFound);
    for data in [b"a\0b", b"a\xffb"] {
      fs::write(&path, data).unwrap();
      assert!(matches!(read(&path), Ok(Document::Unsupported)));
      assert!(write(&path, data, false).is_err());
      assert_eq!(fs::read(&path).unwrap(), data);
    }
  }

  #[test]
  fn validate_content_after_the_first_buffer() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("sample.unknown");
    let size = BufReader::new(io::empty()).capacity();
    let input = "x".repeat(size - 1) + "界";
    fs::write(&path, &input).unwrap();
    assert!(matches!(read(&path), Ok(Document::Text { .. })));
    for byte in [0, 0xff] {
      fs::write(&path, [input.as_bytes(), &[byte]].concat()).unwrap();
      assert!(matches!(read(&path), Ok(Document::Unsupported)));
    }
  }

  #[test]
  fn direct_save_keeps_hard_links_and_removes_old_tail() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("config");
    let alias = dir.path().join("alias");
    write(&path, b"long original text", false).unwrap();
    fs::hard_link(&path, &alias).unwrap();
    let inode = path.metadata().unwrap().ino();
    write(&path, b"new", true).unwrap();
    assert_eq!(path.metadata().unwrap().ino(), inode);
    assert_eq!(fs::read(&alias).unwrap(), b"\xef\xbb\xbfnew");
    write(&path, b"", false).unwrap();
    assert_eq!(alias.metadata().unwrap().len(), 0);
    assert_eq!(fs::read_dir(dir.path()).unwrap().count(), 2);
  }

  #[cfg(unix)]
  #[test]
  fn saving_through_link_preserves_link_and_mode() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("script");
    let link = dir.path().join("link");
    fs::write(&path, "old").unwrap();
    fs::set_permissions(&path, fs::Permissions::from_mode(0o750)).unwrap();
    symlink(&path, &link).unwrap();
    write(&link, b"new", false).unwrap();
    assert!(link.is_symlink());
    assert_eq!(fs::read(path).unwrap(), b"new");
    assert_eq!(link.metadata().unwrap().permissions().mode() & 0o777, 0o750);
  }

  #[test]
  fn authorized_save_preserves_identity_permissions_and_encoding() {
    if unsafe { libc::geteuid() } == 0 {
      return;
    }
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("hosts 测试'");
    let link = dir.path().join("link");
    fs::write(&path, "old contents with a longer tail").unwrap();
    symlink(&path, &link).unwrap();
    // Retain an open descriptor to stand in for authopen without a GUI prompt.
    let file = File::options().read(true).write(true).open(&path).unwrap();
    fs::set_permissions(&path, fs::Permissions::from_mode(0o444)).unwrap();
    let before = path.metadata().unwrap();
    let mut prompted = false;
    write_with(&link, b"new\r\n", true, |requested| {
      prompted = true;
      assert_eq!(requested, path.canonicalize().unwrap());
      Ok(file)
    })
    .unwrap();
    assert!(prompted && link.is_symlink());
    let after = path.metadata().unwrap();
    assert_eq!(after.ino(), before.ino());
    assert_eq!(after.mode(), before.mode());
    assert_eq!(fs::read(link).unwrap(), b"\xef\xbb\xbfnew\r\n");
  }

  #[test]
  fn cancelled_or_stale_authorization_never_overwrites() {
    if unsafe { libc::geteuid() } == 0 {
      return;
    }
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("hosts");
    fs::write(&path, "old").unwrap();
    let file = File::options().read(true).write(true).open(&path).unwrap();
    fs::set_permissions(&path, fs::Permissions::from_mode(0o444)).unwrap();
    let cancelled = write_with(&path, b"new", false, |_| {
      Err(io::Error::from_raw_os_error(libc::ECANCELED))
    })
    .unwrap_err();
    assert_eq!(cancelled.raw_os_error(), Some(libc::ECANCELED));
    assert_eq!(fs::read(&path).unwrap(), b"old");
    let moved = dir.path().join("moved");
    let result = write_with(&path, b"new", false, |_| {
      fs::rename(&path, &moved)?;
      fs::write(&path, "other")?;
      Ok(file)
    });
    assert!(result.is_err());
    assert_eq!(fs::read(moved).unwrap(), b"old");
    assert_eq!(fs::read(path).unwrap(), b"other");
  }

  #[test]
  fn authorization_requires_an_existing_unwritable_file() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("hosts");
    let never = |_: &Path| -> io::Result<File> { panic!("unexpected authorization") };
    write_with(&path, b"ordinary", false, never).unwrap();
    assert!(write_with(dir.path(), b"invalid", false, never).is_err());
    assert!(write_with(&path, b"\0", false, never).is_err());
    if unsafe { libc::geteuid() } == 0 {
      return;
    }
    fs::set_permissions(dir.path(), fs::Permissions::from_mode(0o555)).unwrap();
    let direct = write_with(&path, b"", false, never);
    let new_file = write_with(&dir.path().join("new"), b"new", false, never);
    fs::set_permissions(dir.path(), fs::Permissions::from_mode(0o700)).unwrap();
    direct.unwrap();
    assert!(fs::read(&path).unwrap().is_empty());
    assert_eq!(
      new_file.unwrap_err().kind(),
      io::ErrorKind::PermissionDenied
    );
  }
}
