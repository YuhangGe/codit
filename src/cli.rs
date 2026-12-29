//! The CLI link and the GUI share the packaged executable. Only an invocation
//! through the lowercase "codit" command delegates to Launch Services.
use std::{
  env,
  ffi::OsStr,
  io,
  os::unix::process::CommandExt,
  path::{Path, PathBuf},
  process::Command,
};

fn bundle(invocation: &OsStr, executable: &Path) -> Option<PathBuf> {
  if Path::new(invocation).file_name()? != "codit" || !executable.ends_with("Contents/MacOS/Codit")
  {
    return None;
  }
  let app = executable.ancestors().nth(3)?;
  (app.extension()? == "app").then(|| app.to_owned())
}

pub fn launch() -> io::Result<bool> {
  let mut args = env::args_os();
  let Some(invocation) = args.next() else {
    return Ok(false);
  };
  let Some(app) = bundle(&invocation, &env::current_exe()?.canonicalize()?) else {
    return Ok(false);
  };
  let mut open = Command::new("/usr/bin/open");
  open.arg("-a").arg(app);
  let mut options = true;
  let mut directory = false;
  for arg in args {
    if options && arg == "--" {
      options = false;
      continue;
    }
    if options && (arg == "-h" || arg == "--help") {
      println!(
        "用法：codit [目录] [文件 …]\n指定目录时新开窗口，只传文件时复用当前窗口。\n示例：codit . src/main.rs README.md"
      );
      return Ok(true);
    }
    if options && (arg == "--version" || arg == "-v") {
      println!("Codit {}", env!("CARGO_PKG_VERSION"));
      return Ok(true);
    }
    // Absolute paths also keep filenames like "--args" away from open's option parser.
    let path = std::path::absolute(&arg)?;
    let metadata = path
      .metadata()
      .map_err(|e| io::Error::new(e.kind(), format!("{}：{e}", path.display())))?;
    if metadata.is_dir() {
      if directory {
        return Err(io::Error::other(
          "每次只能打开一个目录，可以同时指定多个文件",
        ));
      }
      directory = true;
    }
    open.arg(path);
  }
  Err(open.exec())
}

// Finder's environment may lack entries added in .zprofile or .zshrc.
// Probe the user's interactive login shell only during installation, off the UI thread.
fn shell_path() -> std::ffi::OsString {
  use std::{
    io::{Read, Seek},
    os::unix::ffi::OsStringExt,
    process::Stdio,
    time::{Duration, Instant},
  };
  fn probe() -> io::Result<Vec<u8>> {
    let mut output = tempfile::tempfile()?;
    let mut child = Command::new(env::var_os("SHELL").unwrap_or_else(|| "/bin/zsh".into()))
      .args(["-ilc", "exec /usr/bin/printenv PATH"])
      .stdin(Stdio::null())
      .stdout(output.try_clone()?)
      .stderr(Stdio::null())
      .spawn()?;
    let start = Instant::now();
    while child.try_wait()?.is_none() {
      if start.elapsed() > Duration::from_secs(3) {
        let _ = child.kill();
        let _ = child.wait();
        return Err(io::ErrorKind::TimedOut.into());
      }
      std::thread::sleep(Duration::from_millis(30));
    }
    if !child.wait()?.success() {
      return Err(io::Error::other("shell unavailable"));
    }
    output.rewind()?;
    let mut bytes = Vec::new();
    output.take(1024 * 1024).read_to_end(&mut bytes)?;
    Ok(bytes)
  }
  if let Ok(bytes) = probe()
    && let Some(line) = bytes.split(|b| *b == b'\n').rfind(|line| !line.is_empty())
  {
    return std::ffi::OsString::from_vec(line.to_vec());
  }
  env::var_os("PATH").unwrap_or_default()
}

const SYSTEM: &str = "/usr/local/bin/codit";

// The privileged command only touches this fixed pathname. Pass paths as
// arguments and have AppleScript quote them, even for spaces or apostrophes.
fn privileged(exe: &Path, install: bool) -> io::Result<()> {
  let script = r#"on run argv
        set targetPath to quoted form of (item 1 of argv)
        if item 2 of argv is "install" then
            set cmd to "/bin/mkdir -p /usr/local/bin && test ! -e /usr/local/bin/codit && /bin/ln -sh " & targetPath & " /usr/local/bin/codit"
        else
            set cmd to "test \"$(/usr/bin/readlink /usr/local/bin/codit)\" = " & targetPath & " && /bin/unlink /usr/local/bin/codit"
        end if
        try
            do shell script cmd with administrator privileges
        on error number -128
            return "cancelled"
        end try
    end run"#;
  let out = Command::new("/usr/bin/osascript")
    .args(["-e", script])
    .arg(exe)
    .arg(if install { "install" } else { "remove" })
    .output()?;
  if out.stdout.starts_with(b"cancelled") {
    return Err(io::Error::new(io::ErrorKind::Interrupted, "已取消"));
  }
  if !out.status.success() {
    return Err(io::Error::other(
      String::from_utf8_lossy(&out.stderr).trim().to_owned(),
    ));
  }
  Ok(())
}

fn change_link(link: &Path, exe: &Path, install: bool) -> io::Result<()> {
  let result = if install {
    std::fs::create_dir_all(link.parent().unwrap())
      .and_then(|()| std::os::unix::fs::symlink(exe, link))
  } else if std::fs::read_link(link).is_ok_and(|target| target == exe) {
    std::fs::remove_file(link)
  } else {
    return Err(io::Error::other("目标不是当前 Codit 的链接，已保留"));
  };
  match result {
    Err(e) if link == Path::new(SYSTEM) && e.kind() == io::ErrorKind::PermissionDenied => {
      privileged(exe, install)
    }
    other => other,
  }
}

fn configure(
  exe: &Path,
  local: &Path,
  system: &Path,
  path: &OsStr,
  install: bool,
) -> io::Result<PathBuf> {
  if !install {
    for link in [local, system] {
      if std::fs::read_link(link).is_ok_and(|target| target == exe) {
        change_link(link, exe, false)?;
        return Ok(link.to_owned());
      }
    }
    return Err(io::Error::other("未找到当前 Codit 安装的命令行工具"));
  }
  let on_path =
    |link: &Path| env::split_paths(path).any(|dir| Some(dir.as_path()) == link.parent());
  let try_install = |link: &Path| {
    if let Ok(target) = std::fs::read_link(link) {
      if target == exe {
        return Ok(());
      }
      // Repair a dangling Codit link after the app has been moved.
      if target.is_absolute()
        && bundle(OsStr::new("codit"), &target).is_some()
        && !target.try_exists()?
      {
        change_link(link, &target, false)?;
      }
    }
    if link.symlink_metadata().is_ok() {
      return Err(io::ErrorKind::AlreadyExists.into());
    }
    change_link(link, exe, true)
  };
  if on_path(local) || !on_path(system) {
    match try_install(local) {
      Ok(()) => return Ok(local.to_owned()),
      Err(e) if local.symlink_metadata().is_ok() || !on_path(system) => {
        return Err(e);
      }
      Err(_) => {}
    }
  }
  try_install(system)?;
  Ok(system.to_owned())
}

fn manage(install: bool) -> io::Result<String> {
  let exe = env::current_exe()?.canonicalize()?;
  if bundle(OsStr::new("codit"), &exe).is_none() {
    return Err(io::Error::other(
      "请从打包后的 Codit.app 中安装或卸载命令行工具",
    ));
  }
  let local = env::home_dir()
    .ok_or_else(|| io::Error::other("无法定位用户目录"))?
    .join(".local/bin/codit");
  let path = if install {
    shell_path()
  } else {
    Default::default()
  };
  let link = configure(&exe, &local, Path::new(SYSTEM), &path, install)?;
  if !install {
    return Ok(format!("已移除 {}", link.display()));
  }
  let hint = if env::split_paths(&path).any(|dir| Some(dir.as_path()) == link.parent()) {
    "在终端运行 codit . 可打开当前目录，运行 codit README.md 可打开文件。"
  } else {
    "请将 ~/.local/bin 加入终端 PATH。zsh 和 bash 可在启动文件中添加\nexport PATH=\"$HOME/.local/bin:$PATH\""
  };
  Ok(format!("已安装到 {}\n\n{hint}", link.display()))
}

#[unsafe(no_mangle)]
extern "C" fn codit_manage_cli(
  install: bool,
  report: extern "C" fn(bool, *const std::ffi::c_char),
) {
  let result = manage(install);
  let ok = result.is_ok();
  let message = match result {
    Ok(message) => message,
    Err(e) if e.kind() == io::ErrorKind::Interrupted => String::new(),
    Err(e) if e.kind() == io::ErrorKind::AlreadyExists => {
      "安装位置已有同名文件，未覆盖。请在终端用 type -a codit 检查。".into()
    }
    Err(e) => e.to_string(),
  };
  let message = std::ffi::CString::new(message.replace('\0', " ")).unwrap();
  report(ok, message.as_ptr());
}

#[cfg(test)]
mod tests {
  use super::*;

  #[test]
  fn packaged_link_only() {
    let exe = Path::new("/Applications/测试 Codit.app/Contents/MacOS/Codit");
    assert_eq!(
      bundle(OsStr::new("/usr/local/bin/codit"), exe),
      Some(PathBuf::from("/Applications/测试 Codit.app"))
    );
    assert_eq!(bundle(exe.as_os_str(), exe), None);
    assert_eq!(
      bundle(OsStr::new("codit"), Path::new("/tmp/target/debug/codit")),
      None
    );
  }

  #[test]
  fn prefer_local_and_repair_after_move() {
    let dir = tempfile::tempdir().unwrap();
    let local = dir.path().join(".local/bin/codit");
    let system = dir.path().join("usr/local/bin/codit");
    let path = env::join_paths([system.parent().unwrap(), local.parent().unwrap()]).unwrap();
    let exe = dir.path().join("测试 Codit.app/Contents/MacOS/Codit");
    let moved = dir.path().join("Other Codit.app/Contents/MacOS/Codit");
    for app in [&exe, &exe, &moved] {
      assert_eq!(configure(app, &local, &system, &path, true).unwrap(), local);
      assert_eq!(std::fs::read_link(&local).unwrap(), *app);
    }
    assert!(!system.is_symlink());
    assert_eq!(
      configure(&moved, &local, &system, &path, false).unwrap(),
      local
    );
    assert!(!local.is_symlink());
  }

  #[test]
  fn fallback_and_conflicts() {
    let dir = tempfile::tempdir().unwrap();
    let local = dir.path().join("local/codit");
    let system = dir.path().join("system/codit");
    let exe = dir.path().join("Codit.app/Contents/MacOS/Codit");
    let path = env::join_paths([local.parent().unwrap(), system.parent().unwrap()]).unwrap();
    let sys_only = system.parent().unwrap().as_os_str();
    assert_eq!(
      configure(&exe, &local, &system, sys_only, true).unwrap(),
      system
    );
    configure(&exe, &local, &system, sys_only, false).unwrap();
    std::fs::write(local.parent().unwrap(), "blocked").unwrap();
    assert_eq!(
      configure(&exe, &local, &system, &path, true).unwrap(),
      system
    );
    configure(&exe, &local, &system, &path, false).unwrap();
    std::fs::write(&system, "existing").unwrap();
    for install in [true, false] {
      assert!(configure(&exe, &local, &system, sys_only, install).is_err());
      assert_eq!(std::fs::read_to_string(&system).unwrap(), "existing");
    }
    let other = dir.path().join("other");
    std::os::unix::fs::symlink("other-tool", &other).unwrap();
    assert!(configure(&exe, &other, &system, OsStr::new(""), true).is_err());
    assert_eq!(std::fs::read_link(other).unwrap(), Path::new("other-tool"));
  }
}
