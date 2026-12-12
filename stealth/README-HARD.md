# 硬删版（分支 `stealth-hard`）说明

`stealth-hard` = `stealth`（软版，全部改动都在）+ 本文件的物理删除。
基线：fork `slj99/rustdesk` = 上游 `rustdesk/rustdesk` master `3f009d1`（v1.5.5）。

一句话区别：

| | 软版 `stealth` | 硬版 `stealth-hard` |
|---|---|---|
| 做法 | 运行时闸门（`src/stealth.rs` 判定 + `--features stealth`） | 闸门仍在，另把用不上的代码/资源/依赖**铲出源码树** |
| 可回退 | `--features` 不加 `stealth` 就是原版 | 要靠 git 恢复文件 |
| 产物里 | 仍有 sciter UI（flutter 版不编）、托盘、白板代码与品牌图标 | 没有 sciter UI、没有托盘、没有白板、品牌图标是透明占位 |
| 风险 | 零（不动结构） | 删多了会编不过 / 少功能（下面每项都给了依据） |

被控端功能（会话、文件传输、端口转发、权限模型、TCP 穿透 + 中继）**保持不变**：只删「能静态证明无引用」的东西。

补丁（相对 `master`，两个 commit）：

- `E:\work\rustdesk-stealth-hard.patch` — `git apply --binary`（不含 commit 信息）
- `E:\work\0001-…patch` + `E:\work\0002-…patch` — `git am`（依次打上）

---

## 0. 编译

```powershell
# Windows（rust+MSVC、VCPKG_ROOT、flutter SDK）
powershell -ExecutionPolicy Bypass -File stealth\build-hard-windows.ps1 `
  -App DeskRelay -Org com.deskrelay -PortBase 22116 -Docs none `
  -Server rs.example.com -Key '<pubkey>' -Api https://api.example.com -Relay 1.2.3.4:21117
# 只要 rust 库（跳过 flutter runner，做静态自查用）：加 -SkipFlutter
# 关掉隐密（先验证被控端功能）：加 -NoStealth
# 身份参数（-App/-Org/-PortBase/-Docs）与软版同一个入口 stealth\identity-env.ps1，见 §9.4
```

```bash
# Linux
cargo build --release --lib --features flutter,hwcodec,stealth
cd flutter && flutter build linux --release
# Android / iOS：跟软版一样（flutter build apk / 见 docs/build）
# 注意：这条分支上 libs/hbb_common 是**树内目录**（不再是子模块，2026-12-12 起与软版一致），
# 不需要也不要 `git submodule update`；见 §9。
```

三个必须知道的编译期差异：

1. **没有 `inline` feature 了**（`Cargo.toml [features]`）。上游 CI 的 sciter 流水线跑不了：
   `--features inline,vram,hwcodec --release --bins`（`.github/workflows/flutter-build.yml:738`，
   job `build-for-windows-sciter`:634、`build-rustdesk-linux-sciter`:2802，还会跑
   `python3 res/inline-sciter.py`:734）在这个分支上是**无效 job**；本分支只走 flutter job。
2. **`default = ["use_dasp", "flutter"]`**（原来是 `["use_dasp"]`）：sciter 版 `main()` 已删，
   不带 `--features flutter` 的可执行没有 UI 分支。`cargo build --no-default-features` 想编
   非 flutter 版的话，自己补 `--features flutter` 或按上面 job 那样只编 `--lib`。
3. **`Cargo.lock` 已随本分支刷新**（删掉的 18 个 crate 及其传递依赖已在同一个 commit 里从 lock 中去掉）。
   所以 `build-hard-windows.ps1` 与 CI 都带 `--locked`；你自己改 `Cargo.toml` 时去掉 `--locked`
   让 cargo 重写 lock，再把新 lock 提交上去。

首次授权 / 中继预定义 / Android 亮屏唤起：全部与软版相同，见 `stealth/README.md`（§1.1、§5.1）。

### 0.1 GitHub Actions 出各平台测试包

`.github/workflows/stealth-build.yml`（与软版同一份文件）在 **Actions → Stealth Build → Run workflow** 里手动触发；**在 `stealth-hard` 分支上触发即硬版**（文件靠分支名分辨变体，产物名前缀 `stealth-hard-…`）。各平台产物与取用步骤见 `stealth/README.md` §6.1。

本分支相关的几点：

1. `strip-brand` 开关对硬版无效（品牌资源在树内已是空白，见 §3），工作流按变体自动跳过。
2. 硬版多一步冒烟（linux job 里，`if: env.VARIANT == 'hard'`）：`cargo check --locked --bins --features stealth` —— 证明 `rustdesk` / `service` / `naming` 三个 bin target 在 UI/托盘/白板源码被删之后仍然编得过（deb 的 systemd 单元和 macOS app bundle 直接执行它们）。
   它必须排在「把 `crate-type` sed 成 `cdylib`」之前：cdylib-only 之后 bin target 没有 rlib 可链，失败原因就是假的。默认 feature 保持打开（本分支 `default = ["use_dasp","flutter"]`，`flutter` 已在里面）。
3. 上游的 sciter job 在本分支无效（§0 差异 1），但只有 `master` push / PR / tag 会触发它们，推这两个分支不会跑。

---

## 1. 物理删除清单（源码）

「依据」列指 master 的行号；「影响」列指删掉后现场能感觉到的差别。

| 删除 | 原来在哪（master） | 依据 | 影响 |
|---|---|---|---|
| `src/ui.rs`（878 行）+ `src/ui/**`（26 个文件：`ui.rs`/`cm.rs`/`remote.rs` + `.tis/.css/.html`） | `src/lib.rs:26-31` | flutter 构建下上游本来就不编：`#[cfg(not(any(android, ios, feature="flutter")))] pub mod ui;` | 没有 sciter 窗口（`--connect`/`--cm`/文件对话框的 sciter 版）、`res/inline-sciter.py` 那条产物线消失 |
| `src/tray.rs` | `src/lib.rs:57-58`（`#[cfg(not(any(android, ios)))] mod tray;`） | 只有它注册托盘/菜单栏；`--tray` 分支与自动拉起都改了 | Windows 托盘图标、macOS 菜单栏图标彻底消失（不是隐藏） |
| `src/whiteboard/**`（7 文件） | `src/lib.rs:60-61` | 只被 `--whiteboard` 与 `show_my_cursor` 用 | 被控端不再画「对方光标 + 名字」浮层（浮层本来就是白板和光标共用窗口） |
| `src/platform/delegate.rs`（macOS） | `src/platform/mod.rs:17-18` | 唯一引用者是 `src/platform/macos.rs` 里对 delegate 的注册（随 flutter 走 App 侧） | macOS 的 Apple Event（`rustdesk://` uni-link）接收器没了；隐密模式默认本来就拒绝主动连出 |
| `src/ui_session_interface.rs::get_chatbox()` | `:691-697`（`#[cfg(not(feature="flutter"))]`，内部只有 `feature="inline"` 才非空） | sciter-only | flutter 聊天不受影响 |
| `src/client/file_trait.rs::read_dir() -> sciter::Value` | `:34-49` | 同函数在 flutter 侧由 `read_dir_jobs`/`FileJobDone` 承担（`src/flutter.rs:797` `make_fd_flutter`） | 文件传输功能不变 |
| `src/keyboard.rs` 的 `use crate::ui::CUR_SESSION` + 3 处 `not(flutter)` 分支 | `:5-6`、`550-560`、`1092-1112` | flutter 版走 `flutter::get_cur_session()`（保留） | 键盘模式/按键投递走 flutter 路径 |
| `Data::Whiteboard` IPC 变体 | `src/ipc.rs:529-530` | 只有 `src/whiteboard/server.rs` 发、`src/tray.rs` 收 | 服务端与 CM 之间的 IPC 消息类型少一个（新老进程混用无影响：不会有人发它） |
| `show_my_cursor` 的白板注册/注销 + 不支持提示 MessageBox | `src/server/connection.rs:5294-5341`、断开清理 `:7322-7326` | 白板已删；标志位保留（协议/选项不变） | 客户端勾「显示我的光标」不会报错，只是被控端不显示 |
| `handle_mouse_show_cursor_()` 函数体 | `src/server/input_service.rs:1474-1524` | 白板更新没了 | 同上；调用点的权限/相对鼠标逻辑不动 |
| `--server`（macOS）里 `tray::start_tray()` + linux 的 `pkill --tray`/`run_me --tray`；空参数自动拉 `--tray` 的整块 | `src/core_main.rs:111-129`、`--server` 分支 | 托盘已删 | 不会多出托盘进程 |
| 安装/更新结果的 Windows Toast（2 处） | `src/core_main.rs:277`、`309`（`use tauri_winrt_notification`） | 依赖被删 | 结果只写日志 |
| `handle_service_control()`（Rust）+ `windows.cc` 的 `#ifdef RUSTDESK_SCITER run_service_control` | `src/platform/windows.rs:4066-4084`、`src/platform/windows.cc:18-33`、`build.rs`（`RUSTDESK_SCITER` define） | 那是给**非 flutter** exe 用的桥；flutter runner 自己处理 `--service-control`（`flutter/windows/runner/service_control.h:159`） | flutter exe 的服务控制照常（`--service-control start/stop/...`） |
| `build_manifest()` + `RUSTDESK_ICON` | `build.rs:30-52`（fn）、`:96`（调用） | `winres` 依赖删了；flutter 版资源在 `Runner.rc` | 见 §3 |
| `--tray`、`--whiteboard` 的实现 | `src/core_main.rs` 对应分支 | 模块没了 | **参数保留为 no-op**（打一行日志就退出）：平台层仍会 spawn 它们，比如 `src/platform/macos.rs:1991` 的进程判断、`src/platform/gtk_sudo.rs:45` 的 `--tray` 识别、linux `~/.config/autostart` 清理（`src/platform/linux.rs:3386-3390`） |

`src/main.rs` 被改成 flutter-only 的 `main()`（原来的 `ui::start(&mut args)` 分支随 `src/ui*` 消失）。

## 2. 依赖删除（18 个 crate）

| 删除的依赖 | master Cargo.toml | 唯一使用者（master） |
|---|---|---|
| `sciter-rs` | `:104` | `src/ui*`、`src/client/file_trait.rs` |
| `tauri-winrt-notification` | `:162` | `src/core_main.rs` 的两处 Toast |
| `tray-icon` / `tao` / `image` | `:179-181` | `src/tray.rs`、`src/whiteboard/*`（`tao` 建窗、`image` 读图标） |
| `winres` + `winapi`（build-deps）、`[package.metadata.winres]` | `:265-273` | `build.rs::build_manifest()` |
| `[profile.dev.package.sciter-rs]` | `:300-303` | 随 `sciter-rs` |
| `feature inline` | `:24` | `build.rs`、`src/ui.rs`、`src/ui_session_interface.rs`、`src/main.rs`（已改） |
| `fruitbasket`、`objc_id` | `:171`、`:172` | `src/platform/delegate.rs`；`objc_id` 全仓无引用 |
| `piet`、`piet-coregraphics`、`foreign-types` | `:173-176` | `src/whiteboard/macos.rs` |
| `tiny-skia`、`softbuffer`、`fontdb`、`bytemuck`、`ttf-parser` | `:182-186` | `src/whiteboard/{windows,linux,win_linux}.rs` |
| `winit` | `:207` | `src/whiteboard/{linux,server}.rs` |
| `inline`（feature，见上） | | |

## 3. 资源（品牌）在硬版里怎么处理

软版靠 `stealth/strip-assets.*` 换图 + 备份还原；硬版**树里就是中性资源**，不需要还原。
重跑幂等脚本：`powershell -ExecutionPolicy Bypass -File stealth\hard-assets.ps1`

- 换成透明占位（`stealth/assets/blank.{ico,png,icns}`）：
  `flutter/windows/runner/resources/app_icon.ico`（`Runner.rc:55` 编进 exe）、
  `res/icon.ico`、`res/tray-icon.ico`、`flutter/macos/Runner/AppIcon.icns`、
  `res/{icon,32x32,64x64,128x128,128x128@2x,mac-icon}.png`（`build.py` deb/AppImage、
  `flutter/pubspec.yaml:134,141`）、`flutter/assets/scam.png`（移动端首页那条 scam 警告图）、
  Android 5 个密度 × `ic_launcher{,_round,_foreground}` + `ic_stat_logo`（前台服务通知小图）
- iOS `flutter/ios/Runner/Assets.xcassets/AppIcon.appiconset/Icon-App-*.png`（15 个文件 / 19 个 slot）
  按 `Contents.json` 声明的尺寸重画成透明图（`20x20@1x` … `60x60@3x`=180px、`83.5x83.5@2x`=167px），
  `ios-marketing`（`1024x1024@1x`）填不透明白黑 —— App Store 提交不接受带透明像素的 app 图标；
  `Contents.json` 不动（只换位图）。`hard-assets.ps1` 用 `System.Drawing` 生成，缺 libgdiplus 时回落 1×1
- `flutter/ios/Runner/Assets.xcassets/LaunchImage.imageset/LaunchImage*.png` 上游就是 68 B 空白图，无需处理
- `res/scalable.svg`、`flutter/assets/icon.svg` 换成 1×1 空 svg（文件留着，画没了）
- `flutter/android/.../values/ic_launcher_background.xml`：自适应图标背景 → `#00000000`
  （否则透明前景后面还剩一块白底）
- `flutter/windows/runner/Runner.rc:92-98` 版本信息烘成中性：
  `CompanyName=""`、`FileDescription="Remote"`、`InternalName="remote"`、`LegalCopyright=""`、
  `OriginalFilename="remote.exe"`、`ProductName="Remote"`
  （本轮起真身份由 `stealth/windows-brand.ps1` 按 `RUSTDESK_STEALTH_APP_NAME`/`_ORG` 改写 `Runner.rc`，
  与软版 / CI 同一个入口 `strip-assets.ps1 -NeutralizeVersionInfo`，见 §9.4）
- `git rm` 纯品牌美术（代码和 md 都不引用）：`res/logo.svg`、`res/design.svg`、
  `res/rustdesk-banner.svg`、`res/mac-tray-{dark,light}-x2.png`（后者原本只被删掉的 `src/tray.rs` 读）
  留了 `res/logo-header.svg`、`res/rustdesk-server-pro-ar.svg`：`docs/README*.md` 还嵌着，且不进二进制

## 4. 保留项（有意不删，稳定性优先）

| 保留 | 为什么 |
|---|---|
| `src/updater*`、`src/update_metadata*`、`src/update_hash.rs`、`src/manual_update.rs` | 牵动 `src/rendezvous_mediator.rs:325`（`is_installed() && is_server()` 时 `updater::start_auto_update()`）、`src/ipc.rs:1256,1266`、`src/flutter_ffi.rs:2863-2987`、`src/platform/macos.rs:887,1260,1364,1909`。删它要改 4 个模块的签名，收益只有几百 KB。而且 `--stealth authorize` 已写死 `enable-check-update=N`、`allow-auto-update=N`（`src/stealth.rs:55-56`）⇒ 不联网、不弹窗（`src/updater.rs:200,518` 都读这个开关） |
| `enigo` | 不只是被控端注入：它的类型直接嵌在 `src/ipc.rs` 的 `Data` 里 |
| `clipboard` / `clipboard-master` / `arboard`、`portable-pty`、`scrap`、`magnum-opus`、`cpal`、`dasp`、`webrtc*` | 被控端核心：剪贴板同步、终端会话、采集、音频、WebRTC 传输 |
| `wallpaper` | `WallPaperRemover`（`src/platform/{linux,windows}.rs`）在用 |
| `wayland-client`、`xkbcommon-dl` | `src/server/uinput/layout/{wayland,xwayland}.rs` |
| `keepawake`、`dbus`、`dbus-crossroads`、`gtk`、`nix`、`termios`、`terminfo`、`libxdo-sys`、`evdev` | 唤醒锁、dbus 会话、gtk-sudo、linux 输入 |
| Flutter 的 Dart UI（`flutter/lib/**`）整套 | 首次授权窗口要用；硬删只针对 Rust 侧 + 资源。软版靠 `isStealthMode()` 隐藏 logo/图标 |
| `async-process`、`hex`、`wol-rs`、`qrcode-generator`、`x11-clipboard/x11rb/percent-encoding/once_cell`（`unix-file-copy-paste` feature） | 跟本次删除无关的既有依赖（有的走 hbb_common 子模块/feature），不顺手删 |

## 5. 自查（本机没有编译环境的情况下做了什么）

> 口径已过时：2026-12-12 起本机有完整工具链，硬版已真编译/打包/测试过，见 §9.2。本节留作「没有工具链时怎么自查」的方法记录。

本机缺 vcpkg/cmake/nasm/perl/flutter SDK/Android SDK ⇒ `cargo build`/`flutter build` 跑不了。替代：

1. 全仓 grep 已删符号为 0：`crate::ui` / `crate::tray` / `crate::whiteboard` / `whiteboard::` /
   `Data::Whiteboard` / `get_chatbox` / `make_fd`（sciter 版）/ `start_tray` / `tray::` /
   `handle_service_control` / `run_service_control` / `RUSTDESK_SCITER` / `CUR_SESSION` /
   `feature = "inline"` / `winres`（主 crate）/ `sciter-rs` / `tray-icon` / `tao` /
   `tauri_winrt` / `fruitbasket` / `objc_id` / `piet` / `tiny_skia` / `softbuffer` /
   `fontdb` / `ttf_parser` / `bytemuck` / `winit`
   （剩余 `sciter` 只出现在注释、`entrypoint.sh` 的 `libsciter-gtk.so` 拷贝（无害）、
   `libs/portable` 的单测字符串、`flutter-build.yml` 的 sciter job）
2. 每个改动过的 `.rs` 用 `rustfmt --edition 2021 --config skip_children=true` 解析（临时副本），
   `--check` 的差异只剩上游既有格式（import 排序、超长 `#[cfg(...)]` 换行）⇒ 语法没坏
3. `.ps1` 过 AST 解析（`Parser::ParseInput` 0 错）
4. `git apply --binary --check` / `git am` 在干净基线 worktree（`3f009d1`）上验证

第一次真编译报错的话，优先看这几处：`src/core_main.rs`（改动最多）、`Cargo.toml`（feature/依赖）、
`src/main.rs`（flutter-only）、`src/keyboard.rs`。

## 6. 硬版会少掉的能力（决定要不要用硬版之前）

1. sciter 版客户端/被控端（`--features inline` 那条线）：想用老小包 UI 或没 flutter 环境编译，就得回软版
2. 托盘 / macOS 菜单栏：连图标对象都没有，「右键退出」这个入口没了（退出用 `--service-control stop` 或卸载）
3. 白板、被控端「显示对方光标」浮层
4. 非 flutter exe 的 `--service-control`（见 §1）
5. Windows 安装/更新结果的 Toast 弹窗（改日志）
6. 上游 sciter CI job 在本分支失效

## 7. 第二轮审计（从 `master` 重审）改到硬版的两处

完整审计记录（含 file:line 依据）在 `stealth/REVIEW.md` §7；这里只列与硬版直接相关的：

| # | 位置 | 现象 | 修法 |
|---|---|---|---|
| 7 | `src/main.rs` | 硬版删了非 flutter 的 `main()`（它调 `ui::start()`），只剩 `cfg(feature = "flutter")` 那个 ⇒ `main.rs` 里没有 `main` 函数，`cargo build --no-default-features --bins`（上游 CI 也走 `--bins`）报 **E0601 `main function not found`**；`cargo test` 也要先编 bin ⇒ 连单测都跑不起来 | 加 `cfg(not(feature = "flutter"))` 的兜底 `main()`：仍走 `core_main()`（`--stealth` / `--get-id` / `--option` / `--install` / `--service` 这些无窗命令照常可用），只有 `CoreMainAction::StartUi` 打印「本 build 不带 UI」并返回 `ExitCode::FAILURE` |
| — | `src/stealth.rs`、`src/core_main.rs` | 软版修掉的 #1~#6（option 常量拼错、`log` 导入被 cfg 掉、option 推送只发部分键会清空其余 option、`allow-ui` 只写本地、`--password` 缺值 panic、`--stealth` 变更名单缺 `Y`/`N`/`allow-client`/`deny-client`）⇒ 硬版同样中招 | 硬版分支已 rebase 到修好的软版之上（`git rebase --onto refs/heads/stealth <上一版软版 commit> refs/heads/stealth-hard`），两边同一份 `stealth.rs` |

顺带一条硬版特有检查：`Cargo.toml` 的 `[[bin]]` 只有 `naming` 与 `service`，`rustdesk` bin 是 `src/main.rs` 自动探测 ⇒ 上面那个 E0601 一定会犯，不是假设。

## 8. 第三轮审计（`stealth/REVIEW.md` §8）改到硬版的四处

| 位置 | 现象 | 修法 |
|---|---|---|
| `src/core_main.rs`（`is_user_main_ipc_scope_cli_command()`） | Linux/macOS 上 `sudo rustdesk --stealth …` 连的是 root 自己的 ipc（名单缺 `--stealth`）⇒ 打印/写入的 id、option、授权标记都在 root 的配置里 | 名单加 `Some("--stealth")` |
| `src/ipc.rs` | 新增 `user_main_ipc_active()`（`pub(crate)`）：thread-local 的 `UserMainIpcScope` 不会跟到新线程，工作线程需要重建作用域 | 新 getter + `stealth::ipc()` 里重进作用域 |
| `src/stealth.rs` | `ipc::{get_options,set_options,set_permanent_password,get_id}` 各自建 tokio runtime，在已有 runtime 的线程上调直接 panic（`allow_ui()` ← `run_after_run_cmds()` ← `install_service()` 这条链真实存在） | 全部经 `stealth::ipc()` 走工作线程，失败降级为日志；`ipc_id()` 回落 `Config::get_id()` |
| `src/stealth.rs::run_headless_cm()` | macOS/非 flutter linux 上 `quit_cm()` 不会结束进程（`NSApp` 为 nil / `gtk_main_quit` 空转）⇒ 遗留不再服务 `_cm` 的僵尸 `--cm`，服务端反复再 spawn | `join()` 后 `std::process::exit(0)` |
| `flutter/ios/.../AppIcon.appiconset/` | 硬版树里 iOS 图标仍是 RustDesk（其余平台都已空白）⇒ 品牌漏网 | 见 §3：按 slot 尺寸生成透明 png（1024 填不透明白），`hard-assets.ps1` 幂等脚本已覆盖 |

## 9. 第四轮：整条分支重同步到软版 tip + 本机第一次真编译（2026-12-12）

以前这条分支是「旧软版 squash `b897f08` + 一条删除 commit `afb4076`」，所以 12-10 之后软版加的东西
（编译期身份 `RUSTDESK_STEALTH_APP_NAME/_ORG/_PORT_BASE/_DOCS/_SERVER/_KEY/_API/_RELAY/_UPDATE_HOST/_VER_TYPE`
＋ android `_APP_ID/_APP_LABEL/_NATIVE_LIB`、`libs/hbb_common` vendored、语言包只留 `cn/tw/en`、android 包名
`com.hostapp.core`、看门狗修复（自己扫进程表 / 每拍重读开关 / `listener-start.lock`）、PE 版本资源去品牌、
单文件打包腿）在硬版上**全部没有** —— 连 §0 里那句「`libs/hbb_common` 是子模块」都还是当时的口径。
本轮把硬版重建成「软版 tip + 同一条删除 delta」，两条分支从此同源。

### 9.1 做法（在硬版 worktree `E:\work\rustdesk-hard` 里）

```powershell
git branch hard-pre-resync a9920cd                 # 旧 head 存档
git submodule deinit -f libs/hbb_common            # 硬版从此也 vendored：删掉子模块
Remove-Item -Recurse -Force libs\hbb_common\.git   # 软版里 libs\hbb_common 是普通目录（33 个文件）
git checkout -f -B stealth-hard-resync 94aa237     # 落到软版 tip
git diff --binary -M --output=E:\work\hard-delta.patch afb4076^ afb4076 -- . ':(exclude)libs/hbb_common'
git apply --3way E:\work\hard-delta.patch          # 108 个路径，只有 build.rs 冲突
git add -A; git commit -F E:\work\hard-msg.txt     # ⇒ 8ffa930（沿用 afb4076 正文 + 一段 resync 说明）
```

四个坑：

1. **`cherry-pick -3 afb4076` 在 Windows 上直接失败**：旧 delta 里有 gitlink `libs/hbb_common`，
   报错是 `error: invalid path 'libs/hbb_common~3f009d1 (docs(agents): trim the runner e2e rules, add PR screenshots via secret gist)'`
   —— 那条 commit 标题里有 `/` 和 `(`，git 把它们当路径分隔。把 `libs/hbb_common` 从 delta 里排除就没了。
2. **`git diff … > file` 在 PowerShell 下写的是 UTF-16LE** ⇒ patch 全废（第一版 3.9 MB 全是噪声）。必须 `--output=`。
3. **切分支前必须先 `git submodule deinit`**，否则 `libs\hbb_common` 里那个嵌套 repo 会留在树里，
   切完看着像 vendored 其实带着 `.git`（cargo 与 git 会打架）。切完确认 `libs\hbb_common\.git` 不存在。
4. **硬版不留子模块是有意的**：一个连 18 个 crate 都要铲掉的变体，不该再依赖「第二个仓库能不能 fetch 到」才能编译。

唯一的 3-way 冲突在 `build.rs`：软版这段时间把 `build_manifest()` / `build_windows()` / `build_mac()` 改成按
**target**（`CARGO_CFG_TARGET_OS`）分发（交叉编译时把宿主 cfg 当目标 cfg 是必修项），硬版这边是把
`build_manifest()`（winres 版本资源）整个删掉。取软版的 target 分发 + 删掉 `build_manifest()` 的调用与函数本体，
原地留注释指向这个变体真正带版本资源的两处：`flutter/windows/runner/Runner.rc`（烘成中性，
`stealth/windows-brand.ps1 -Mode restore` 还原）和 `libs/portable/build.rs`（单文件打包器自己 `set()`）。
其余 107 个路径（40 删 / 65 改 / 3 新增）干净应用。

重同步后的核对（`git diff --name-status refs/heads/stealth refs/heads/stealth-hard`）：
**恰好 108 个路径 = M 65 / D 40 / A 3**，就是那条删除 delta；
`stealth/README.md`、`.github/workflows/stealth-build.yml`、`src/stealth.rs`、`libs/hbb_common` 两边字节一致。
分支：`stealth-hard` = `8ffa930`，旧 head 在 `hard-pre-resync` = `a9920cd`。

### 9.2 本机第一次真编译 / 打包 / 行为测试（以前只有 §5 的静态自查）

`build\run-hard-20261212.ps1`（身份 env 与软版同一套：`stealth\identity-env.ps1` ⇒ `DeskRelay` / `com.deskrelay` /
端口基座 `22116` / `DOCS=none` / 烘 `relay.example.com` + 哨兵 key）：

| 阶段 | 结果 |
|---|---|
| `cargo build --locked --features flutter,stealth --lib` | **成功**，4 m 26 s，只有 warning ⇒ `Cargo.lock` 与删掉的 18 个 crate 一致（`--locked` 没报 lock 漂移）⇒ §5 那句「第一次真编译报错的话优先看这几处」这次没用上 |
| `dylib_virtual_display` + `flutter build windows --release` + stage | `build\out\stealth-hard-release-windows-x86_64` 68.6 MB，`librustdesk.dll` 32 012 288 B、`rustdesk.exe` 376 320 B |
| 单文件 `build\out\stealth-hard-portable-windows-x86_64.exe` | **22 557 696 B**，sha256 `2A497BFA482FAC7A1ACCE4F4D2507C45F37A451C88A313C7D48518C291DD2FC9`（12-10 的旧硬版单文件 23 232 512 B ⇒ 少 674 816 B） |
| 包内资源 | `data\flutter_assets\assets\icon.svg` 85 B、`scam.png` 133 B（都是空白占位） |
| `build\test-guard.ps1`（23 项行为：授权、双看门狗、只有一个 listener、杀 listener 被拉回、杀看门狗补 slot、`guard on/off`、哨兵自愈） | **23/23**（第一轮 22/23，原因见 §9.3 坑 1） |
| `build\test-green-direct.ps1`（hard 当被控端 + 第二身份 `RelayPeer` 当控制端） | `EXIT-DIRECT=0`：`Direct server listening :::22118` → `Got new connection` → 起 `--cm` → `new video service: monitor0` → `new encoder: AOM(2560x1600)`；当时会话锁屏，没有首帧（§9.3 坑 2） |
| 两个 exe 的 PE 版本资源 | `ProductName=DeskRelay`、`FileDescription=DeskRelay`、`CompanyName=com.deskrelay`、`OriginalFilename=DeskRelay.exe`、`LegalCopyright` 空 |

日志：`build\logs\hard-20261212.log`（编译 + 打包 + 版本资源）、`build\logs\hard-tests2-20261212.log`（行为测试 + 恢复出厂态）。

### 9.3 这一轮撞到的四个坑

1. **`test-guard.ps1` 的哨兵检查假失败（22/23）**：配置 `[options]` 里残留着上次中继实测的真 `key = 'jNs6…'`，
   测试在 `[options]` 开头插 `key = 'none'`，而 toml 同一张表里重复键取**后者** ⇒ 解析出来不是哨兵 ⇒
   `clear_sentinel_options()` 正确地没动手 ⇒ FAIL 是测试自己留的脏状态。已修：种哨兵前先把
   `key|custom-rendezvous-server|api-server|relay-server` 四行删掉（soft / hard 两份同步改），修后两边都 23/23。
2. **同机同身份不能自己连自己（跨变体也一样）**：soft 与 hard 用同一身份 ⇒ 同一 `%APPDATA%\DeskRelay`、
   同一组端口、同名管道 `\\.\pipe\DeskRelay\query`。控制端会摸到被控端的同名管道，上游 IPC 信任校验按
   **exe 路径** 认人 ⇒ 刷 `Rejected untrusted Windows IPC server … Peer executable path mismatch`
   （`peer_exe=…\stealth-hard.exe`、`current_exe=…\stealth-soft.exe`），两进程还抢同一块桌面
   （`Failed to copy screen to Windows buffer`）。⇒ `test-green-direct.ps1` 加 `-ClientApp`，
   回路必须两个身份（控制端用软树另烘的 `build\out\peer-relaypeer\rustdesk.exe`，身份 `RelayPeer`）。
   另一条 `HDR DuplicateOutput1 failed: hr=0x80070005` + `Failed to copy screen to Windows buffer` 是
   **会话锁屏**（`LogonUI` 在跑）时 `BitBlt` 必然失败（`libs/scrap/src/dxgi/gdi.rs:104`），与变体无关：
   软版在解锁状态下同一台机器拿到过首帧（`stealth/README.md` §1.1）。
3. **`Start-Process -Wait -RedirectStandard*` 会被继承句柄的孙进程吊死**：本轮真凶是 MSVC 的 `vctip.exe`
   （cl 的 telemetry helper，编译结束后还活好几分钟），现象是 pack 阶段像卡死十分钟 ⇒ 外层包装改 `cmd /c "… > log 2>&1"`。
4. **资源审计脚本自己差点漏报**：`Get-ChildItem <dir> -Include …` 不带通配符也不带 `-Recurse` 时 `-Include` 不生效
   ⇒ 五个密度的 mipmap 一个都没枚举到，脚本差点直接说「全部干净」。改成 `<dir>\*`。
   审计结论：软版 strip 清单里每个路径在硬版树里已是空白占位（766 B ico / 133 B png / 68 B png），
   `res/mac-tray-*.png`、`res/logo.svg`、`res/design.svg`、`res/rustdesk-banner.svg` 已物理删除；
   唯一 >4096 B 的是 iOS 营销图标 `Icon-App-1024x1024@1x.png`（6022 B），那是 §3 里有意填的不透明黑 ⇒ 假阳性。

### 9.4 与软版对齐的一处脚本

`stealth/build-hard-windows.ps1`：参数改成 `-App/-Org/-PortBase/-Docs` 并 `. stealth\identity-env.ps1`
（原来是手写 `-ProductName` + 一段 regex 直接改 `Runner.rc`），版本资源走与软版 / CI 同一个入口
`stealth\strip-assets.ps1 -NeutralizeVersionInfo -ProductName <App> -Org <Org>`。
于是 §0 的编译口径变成：

```powershell
powershell -ExecutionPolicy Bypass -File stealth\build-hard-windows.ps1 `
  -App DeskRelay -Org com.deskrelay -PortBase 22116 -Docs none `
  -Server relay.example.com -Key '<pubkey>' -Api https://api.example.com -Relay 1.2.3.4:21117
```

`-Key/-Server/-Api/-Relay` 留空 = 不烘（运行期用 `--stealth server …` 设）；`-Docs ''` = 帮助链接不留域名。

### 9.5 本轮仍未做

CI（本月额度用尽）⇒ `targets=all` 与新 head 上的 hard smoke 步骤（`cargo check --locked --bins --features stealth`）
都没跑；hard 的 android / macos / linux 腿没重编；解锁状态下的完整回环会话（首帧）没在硬版上取到。

### 9.6 编译证据重跑一遍（把 run 脚本的日志 bug 洗掉）

第一次那轮 `build\run-hard-20261212.ps1` 的日志里 `EXIT-WIN-BUILD=` 是**空的** —— 不是编译失败，
是 runner 自己的 `L()` 往管道里丢裸字符串：`$code = Run-Phase …` 收到的是一堆日志行而不是退出码
（同一坑在 `test-green-direct`/`test-guard` 里当年也踩过）。改成 `Write-Host` + 重跑 `-Phases build`
⇒ 同一份日志里 `-> exit=0`、**`EXIT-WIN-BUILD=0`**（cargo 命中缓存 1.66 s、bundle 重新 stage 68.6 MB、
smoke 与 `windows-brand-restore` 都 ok），末尾两个 exe 的版本资源仍是
`DeskRelay` / `com.deskrelay` / `DeskRelay.exe` / 版权空；单文件 exe 没重打 ⇒
`22 557 696 B`、sha256 `2A497BFA482FAC7A1ACCE4F4D2507C45F37A451C88A313C7D48518C291DD2FC9` 不变。
证据：`build\logs\hard-20261212.log`（18:41:02 那一段）。

交付 patch 那侧的对照数字（打完两枚后的 tree）在软版 `stealth/README.md` §9「晚更新 4」里，
口径见 §6.2。
