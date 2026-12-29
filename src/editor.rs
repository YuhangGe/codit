use crate::{
  document,
  search::{self, Action, Options, ResultInfo},
};
use std::{
  ffi::{CStr, CString, c_char, c_void},
  io,
  ops::Range,
  path::Path,
};

#[allow(dead_code)]
mod messages {
  include!(concat!(env!("OUT_DIR"), "/messages.rs"));
}
use messages::*;

unsafe extern "C" {
  fn codit_message(view: *mut c_void, message: u32, w: usize, l: isize) -> isize;
  fn codit_error(message: *const c_char);
}

// The native window owns the view. All calls and byte buffers are synchronous
// on the UI thread. Scintilla positions and target lengths are UTF-8 byte offsets.
struct Editor(*mut c_void);

impl Editor {
  fn send(&self, message: u32, w: usize, l: isize) -> isize {
    unsafe { codit_message(self.0, message, w, l) }
  }

  fn get(&self, message: u32) -> isize {
    self.send(message, 0, 0)
  }

  fn load(&self, text: &CStr) {
    let bytes = text.to_bytes();
    let eol = match bytes.iter().position(|b| matches!(b, b'\r' | b'\n')) {
      Some(i) if bytes[i..].starts_with(b"\r\n") => 0,
      Some(i) if bytes[i] == b'\r' => 1,
      None if cfg!(windows) => 0,
      _ => 2,
    };
    self.send(SCI_SETEOLMODE, eol, 0);
    self.send(SCI_SETUNDOCOLLECTION, 0, 0);
    self.send(SCI_SETTEXT, 0, text.as_ptr() as isize);
    self.send(SCI_SETUNDOCOLLECTION, 1, 0);
    self.get(SCI_EMPTYUNDOBUFFER);
    self.get(SCI_SETSAVEPOINT);
    self.get(SCI_GOTOPOS);
  }

  fn text(&self) -> Vec<u8> {
    let len = self.get(SCI_GETLENGTH) as usize;
    let mut bytes = vec![0; len + 1];
    self.send(SCI_GETTEXT, len + 1, bytes.as_mut_ptr() as isize);
    bytes.truncate(len);
    bytes
  }

  fn select(&self, range: Range<usize>) {
    self.send(SCI_SETSEL, range.start, range.end as isize);
    self.get(SCI_SCROLLCARET);
  }

  fn replace_range(&self, range: Range<usize>, replacement: &str) {
    self.send(SCI_SETTARGETRANGE, range.start, range.end as isize);
    self.send(
      SCI_REPLACETARGET,
      replacement.len(),
      replacement.as_ptr() as isize,
    );
  }

  fn search(
    &self,
    action: Action,
    query: &str,
    replacement: &str,
    options: Options,
    scope: Range<usize>,
  ) -> ResultInfo {
    if query.is_empty() {
      return ResultInfo::default();
    }
    let eol = match self.get(SCI_GETEOLMODE) {
      0 => "\r\n",
      1 => "\r",
      _ => "\n",
    };
    let Ok(re) = options.compile(query, eol == "\r\n") else {
      return ResultInfo {
        total: -1,
        ..Default::default()
      };
    };
    let Ok(mut snapshot) = String::from_utf8(self.text()) else {
      return ResultInfo::default();
    };
    let Some(text) = snapshot.get(scope.clone()) else {
      return ResultInfo::default();
    };
    let mut selected =
      self.get(SCI_GETSELECTIONSTART) as usize..self.get(SCI_GETSELECTIONEND) as usize;
    let offset = scope.start;
    let mut info = ResultInfo::default();
    if action == Action::ReplaceAll {
      // Match the original snapshot. Inserted text can never re-match, even
      // with zero-width patterns. Adjust byte offsets as the editor grows.
      self.get(SCI_BEGINUNDOACTION);
      let mut delta = offset as isize;
      for caps in re.captures_iter(text) {
        let m = caps.get(0).unwrap();
        let value = options.replacement(&caps, replacement, eol);
        let start = m.start().checked_add_signed(delta).unwrap();
        self.replace_range(start..start + m.len(), &value);
        delta += value.len() as isize - m.len() as isize;
        info.replaced += 1;
      }
      self.get(SCI_ENDUNDOACTION);
      info.total = info.replaced as isize;
      return info;
    }
    let in_scope = selected.start >= offset && selected.end <= scope.end;
    selected.start = selected.start.saturating_sub(offset);
    selected.end = selected.end.saturating_sub(offset);
    if action == Action::Replace
      && in_scope
      && text.is_char_boundary(selected.start)
      && let Some(caps) = re.captures_at(text, selected.start)
      && caps.get(0).unwrap().range() == selected
    {
      let value = options.replacement(&caps, replacement, eol);
      let next = offset + selected.start + value.len();
      let range = offset + selected.start..offset + selected.end;
      self.replace_range(range.clone(), &value);
      snapshot.replace_range(range, &value);
      let end = scope.end - selected.len() + value.len();
      let advance = if selected.is_empty() {
        Action::Next
      } else {
        Action::Preview
      };
      let caret = next - offset;
      let (_, found) = search::locate(&re, &snapshot[offset..end], caret..caret, advance);
      self.select(found.map_or(next..next, |range| offset + range.start..offset + range.end));
      info.replaced = 1;
      return info;
    }
    let (info, found) = search::locate(&re, text, selected, action);
    if action != Action::Count
      && let Some(range) = found
    {
      self.select(offset + range.start..offset + range.end);
    }
    info
  }
}

fn report(result: io::Result<bool>) -> i32 {
  match result {
    Ok(bom) => i32::from(bom),
    Err(e) => {
      let error = CString::new(e.to_string().replace('\0', " ")).unwrap();
      unsafe { codit_error(error.as_ptr()) };
      -1
    }
  }
}

// All native callers pass live, NUL-terminated UTF-8 strings.
#[unsafe(no_mangle)]
unsafe extern "C" fn codit_file(
  view: *mut c_void,
  path: *const c_char,
  save: bool,
  bom: bool,
) -> i32 {
  let editor = Editor(view);
  let Ok(path) = unsafe { CStr::from_ptr(path) }.to_str() else {
    return report(Err(io::Error::other("文件路径不是有效的 UTF-8")));
  };
  if save {
    match document::write(Path::new(path), &editor.text(), bom) {
      Err(e) if e.raw_os_error() == Some(libc::ECANCELED) => -1,
      result => report(result.map(|_| bom)),
    }
  } else if path.is_empty() {
    editor.load(c"");
    0
  } else {
    match document::read(Path::new(path)) {
      Ok(document::Document::Text { text, bom }) => {
        editor.load(&text);
        i32::from(bom)
      }
      Ok(document::Document::Unsupported) => -2, // CODIT_UNSUPPORTED in editor.h
      Err(error) => report(Err(error)),
    }
  }
}

#[unsafe(no_mangle)]
unsafe extern "C" fn codit_search(
  view: *mut c_void,
  action: Action,
  query: *const c_char,
  replace: *const c_char,
  options: Options,
  start: usize,
  end: usize,
) -> ResultInfo {
  let query = unsafe { CStr::from_ptr(query) }
    .to_str()
    .unwrap_or_default();
  let replacement = unsafe { CStr::from_ptr(replace) }
    .to_str()
    .unwrap_or_default();
  Editor(view).search(action, query, replacement, options, start..end)
}
