# 审查：可见面清单（v1.5.5, commit `3f009d1`）

fork `slj99/rustdesk` 与上游 `rustdesk/rustdesk` master 同一 commit（`3f009d166548db8110cd890c8582ee4dc919b9b4`），**零本地提交**；`libs/hbb_common` 是子模块（需 `git submodule update --init`）。

下面是「会被看见的一切」以及本补丁的处理方式。路径行号未标注者基于该基线 commit；标注「改后」的是打完本补丁后的 `stealth` 分支树。

## 1. 进程 / 启动链（自动激活）

| 可见物 / 常驻点 | 位置 | 处理 |
|---|---|---|
| 开机服务 `sc create <app> … "--service" start= auto` | `src/platform/windows.rs:4132-4149`、`service_control_command` `:4074-4108` | 保留（这就是后台常驻）；`--stealth authorize` 自动装 |
| 服务在会话内自动拉起 `--server`、崩了自动重启 | `src/platform/windows.rs:818-828`、`:780-795` | 保留 |
| 登录自启：`%PROGRAMDATA%\Microsoft\Windows\Start Menu\Programs\Startup\<app> Tray.lnk` → `exe --tray` | `src/platform/windows.rs:1782-1790`、`get_install_service_commands:3446-3480`（copy 到 Startup 在 `:3466-3467`）、`src/platform/windows/installer_shell.rs:89` | **隐密下不写入** |
| 安装后拉托盘/新窗口 | `src/platform/windows.rs:4151-4164` | 隐密下不拉托盘；只有未授权才允许开窗 |
| `--server` 里再拉托盘 | `src/server/connection.rs:3024-3029` | 隐密下跳过 |
| 空参数启动 → 起 UI + 后台 server | `src/core_main.rs:108-123`、`:219-231` | **已授权 ⇒ 只 `ensure_background()` 后 `return None`（无窗口）** |
| Linux `systemctl enable`；`~/.config/autostart` 上游已删 | `src/platform/linux.rs:3351-3365`、`:3376-3410` | 保留服务，无窗口 |
| macOS LaunchDaemon(RunAtLoad/KeepAlive)+LaunchAgent；`LSUIElement=1` | `src/platform/privileges_scripts/*.plist`、`flutter/macos/Runner/Info.plist:50-51` | 保留；菜单栏图标由 `start_tray` 早退去掉 |
| Android 开机自启 + 前台服务 | `flutter/android/.../BootReceiver.kt`、`MainService.kt` | 保留；通知降级 |

## 2. 托盘 / 图标

| 可见物 | 位置 | 处理 |
|---|---|---|
| 托盘进程与图标、tooltip、菜单（Open / Stop service） | `src/tray.rs:12-263`（图标 `:43-55`，tooltip `:83-98`，菜单 `:66-82`） | `start_tray()` 隐密下直接 return；`stealth` feature 下图标字节不嵌入 |
| 托盘单实例锁 | `src/platform/windows.rs:3356-3394` | 不再触达 |
| 上游 builtin `hide-tray` / `hide-stop-service` | `libs/base/src/config/keys.rs:162`、`:130` | 兼容保留（authorize 也写 `hide-tray=Y`） |

## 3. 被控端窗口（连接请求 / 会话条 / 提权横幅）

| 可见物 | 位置 | 处理 |
|---|---|---|
| server 懒启动 `--cm` 进程 | `src/server/connection.rs:6652-6707`（`args = ["--cm"]` at `:6669`）；`--cm` 分支 `src/core_main.rs:767-778`（改后） | 保留，但 `--cm` 在隐密下不再开窗 |
| `_cm` IPC 服务端 | `src/ui_cm_interface.rs:845-879`（`start_ipc`），trait `InvokeUiCM` `:185-201` | **`src/stealth.rs::NoUiCm` + `run_headless_cm()`：同一 IPC，零窗口** |
| Flutter CM 实现 | `src/flutter.rs mod connection_manager:1521+`；`flutter/lib/main.dart:102-106`、`285-351`；`flutter/lib/desktop/pages/server_page.dart`（接受/取消按钮 `:1071-1134`，会话条 header `:419-614`，`_AppIcon` `:388-398`） | 完全不启动（无头 CM 走 Rust 侧） |
| 官方 `hide_cm`（窗口 opacity=0 + minimize，仍在） | `libs/hbb_common/src/password_security.rs:88-92`、`flutter/lib/main.dart:333-351`、`src/ipc.rs:1023-1029` | authorize 写 `approve-mode=password`+`verification-method=use-permanent-password`+`allow-hide-cm=Y` 使其为真，且我们连窗口都不建 |
| 提权横幅 | `src/ui_cm_interface.rs:664-666` | 无 UI 实现 ⇒ 无显示 |
| 隐私模式全屏遮罩（`RuntimeBroker_rustdesk.exe`、窗口类 `RustDeskPrivacyWindowClass`） | `src/privacy_mode/win_topmost_window.rs:33-36`（exe / 窗口类 / 窗口名）、`:90+`（开关实现） | 默认关闭，本补丁未改（隐密场景不要开） |
| Windows Toast（安装/更新完成） | `src/core_main.rs:277`（`--update`，未改）、`:343-351`（`--silent-install`，改后；基线 `:309`） | `--silent-install` 的 Toast 隐密下不发；`--update` 只由 UI 触发（隐密无 UI） |

## 4. 主窗口 / 页面（控制端 UI）

| 可见物 | 位置 | 处理 |
|---|---|---|
| Windows runner 建窗、标题、任务栏 | `flutter/windows/runner/main.cpp:87-94`（app name）、`:144-152`（`--cm` ⇒ `is_cm_page`）、`:174-182`（窗口标题、`CreateAndShow(..., !is_cm_page)`）、`win32_window.cpp:14`（窗口类）、`:22-54`（`data\flutter_assets\assets\icon.ico` 覆盖）、`:188-194`（`ITaskbarList::DeleteTab`） | 已授权 ⇒ `core_main` 返回 None ⇒ 窗口根本不建 |
| 主窗口 / 标签页 / 首页 | `flutter/lib/main.dart:109-174`、`flutter/lib/desktop/pages/desktop_tab_page.dart`、`desktop_home_page.dart:86-94`（logo + powered by） | 不启动；即使启动（未授权）logo/powered-by 也被 `isStealthMode()` 关掉 |
| 安装页（首次授权入口） | `flutter/lib/main.dart:387-399`、`desktop/pages/install_page.dart` | 保留（就是要它跑一次） |
| 连接管理/地址簿/设置/关于 等页面 | `flutter/lib/desktop/pages/desktop_setting_page.dart:2611-2700`（About + Purslane 版权）、`mobile/pages/settings_page.dart:1207-1229` | 隐密下不启动（纯被控端）；主动连出（`--connect` 等 `_is_flutter_invoke_new_connection`，`src/core_main.rs:145-147` 基线 / `:149-157` 改后）、uni-link（`:206-216` linux、改后 `:270-278` 其他平台）、`--whiteboard`（改后 `:779-788`）默认拒绝，`stealth-allow-client=Y` 才放开 |
| Windows runner 建窗机制（为什么 `return None` = 真的无窗） | `flutter/windows/runner/main.cpp:36-38`（按符号 `rustdesk_core_main_args` 取函数指针）、`:58-67`（返回空 ⇒ 直接 `return EXIT_SUCCESS`，Flutter 引擎/窗口都不建） | 本补丁所有「无窗」分支都走这条；`--service-control` 由 C++ 提前截走（`service_control.h:159`），`--stealth` 不受影响 |
| 硬编码 `"RustDesk"` 标题栏文字 | `flutter/lib/desktop/widgets/tabbar_widget.dart:657` | 隐密下隐藏 |

## 5. 标志 / 图标 / 资源

| 资源 | 位置 | 处理 |
|---|---|---|
| exe 图标 + 版本信息（flutter 版走 runner 资源） | `flutter/windows/runner/Runner.rc:55`（`IDI_APP_ICON`→`resources\app_icon.ico`）、`:92-99`（ProductName/Company/Purslane 版权） | `strip-assets.ps1` 换透明图标；`-NeutralizeVersionInfo` 改字符串 |
| sciter 版 exe 资源 | `build.rs:30-49`（`res/icon.ico`） | 支持 `RUSTDESK_ICON` 覆盖 |
| 托盘图标字节 | `res/tray-icon.ico`、`res/mac-tray-{dark,light}-x2.png`（`src/tray.rs:43-55` include_bytes） | `stealth` feature 下不嵌入；strip 换图 |
| Dart 侧图标/logo 渲染 | `flutter/lib/common.dart:3773-3880`（`loadPowered` `:3773`、`loadLogo` `:3862`、`loadIcon` `:3864`） | 隐密下返回 `Offstage`/`shrink` |
| flutter assets 目录 | `flutter/pubspec.yaml:158-179`（`assets/` + 6 个图标字体），`flutter/assets/*`（含 `scam.png` 642KB） | 品牌图由 strip 处理；功能图标保留（未授权页面仍要用） |
| 运行时图标覆盖点 | `data\flutter_assets\assets\{icon.ico,icon.png}`（`win32_window.cpp:22-54`、`src/tray.rs:301-317`） | 隐密版不放这些文件即可 |
| macOS | `flutter/macos/Runner/AppIcon.icns`、`Runner/Configs/AppInfo.xcconfig:8`（PRODUCT_NAME）、`Info.plist:9-10` | strip 换 `AppIcon.icns`；改名走 custom client |
| Linux | `res/rustdesk.desktop:6`（`Icon=rustdesk`）、`appimage/AppImageBuilder-x86_64.yml:10-11`、`res/{32,64,128}x*.png`、`res/scalable.svg` | strip 换 png；桌面文件 Name/Icon 中性化用 custom client |
| Android | `flutter/android/app/src/main/AndroidManifest.xml:31-33`（`ic_launcher`、`label="RustDesk"`）、`res/mipmap-*/ic_launcher*.png`、`ic_stat_logo.png` | strip 换图；通知文案见 §3；启动器图标可 `pm disable-user <pkg>/.MainActivity` |
| iOS | `flutter/ios/Runner/Assets.xcassets/AppIcon.appiconset/`、`LaunchImage.imageset/`（已是空白图）、`Info.plist` URL scheme | strip 换 AppIcon |
| 仓库级品牌图（不进二进制） | `res/{logo,logo-header,rustdesk-banner,scalable,design}.svg`、`README.md` 顶部 | 发布时可整目录删；不影响运行 |

## 6. 名称 / 身份（隐密≠改名）

`get_app_name()`（`src/common.rs:1235`）驱动：服务显示名、Startup 快捷方式名、窗口标题、托盘 tooltip、Toast 标题、uni-link scheme。中性化 = custom client（`load_custom_client` `src/common.rs:2518/2616`、`src/naming.rs`、`res/custom-client`）。上游还有 `conn-type=incoming`（`libs/hbb_common/src/config.rs:2920`，`is_incoming_only()`，安装时连托盘快捷方式都不写 `windows.rs:1782`）与 `disable-settings`/`disable-installation` 硬开关 —— 与本补丁可叠加，用于「出厂即纯被控 + 不可改设置」。

## 7. 第二轮审计（从 `master` 重审两个分支，除 bug）

本机没有 vcpkg/cmake/nasm/perl/flutter/Android SDK ⇒ 编译不了，只能静态审。做法：把 `git diff master..stealth-hard` 里**新增的每一条跨模块引用**（`crate::x::y` / `keys::X` / `Config::m`）全部拿去现网代码里解析一遍（含子模块 `libs/hbb_common`），再逐函数读语义。

### 7.1 修掉的 bug（都在 `stealth` 与 `stealth-hard` 两个分支同时修）

| # | 位置 | 现象 | 修法 |
|---|---|---|---|
| 1 | `src/stealth.rs:79,488,509,529` | 常量名拼错：写成 `keys::OPTION_CUSTOM_RENDZVOUS_SERVER`（少一个 `O`），上游是 `OPTION_CUSTOM_RENDEZVOUS_SERVER`（`libs/base/src/config/keys.rs:79`）⇒ **`stealth` 模块根本编译不过**（E0425），4 处 | 改回正确拼写 |
| 2 | `src/stealth.rs:17` | `use hbb_common::log;` 被 cfg 成「非 android/ios」，但 `apply_baked_server()`（Android JNI `Java_ffi_FFI_startServer` / `startService` 会调，见 `src/flutter_ffi.rs`）里有 `log::info!` ⇒ **Android/iOS 编译失败**。根 `Cargo.toml` 没有 `log` 直接依赖，`hbb_common::log`（`libs/hbb_common/src/lib.rs:23`）是全仓唯一来源 | 去掉 cfg，导入全平台生效 |
| 3 | `src/stealth.rs:210 push_options()`、`:317 push_current_server_options()` | `ipc::set_options()` 是**整表替换**（`libs/hbb_common/src/config.rs:1393`），且成功后把发出去的 map 原样回写本地 config（`src/ipc.rs:2172 cache_ipc_options`）⇒ 只发 4~9 个键会把用户其余 option 全清掉（`--stealth authorize` 之后 `--stealth server` 会抹掉刚才写的 `stealth-authorized` 等） | 抽出纯函数 `merge_options()`（`:188`）：先 `ipc::get_options()` 取当前有效整表，再叠加/删除本次键，最后整体发（与上游单键写法 `ipc::set_option()` `src/ipc.rs:2139` 一致），并有单测 `an_option_push_keeps_the_options_it_does_not_mention` |
| 4 | `src/stealth.rs:426,433` | `allow-ui`/`deny-ui` 原来只写本地 config；已安装机器上任何进程 `is_authorized()` → `authorized_from_service()` → `ipc::get_options()` → `cache_ipc_options` 会用服务端整表覆盖本地 ⇒ **逃逸开关被静默抹掉**（下次开窗又没了）。另外 `stealth-allow-client` 根本没有 CLI 能设 | 走 `set_option_everywhere()`（本地 + 服务端都写，`:225`）；补 `--stealth allow-client\|deny-client` |
| 5 | `src/stealth.rs:567`（`authorize`） | `--stealth authorize --password`（后面漏值）⇒ `args[pos + 1]` 越界 **panic** | 抽 `password_arg()`（`:546`）用 `args.get(pos + 1)`，单测 `authorize_accepts_a_missing_password_without_indexing_past_the_end` |
| 6 | `src/core_main.rs:429` | `--stealth` 的 `mutating` 名单里没有 `Y`/`N` 别名（`cli` 认这两个），`disable-settings` 的机器上能用 `--stealth Y` 绕过「Settings are disabled!」；新增的 `allow-client`/`deny-client` 也要在名单里 | 名单补 `"Y" \| "N" \| "allow-client" \| "deny-client"`（`:431-444`） |
| 7 | `src/main.rs`（仅硬版） | 硬版把非 flutter 的 `main()` 删了 ⇒ `cargo build --no-default-features --bins` / `cargo test`（会编 bin）报 **E0601 找不到 main** | 加 `cfg(not(feature = "flutter"))` 的兜底 `main()`：仍走 `core_main()`（`--stealth` / `--get-id` / `--option` / `--install` / `--service` 这些无窗命令照常可用），只有需要开窗的命令打印「本 build 不带 UI」并返回 `ExitCode::FAILURE`（见 `stealth/README-HARD.md` §7） |

### 7.2 复核通过（不是 bug，别再改）

* 所有新增 `crate::…` / `keys::…` / `Config::…` 引用在现网都能解析（除 #1）；`ipc::{get_options,set_options,set_permanent_password,get_id}`、`platform::{install_service,is_self_service_running}`、`Config::has_permanent_password`（`libs/hbb_common/src/config.rs:1564`）都存在。
* `ipc::get_options/set_options/start_ipc/start_pa` 带 `#[tokio::main(flavor = "current_thread")]` ⇒ 同步可直接调（不是「future 没 await」）；`InvokeUiCM` 恰好 8 个方法，`NoUiCm` 全部实现（`src/ui_cm_interface.rs:185-201`）。
* 「无窗」机制三平台都成立：Windows `rustdesk_core_main_args` 返回空 ⇒ runner 直接 `EXIT_SUCCESS`（`flutter/windows/runner/main.cpp:58-67`）；Linux `flutter/linux/main.cc:69`；macOS `rustdesk_core_main()` 里 `None ⇒ std::process::exit(0)`（`src/flutter.rs:134-136`）。
* `--cm` 不会被无头 CM 反复堆积：`src/server/connection.rs:6633` 先 `ipc::connect(1000,"_cm")`，连上就不 spawn。
* Kotlin 侧 `FFI.getBuildinOption`/`FFI.startService` 确实存在（`flutter/android/app/src/main/kotlin/ffi.kt:19,28`，`System.loadLibrary` 在 `:12`，`onCreate` 里 `FFI.init(this)` 之后才调）；Dart `bind.mainGetBuildinOption` → `src/flutter_ffi.rs:2669` → `get_builtin_option()`（`src/common.rs:2708` 的 `stealth-mode` 特判）。
* 硬版删的 18 个 crate 在剩下的 `src/`+`libs/` 里没有任何模块路径引用（`sciter`/`tray_icon`/`tao`/`image`/`piet*`/`winit`/`softbuffer`… 只剩注释）；`winapi` 只删了 build-dep，windows 依赖保留；`stealth` feature 在硬版 `[features]` 里仍在。
* 硬版资源中性化覆盖到位：`res/{icon,tray-icon}.ico`、`res/{icon,32x32,64x64,128x128,128x128@2x,mac-icon}.png`、`flutter/assets/{scam.png,icon.svg}`、`res/scalable.svg`、macOS `AppIcon.icns`、Android 5 密度 × `ic_launcher{,_round,_foreground}` + `ic_stat_logo` + `ic_launcher_background.xml`、`Runner.rc` 版本串。
* `check_autostart_config()`（`src/platform/linux.rs:3376`）只删旧 `~/.config/autostart/<app>.desktop`（写 `--tray` 的那段上游已注释）⇒ 硬版留着无害。

### 7.3 仍然存在的已知限制（不算 bug）

1. **仍未实机编译/跑过**（缺工具链）。修完这轮的拼写/导入/越界后，静态层面能查的都查了；`cargo build --release --lib --features flutter,stealth` 与 `cargo test --lib --features flutter,stealth` 仍需在 CI 或本机上确认一次。
2. 硬版 `Cargo.lock` 相对 `Cargo.toml` 过期（删了依赖）⇒ 首次编译不带 `--locked`，编过之后把刷新过的 `Cargo.lock` 提交进去。
3. 硬版删了 `ipc::Data::Whiteboard` 变体 ⇒ 「旧服务 + 新 exe」混装（升级时服务没重启）时，跨进程 ipc 里那条消息会解不出来；只有 whiteboard 用，影响面 = 无。升级请连服务一起更新（`--silent-install` 会重启服务）。
4. 上游 sciter CI job（`.github/workflows/flutter-build.yml:634/734/738/2802` 的 `--features inline,vram,hwcodec --bins`、`res/inline-sciter.py`）在硬版必然失败（`inline` feature 已删），`entrypoint.sh` 里拷 `libsciter-gtk.so` 无害。要么删这些 job，要么只在 `stealth` 软分支跑它们。
5. 已安装机器上 option 是「服务为准 + 本地镜像」模型（上游 `cache_ipc_options` 决定）：任何一次 `--stealth` 写入都会把服务端 option 表刷进本地。个人机共用同一台时不要指望 per-user 的隐密开关，用 `RUSTDESK_STEALTH_UI=1 <exe>` 做一次性开窗。
6. `ensure_background()`（`src/stealth.rs`）在「已安装但服务没跑」时调 `install_service()`，非管理员会失败并保持现状 —— 隐密安装机上服务是 `start=auto`，正常不会走到；走到说明得手动重装修复。

## 8. 第三轮审计（这次盯 `stealth.rs` 之外的每个 hunk + 跨模块相互作用）

做法：把 `git diff master..stealth` 里除 `stealth.rs` 之外的每一处改动逐行读（`core_main.rs`/`windows.rs`/`tray.rs`/`connection.rs`/`flutter_ffi.rs`/`build.rs`/`Cargo.toml`/Dart/Kotlin），再顺着「谁调用了新代码」往回查（调用点所在线程有没有 tokio runtime、root/用户配置边界、平台 API 级别）。硬版另外把 `git diff stealth..stealth-hard` 的资源侧全量 `git ls-tree -l` 过一遍找漏网品牌图。

### 8.1 修掉的 3 个 bug（软/硬两分支同时）

| # | 位置 | 现象 | 修法 |
|---|---|---|---|
| 1 | `src/core_main.rs:962`（`is_user_main_ipc_scope_cli_command()`，仅 linux/macos） | `stealth/deploy-linux.sh` 是 `sudo` 跑的。上游只为 `--password/--set-unlock-pin/--get-id/--set-id/--config/--option/--assign/--deploy` 在「已安装 + root」时建 `UserMainIpcScope`（调用点 `src/core_main.rs:267-274`），`--stealth` 不在名单 ⇒ root 进程连自己的 `/tmp/<app>-0/ipc`：`--stealth status` 打印的 id/`approve-mode`/授权标记是 root 那份配置（多半显示未授权），`--stealth authorize` 把固定密码和 `stealth-authorized=Y` 写进 root 的 config ⇒ 用户侧 `is_authorized()` 仍假 ⇒ 下次开窗、托盘闸门也不生效 | 名单加 `Some("--stealth")`（现 `src/core_main.rs:973-979`） |
| 2 | `src/stealth.rs:169/188/264/269/386/391/646` | 隐密代码直接调 `ipc::get_options()` / `set_options()` / `set_permanent_password()` / `get_id()`：这些看着是同步函数，其实每个都带 `#[tokio::main(flavor="current_thread")]`（`src/ipc.rs:2136/2159/1940/2071`），**在已有 runtime 的线程上调 ⇒ tokio panic「Cannot start a runtime from within a runtime」**。触发链真实存在：`allow_ui()`（`src/stealth.rs:133`）→ `is_authorized()` → `authorized_from_service()` → `ipc::get_options()`，而 `allow_ui()` 被 `run_after_run_cmds()`（`src/platform/windows.rs:4166`）调用，其上游 `install_service()`（`windows.rs:3518`）/`uninstall_service()`（`:3444`）又可能来自 `ui_interface::set_option("stop-service", …)`（`src/ui_interface.rs:488`，flutter/CM handler 线程上就有 runtime）；一旦 panic，装服务这条链当场断 | 新增 `src/stealth.rs::ipc<T,F>(what, f)`（`:201`）：`std::thread::spawn(...).join()`，panic 降级成 `log::warn!` + `None`；`authorized_from_service`/`push_options`/`push_current_server_options`/`authorize` 的设密码全部改走它，`ipc_id()`（`:187`）失败回落 `Config::get_id()`（`--stealth status` 不会打印空 id）。单测 `an_ipc_call_that_panics_degrades_to_none`（`src/stealth.rs` tests）钉住「panic ⇒ `None`」这个降级行为 |
| 3 | `src/stealth.rs::run_headless_cm()`（`:455`） | `start_ipc()` 的 `_cm` 监听结束后会先 `quit_cm()`（`src/ui_cm_interface.rs:1820-1838`）：Windows 与 `linux+flutter` 走 `std::process::exit(0)`，否则走 `platform::quit_gui()` —— macOS 是 `msg_send!(NSApp(), terminate:)`（`src/platform/macos.rs:969-973`，无 UI 进程里 `NSApp` 为 nil ⇒ 什么都不发生），Linux 非 flutter 分支是 `gtk_main_quit()`（`src/platform/linux.rs:2215-2217`，无头进程没有 gtk main loop ⇒ 空转）。无头 `--cm` 正是「非 flutter UI」形态且没有 `ContextSend`/gtk loop ⇒ macOS/Linux 上会留下一个不再服务 `_cm` 的僵尸进程，而服务端只以「能不能连上 `_cm`」决定要不要再 spawn（`src/server/connection.rs:6655` 起）⇒ 连接管理器会越堆越多 | `run_headless_cm()` 在 `join()` 之后补 `std::process::exit(0)`（`src/stealth.rs:464-477`），三平台行为一致 |

相互作用（第 1 条修完立刻会踩到）：`UserMainIpcScope` 是 **thread_local**（`src/ipc.rs:119-122`），第 2 条把工作线程化以后名单就白加了 ⇒ `ipc()` 在 spawn 前读 `crate::ipc::user_main_ipc_active()`（本轮给 `src/ipc.rs` 新增的 `pub(crate)` getter，`:150-157`），工作线程里再 `UserMainIpcScope::new()` 重建作用域，root CLI 的线程_hop 不再改变路由。

硬版品牌缺口（本轮新发现并已补）：`flutter/ios/Runner/Assets.xcassets/AppIcon.appiconset/` 的 13 张 `Icon-App-*.png`（最大 32239 B）在硬版树里仍是 RustDesk 图标（Android/Windows/macOS 的都已空白，iOS 漏了）⇒ 全部换成 `stealth/assets/blank.png`（`Contents.json` 保持原样，只换位图），并把这批路径写进 `stealth/hard-assets.ps1`（幂等）。软版 `stealth/strip-assets.{ps1,sh}` 本来就覆盖 iOS `AppIcon` + `LaunchImage`（`LaunchImage@*` 上游就是 68 B 的空白图）。

### 8.2 第三轮另外查过、判定没问题的点

* **闸门语义在普通 build 上零影响**：`allow_ui()`/`allow_client()`/`is_stealth()` 在非隐密时分别返回 `true`/`false`/`false`（`src/stealth.rs:133-145`），所以 `windows.rs:1782`（`tray_shortcuts`，与上游 `config::is_outgoing_only()` 同一个 `if`）、`windows.rs:3468`（`tray_startup`：快捷方式照旧 staged，只是不进 Startup）、`windows.rs:4166/4172`（`run_after_run_cmds` 的开窗 + `--tray`）、`core_main.rs:126`（空参数时不 `run_me(["--tray"])`）、`tray.rs::start_tray`（早退 + `make_tray` 空 icon 字节）、`connection.rs:3027`（不 `run_as_user(["--tray"])`）都与上游等价。
* `apply_baked_server()` 放在 `core_main()` 的 `global_init()` + `load_custom_client()` 之后（`src/core_main.rs:56-71`）⇒ 自定义客户端的 app 名/config 目录已定，写 option 不会落到错的目录；`flutter_ffi.rs:3108/3115`（Android JNI `startServer`/`startService`）在 `start_server(true)` 之前，`push_current_server_options()` 在 android/ios 是空实现（`src/stealth.rs:399`）⇒ JNI 线程上不做桌面 ipc。
* `args[0]`（`core_main.rs:278` 的 uni-link 闸门）安全：它所在 `else` 分支只有在 `!args.is_empty()` 时进入（`:242`），上游同分支自己也是 `args[0] == "--uninstall"`（`:289`）。
* option 推送不会误伤认证/受信任设备：`ipc::set_options()` 先 `remove_preserved_keys()`（只保 `reg-recovery`，`libs/base/src/config/keys.rs:210`），再按整表比较 `changes_authentication()`（`src/ipc.rs:2159`、`src/trusted_devices/policy.rs:43-59`）⇒ 我们发的是「服务端当前表 + 本次改动」，既不会被过滤，也不会被当成认证变更而吊销授权；`CheckIfRestart`（`src/ipc.rs:827-887`）只在 `stop-service`/rendezvous/api-server/websocket 真变时重启 mediator —— 正是 `--stealth server` 想要的效果。option 键名没有白名单，`stealth-*` 能原样存。
* `--stealth authorize` 的取值都有出处：`approve-mode=password`（`src/ui/cm.tis:46`：`!= 'password'` 才显示「接受」按钮 ⇒ 密码模式正是无头 CM 需要的）、`verification-method=use-permanent-password`（`src/ui/index.tis:998`）、`allow-hide-cm`（`src/hbbs_http/sync.rs:646`）、`hide-tray=Y`（`keys::OPTION_HIDE_TRAY`）。CLI 侧依赖的 `--set-id`/`--get-id`/`--password`/`--silent-install` 确实存在（`core_main.rs:545/542/503/335`）。
* Dart/Kotlin 单一真值：Dart `bind.mainGetBuildinOption('stealth-mode')` → `src/flutter_ffi.rs:2669 main_get_buildin_option` → `ui_interface::get_builtin_option`（`:252`）→ `crate::get_builtin_option`（`src/lib.rs:44 use common::*;` 把它带进 crate 根）→ `src/common.rs:2707` 的 `stealth-mode` 特判；`flutter_ffi.rs` 只 glob 导入 `ui_interface::*`，不会和 `common::get_builtin_option` 撞成歧义。Kotlin `FFI.getBuildinOption`（`flutter/android/app/src/main/kotlin/ffi.kt:28`）同一实现；`FFI` 类初始化时 `System.loadLibrary("rustdesk")`（`:12`）⇒ 不会出现 `UnsatisfiedLinkError`。
* Android：`RECEIVER_NOT_EXPORTED`（API 33）只在 `TIRAMISU` 分支里、`CATEGORY_MINIMAL`（API 24）只在 `N` 分支里、`VISIBILITY_SECRET`(21)/`PRIORITY_MIN`(11) 低于 `minSdkVersion 22`，`compileSdkVersion 36`（`flutter/android/app/build.gradle:86,103,104`）⇒ `lintVitalRelease` 的 NewApi 不会拦；`isStart`/`isAudioStart` 是 companion 属性（`MainService.kt:263-266`），有会话在跑就不动 `FFI.startService()`；注册在 `onCreate` 末尾且 `stealthMode()` 才注册（`:327-329`），`onDestroy` 反注册（`:333`）。
* `NoUiCm`：`InvokeUiCM` 恰好 8 个必须实现的方法（`src/ui_cm_interface.rs:185-201`），全部实现；`Client` 就在该模块里（`:130 pub struct Client`）⇒ `crate::ui_cm_interface::Client` 可解析；`ConnectionManager { ui_handler }` 字段名对得上（`:180`）。
* 硬版资源侧（本轮）：`res/{icon,tray-icon}.ico` 766 B、`flutter/windows/runner/resources/app_icon.ico` 766 B、Android `mipmap-*` 已空白，`flutter/assets/icon.svg`/`res/scalable.svg` 是 1×1 空 svg；除 iOS `AppIcon`（见 8.1）之外没有 >300 B 的品牌位图；被 `git rm` 的 `res/{logo,design,rustdesk-banner,mac-tray-*}` 只在 `stealth/*.ps1|sh` 的说明/列表里出现，无构建脚本引用。
* 硬版 `build.rs` 里 `build_manifest()`/`winres`/`RUSTDESK_ICON` 已删干净，flutter 的图标/版本资源来自 `flutter/windows/runner/{Runner.rc,resources/app_icon.ico}`，不受影响；`src/` 里 `not(feature = "flutter")` 已归零（不会走到已删的 `src/ui.rs`）。

### 8.3 仍然不变的限制（补充 7.3）

1. 无头 `--cm` 在 macOS/Linux 上现在靠 `std::process::exit(0)` 收尾（8.1 #3），**依然没有实机验证**：`--cm` 由服务在用户会话里拉起，退出后由服务端重新 spawn，这条链得在真机上跑一次看进程数是否稳定。
2. `--whiteboard` 的闸门用的是 `allow_client()`（`core_main.rs:798`）：白板是「本机会开窗」的动作，语义上更接近 `allow_ui()`；因为白板属于客户端侧能力（要主动连出才用得到），按 `allow_client` 关更保守，保持现状。
3. `--silent-install` 成功后的 Windows Toast（`core_main.rs:342-355`）仍在：首次授权阶段本来就允许有界面，且那时 `stealth-authorized` 还没写，过滤也无意义。
