use std::{
  ffi::{CStr, CString, c_char},
  fs,
  io::{self, BufRead, BufReader, Read, Write},
  path::Path,
};
use tempfile::NamedTempFile;

const BOM: &[u8] = b"\xef\xbb\xbf";

pub enum Document {
  Text { text: CString, bom: bool },
  Unsupported,
}

pub fn read(path: &Path) -> io::Result<Document> {
  if !path.metadata()?.is_file() {
    return Ok(Document::Unsupported);
  }
  let mut reader = BufReader::new(fs::File::open(path)?);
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
  std::str::from_utf8(text).map_err(|_| io::Error::other("文本含无效 UTF-8"))?;
  if text.contains(&0) {
    return Err(io::Error::other("文本中含 NUL 字符"));
  }
  // Resolve links before atomically replacing the target in its own directory.
  let target = match path.symlink_metadata() {
    Ok(_) => path.canonicalize()?,
    Err(e) if e.kind() == io::ErrorKind::NotFound => path.to_owned(),
    Err(e) => return Err(e),
  };
  let mut tmp = NamedTempFile::new_in(target.parent().unwrap_or(Path::new(".")))?;
  if let Ok(meta) = target.metadata() {
    if meta.permissions().readonly() || !meta.is_file() {
      return Err(io::Error::other("文件不可写"));
    }
    tmp.as_file().set_permissions(meta.permissions())?;
  }
  if bom {
    tmp.write_all(BOM)?;
  }
  tmp.write_all(text)?;
  tmp.as_file().sync_all()?;
  tmp.persist(target)?;
  Ok(())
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

  #[cfg(unix)]
  #[test]
  fn saving_through_link_preserves_link_and_mode() {
    use std::os::unix::fs::{PermissionsExt, symlink};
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
}
