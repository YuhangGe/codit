use std::{
  collections::HashMap,
  env, fs,
  path::{Path, PathBuf},
  process::Command,
};

fn run(command: &mut Command) {
  let status = command
    .status()
    .unwrap_or_else(|e| panic!("{command:?}: {e}"));
  assert!(status.success(), "{command:?} exited with {status}");
}

// Apply the macOS patches to build copies so vendor/ matches the upstream sources.
fn patched_sources(sci: &Path, out: &Path) -> HashMap<PathBuf, PathBuf> {
  let mut copies = HashMap::new();
  let staged = out.join("scintilla");
  for file in [
    "src/Editor.cxx",
    "cocoa/PlatCocoa.mm",
    "cocoa/ScintillaView.mm",
    "cocoa/ScintillaCocoa.mm",
  ] {
    let dst = staged.join(file);
    fs::create_dir_all(dst.parent().unwrap()).unwrap();
    let src = sci.join(file);
    fs::copy(&src, &dst).unwrap();
    copies.insert(src, dst);
  }
  for patch in [
    "native/scintilla-scroll.patch",
    "native/scintilla-colors.patch",
  ] {
    run(
      Command::new("/usr/bin/patch")
        .args(["-f", "-s", "-F0", "-p1", "-d"])
        .arg(&staged)
        .arg("-i")
        .arg(fs::canonicalize(patch).unwrap()),
    );
  }
  copies
}

fn sources(
  build: &mut cc::Build,
  dir: &Path,
  extension: &str,
  patched: &HashMap<PathBuf, PathBuf>,
) {
  for file in fs::read_dir(dir).unwrap() {
    let path = file.unwrap().path();
    if path.extension().is_some_and(|ext| ext == extension) {
      build.file(patched.get(&path).unwrap_or(&path));
    }
  }
}

fn main() {
  assert_eq!(
    env::var("CARGO_CFG_TARGET_OS").unwrap(),
    "macos",
    "Only the macOS window is implemented"
  );
  println!("cargo:rerun-if-changed=native");
  println!("cargo:rerun-if-changed=tests/appkit.inc");
  let out = PathBuf::from(env::var_os("OUT_DIR").unwrap());
  let sci = Path::new("vendor/scintilla");
  let lex = Path::new("vendor/lexilla");
  println!("cargo:rerun-if-changed=vendor/scintilla");
  println!("cargo:rerun-if-changed=vendor/lexilla");

  // Keep message IDs in sync with the exact Scintilla headers we compile.
  let header = fs::read_to_string(sci.join("include/Scintilla.h")).unwrap();
  let mut bindings = String::new();
  for line in header.lines() {
    if let ["#define", name, value] = line.split_whitespace().collect::<Vec<_>>().as_slice()
      && name.starts_with("SCI_")
      && value.parse::<u32>().is_ok()
    {
      bindings.push_str(&format!("pub const {name}: u32 = {value};\n"));
    }
  }
  fs::write(out.join("messages.rs"), bindings).unwrap();

  let mut build = cc::Build::new();
  build
    .cpp(true)
    .std("c++20")
    .define("NDEBUG", None)
    .include(sci.join("include"))
    .include(sci.join("src"))
    .include(lex.join("include"))
    .include(lex.join("lexlib"))
    .include("native");
  let mut upstream = build.clone();
  if env::var("PROFILE").unwrap() == "debug" {
    build.define("CODIT_DEBUG", None);
  }
  upstream.warnings(false);
  let patched = patched_sources(sci, &out);
  sources(&mut upstream, &sci.join("src"), "cxx", &patched);
  sources(&mut upstream, &lex.join("lexlib"), "cxx", &patched);
  for name in [
    "Rust", "Python", "CPP", "Dart", "JSON", "TOML", "YAML", "Props", "Bash", "HTML", "CSS", "SQL",
    "Markdown",
  ] {
    upstream.file(lex.join(format!("lexers/Lex{name}.cxx")));
  }
  let mut cocoa = build.clone();
  cocoa.warnings(false).flag("-fobjc-arc");
  cocoa.include(sci.join("cocoa"));
  sources(&mut cocoa, &sci.join("cocoa"), "mm", &patched);
  build
    .include(sci.join("cocoa"))
    .flag("-fobjc-arc")
    .file("native/macos.mm")
    .file("native/authorized_open.mm")
    .file("native/file_tree.mm")
    .file("native/markdown.mm");
  build.file("native/highlight.cpp").compile("codit");
  cocoa.compile("cocoa");
  upstream.compile("editor");
  for lib in [
    "Cocoa",
    "Security",
    "CoreServices",
    "QuartzCore",
    "CoreText",
    "CoreGraphics",
    "ImageIO",
  ] {
    println!("cargo:rustc-link-lib=framework={lib}");
  }
}
