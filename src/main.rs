mod cli;
mod document;
mod editor;
mod markdown;
mod search;

use std::{
  env,
  ffi::{CString, c_char},
  path::Path,
};

#[unsafe(no_mangle)]
unsafe extern "C" fn codit_icon_font(seti: bool, len: *mut usize) -> *const u8 {
  let bytes: &[u8] = if seti {
    include_bytes!("../assets/seti.woff")
  } else {
    include_bytes!("../assets/codicons.ttf")
  };
  unsafe { *len = bytes.len() };
  bytes.as_ptr()
}

unsafe extern "C" {
  fn codit_run(folder: *const c_char, files: *const *const c_char, count: usize) -> i32;
}

fn main() {
  match cli::launch() {
    Ok(true) => return,
    Ok(false) => {}
    Err(error) => {
      eprintln!("codit: {error}");
      std::process::exit(1);
    }
  }
  let mut folder = CString::default();
  let mut files = Vec::new();
  for arg in env::args_os().skip(1) {
    let path = Path::new(&arg);
    let absolute = std::path::absolute(path).unwrap_or_else(|_| path.to_owned());
    let Some(name) = absolute.to_str() else {
      eprintln!("跳过非 UTF-8 路径 {path:?}");
      continue;
    };
    let value = CString::new(name).unwrap();
    if path.is_dir() {
      folder = value;
    } else {
      files.push(value);
    }
  }
  let names: Vec<_> = files.iter().map(|name| name.as_ptr()).collect();
  // The native event loop runs synchronously while all path strings live.
  let result = unsafe { codit_run(folder.as_ptr(), names.as_ptr(), names.len()) };
  if result != 0 {
    std::process::exit(result);
  }
}
