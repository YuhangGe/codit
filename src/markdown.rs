//! Convert Markdown to styled runs. Bytes passed to the native sink are valid
//! only until it returns. Returning false cancels an obsolete render.
use pulldown_cmark::{Event, Options, Parser, Tag, TagEnd};
use std::ffi::c_void;

#[derive(Clone, Copy, Default)]
#[repr(C)]
struct Style {
  heading: u8,
  indent: u8,
  bold: bool,
  italic: bool,
  strike: bool,
  code: bool,
  block: bool,
  quote: bool,
  image: bool,
  columns: u32,
  row: u32,
  column: u32,
}

fn render(source: &str, mut emit: impl FnMut(&str, Style, &str) -> bool) {
  let options = Options::ENABLE_TABLES | Options::ENABLE_STRIKETHROUGH | Options::ENABLE_TASKLISTS;
  let mut events = Parser::new_ext(source, options).peekable();
  let mut style = Style::default();
  let mut parents = Vec::new();
  let mut lists = Vec::new();
  let mut link = None;
  let mut line_start = true;
  macro_rules! write_run {
    ($text:expr) => {{
      let text: &str = $text;
      if !text.is_empty() {
        if !emit(text, style, link.as_deref().unwrap_or("")) {
          return;
        }
        line_start = text.ends_with('\n');
      }
    }};
  }
  while let Some(event) = events.next() {
    match event {
      Event::Start(Tag::Image { dest_url, .. }) => {
        let mut alt = String::new();
        let mut depth = 1;
        for part in events.by_ref() {
          match part {
            Event::Start(Tag::Image { .. }) => depth += 1,
            Event::End(TagEnd::Image) => {
              depth -= 1;
              if depth == 0 {
                break;
              }
            }
            Event::Text(s) | Event::Code(s) => alt.push_str(&s),
            _ => {}
          }
        }
        if !emit(
          &alt,
          Style {
            image: true,
            ..style
          },
          &dest_url,
        ) {
          return;
        }
        line_start = false;
      }
      Event::Start(tag) => {
        parents.push(style);
        match tag {
          Tag::Heading { level, .. } => style.heading = level as u8,
          Tag::Strong => style.bold = true,
          Tag::Emphasis => style.italic = true,
          Tag::Strikethrough => style.strike = true,
          Tag::CodeBlock(_) => style.block = true,
          Tag::BlockQuote(_) => style.quote = true,
          Tag::Link { dest_url, .. } => link = Some(dest_url),
          Tag::List(start) => {
            if !line_start {
              write_run!("\n");
            }
            lists.push(start);
            style.indent = lists.len().min(12) as u8;
          }
          Tag::Item => {
            if let Some(Some(next)) = lists.last_mut() {
              write_run!(&format!("{next}.  "));
              *next += 1;
            } else if !matches!(events.peek(), Some(Event::TaskListMarker(_))) {
              write_run!("•  ");
            }
          }
          Tag::Table(columns) => style.columns = columns.len() as u32,
          Tag::TableHead => style.bold = true,
          _ => {}
        }
      }
      Event::End(tag) => {
        if matches!(
          tag,
          TagEnd::Paragraph | TagEnd::Heading(_) | TagEnd::Item | TagEnd::CodeBlock
        ) && !line_start
          || tag == TagEnd::TableCell
        {
          write_run!("\n");
        }
        style = parents.pop().unwrap();
        match tag {
          TagEnd::List(_) => {
            lists.pop();
          }
          TagEnd::Link => link = None,
          TagEnd::TableHead | TagEnd::TableRow => style.row += 1,
          TagEnd::TableCell => style.column += 1,
          _ => {}
        }
      }
      Event::Text(text) => write_run!(&text),
      Event::Code(text) => {
        style.code = true;
        write_run!(&text);
        style.code = false;
      }
      Event::SoftBreak => write_run!(" "),
      Event::HardBreak => write_run!("\n"),
      Event::Rule => write_run!("────────────────────\n"),
      Event::TaskListMarker(done) => write_run!(if done { "☑  " } else { "☐  " }),
      _ => {} // Never evaluate embedded HTML.
    }
  }
}

type Sink = extern "C" fn(*mut c_void, *const u8, usize, Style, *const u8, usize) -> bool;

#[unsafe(no_mangle)]
unsafe extern "C" fn codit_markdown(data: *const u8, len: usize, context: *mut c_void, sink: Sink) {
  if len == 0 {
    return;
  }
  let bytes = unsafe { std::slice::from_raw_parts(data, len) };
  if let Ok(source) = std::str::from_utf8(bytes) {
    render(source, |s, style, url| {
      sink(context, s.as_ptr(), s.len(), style, url.as_ptr(), url.len())
    });
  }
}

#[cfg(test)]
mod tests {
  use super::*;

  #[test]
  fn nesting_links_images_and_code() {
    let mut runs = vec![];
    render(
      "# 标题\n\n**bold *nested*** [site](https://example.org) ![alt](x.png)\n\n```\n<x>\n```\n",
      |s, style, url| {
        runs.push((s.to_owned(), style, url.to_owned()));
        true
      },
    );
    assert!(runs.iter().any(|(s, st, _)| s == "标题" && st.heading == 1));
    assert!(
      runs
        .iter()
        .any(|(s, st, _)| s == "nested" && st.bold && st.italic)
    );
    assert!(
      runs
        .iter()
        .any(|(s, st, url)| s == "site" && !st.bold && url == "https://example.org")
    );
    assert!(
      runs
        .iter()
        .any(|(s, st, url)| s == "alt" && st.image && url == "x.png")
    );
    assert!(runs.iter().any(|(s, st, _)| s.contains("<x>") && st.block));
  }

  #[test]
  fn table_cells_and_cancel() {
    let mut cells = vec![];
    render("a|b\n---|---\nc|d\n\nignored", |s, st, _| {
      assert_eq!(st.columns, 2);
      if s != "\n" {
        cells.push((st.row, st.column, st.bold));
      }
      cells.len() < 4
    });
    assert_eq!(
      cells,
      [(0, 0, true), (0, 1, true), (1, 0, false), (1, 1, false)]
    );
  }
}
