use regex::{Captures, Regex, RegexBuilder};
use std::ops::Range;

// Keep these values and layouts in sync with native/editor.h.
#[repr(i32)]
#[derive(Clone, Copy, PartialEq)]
pub enum Action {
  Next,
  Previous,
  Replace,
  ReplaceAll,
  Preview,
  Count,
}

#[repr(C)]
#[derive(Default, Clone, Copy)]
pub struct Options {
  pub match_case: bool,
  pub whole_word: bool,
  pub regex: bool,
  pub preserve_case: bool,
}

#[repr(C)]
#[derive(Default, Debug, PartialEq)]
pub struct ResultInfo {
  pub total: isize,
  pub index: usize,
  pub replaced: usize,
}

impl Options {
  pub fn compile(self, query: &str, crlf: bool) -> Result<Regex, regex::Error> {
    let mut pattern = if self.regex {
      query.to_owned()
    } else {
      regex::escape(query)
    };
    if self.whole_word {
      pattern = format!(r"\b(?:{pattern})\b");
    }
    RegexBuilder::new(&pattern)
      .case_insensitive(!self.match_case)
      .multi_line(true)
      .crlf(crlf)
      .build()
  }

  pub fn replacement(self, caps: &Captures, template: &str, eol: &str) -> String {
    let mut output = if self.regex {
      expand(caps, template, eol)
    } else {
      template.to_owned()
    };
    if self.preserve_case {
      let matched = &caps[0];
      if matched.chars().any(char::is_uppercase) && !matched.chars().any(char::is_lowercase) {
        output = output.to_uppercase();
      } else if matched.chars().any(char::is_lowercase) && !matched.chars().any(char::is_uppercase)
      {
        output = output.to_lowercase();
      } else if matched.starts_with(char::is_uppercase)
        && let Some(first) = output.chars().next()
      {
        output.replace_range(..first.len_utf8(), &first.to_uppercase().to_string());
      }
    }
    output
  }
}

// Parse $1suffix as capture 1 followed by "suffix". Escapes apply only to
// the template, never to text copied from the document.
fn expand(caps: &Captures, template: &str, eol: &str) -> String {
  let mut out = String::new();
  let mut chars = template.chars().peekable();
  while let Some(ch) = chars.next() {
    match (ch, chars.peek().copied()) {
      ('$', Some('$')) => {
        chars.next();
        out.push('$');
      }
      ('$', Some('0'..='9')) => {
        let mut index: usize = 0;
        while let Some(digit) = chars.peek().and_then(|c| c.to_digit(10)) {
          index = index.saturating_mul(10).saturating_add(digit as usize);
          chars.next();
        }
        if let Some(m) = caps.get(index) {
          out.push_str(m.as_str());
        }
      }
      ('\\', Some('n')) => {
        chars.next();
        out.push_str(eol);
      }
      ('\\', Some('t')) => {
        chars.next();
        out.push('\t');
      }
      ('\\', Some('\\')) => {
        chars.next();
        out.push('\\');
      }
      _ => out.push(ch),
    }
  }
  out
}

// Scan once without retaining a list of every match. A fresh preview includes
// the caret, while explicit navigation skips an already selected empty match.
pub fn locate(
  re: &Regex,
  text: &str,
  selected: Range<usize>,
  action: Action,
) -> (ResultInfo, Option<Range<usize>>) {
  let mut info = ResultInfo::default();
  let mut fallback = None;
  let mut target = None;
  for (i, m) in re.find_iter(text).enumerate() {
    info.total += 1;
    let hit = (i + 1, m.range());
    if action == Action::Previous {
      if m.end() <= selected.start && m.range() != selected {
        target = Some(hit.clone());
      }
      fallback = Some(hit);
    } else {
      let eligible = match action {
        Action::Preview => m.start() >= selected.start,
        Action::Count => m.range() == selected,
        _ => m.start() >= selected.end && m.range() != selected,
      };
      if fallback.is_none() && action != Action::Count {
        fallback = Some(hit.clone());
      }
      if eligible && target.is_none() {
        target = Some(hit);
      }
    }
  }
  let found = target.or(fallback).map(|(index, range)| {
    info.index = index;
    range
  });
  (info, found)
}

#[cfg(test)]
mod tests {
  use super::*;

  const REGEX: Options = Options {
    regex: true,
    match_case: false,
    whole_word: false,
    preserve_case: false,
  };

  #[test]
  fn capture_groups_and_escapes() {
    let re = REGEX.compile(r"(你好)-(\d+)", false).unwrap();
    let caps = re.captures("你好-12").unwrap();
    assert_eq!(
      REGEX.replacement(&caps, r"$2abc\t$1\n$$ $0 \\n", "\r\n"),
      "12abc\t你好\r\n$ 你好-12 \\n"
    );
    assert_eq!(
      Options::default().replacement(&caps, r"$1\n", "\n"),
      r"$1\n"
    );
    assert!(REGEX.compile("[", false).is_err());
  }

  #[test]
  fn literal_and_whole_word() {
    let options = Options {
      whole_word: true,
      preserve_case: true,
      ..Options::default()
    };
    let re = options.compile("a.b", false).unwrap();
    let output: Vec<_> = re
      .captures_iter("a.b axb xa.b A.B A.b")
      .map(|caps| options.replacement(&caps, "hello", "\n"))
      .collect();
    assert_eq!(output, ["hello", "HELLO", "Hello"]);
  }

  #[test]
  fn zero_width_navigation_wraps_at_unicode_boundaries() {
    let re = REGEX.compile("^", true).unwrap();
    let s = "你\r\nβ";
    let (info, range) = locate(&re, s, 0..0, Action::Preview);
    assert_eq!((info.index, info.total, range), (1, 2, Some(0..0)));
    assert_eq!(locate(&re, s, 0..0, Action::Next).1, Some(5..5));
    assert_eq!(locate(&re, s, 5..5, Action::Next).1, Some(0..0));
    assert_eq!(locate(&re, s, 0..0, Action::Previous).1, Some(5..5));
    assert_eq!(locate(&re, s, 5..5, Action::Previous).1, Some(0..0));
  }
}
