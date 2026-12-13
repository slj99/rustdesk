# 隐密模式（stealth）补丁说明

分支：`stealth`（基线 = fork `slj99/rustdesk` = 上游 `rustdesk/rustdesk` master `3f009d1`，v1.5.5，fork 本身零改动）。
`libs/hbb_common` 是子模块：编译前先 `git submodule update --init --depth 1`（本补丁不改子模块一行）。

目标：**装完之后屏幕上不再出现任何页面、标志、图标**；首次授权（安装 + 装服务 + 设固定密码）之后只有后台进程在跑，并且开机自动激活。

本文件讲的是**软版**（分支 `stealth`，只加闸门不动结构）。想把 sciter UI / 托盘 / 白板 / 品牌资源
连代码带依赖一起铲掉，看**硬删版**：分支 `stealth-hard`，说明在 `stealth/README-HARD.md`
（含逐项删除依据、保留项理由、CI 影响）。

---

## 1. 开关与判定点

| 层 | 位置 | 取值 | 含义 |
|---|---|---|---|
| 编译期 | `Cargo.toml [features] stealth` | `--features ...,stealth` | 编进隐密版：所有进程默认隐密，除非运行时写 `stealth-mode=N` |
| 运行期 | option `stealth-mode` | `Y` / `N` | 普通版可开（`=Y`）；隐密版可临时关（`=N`，调试用）。未设置 ⇒ 跟随编译期 |
| 首次授权标记 | option `stealth-authorized` | `Y` | 由 `--stealth authorize` 写入；写了之后**任何进程都不再创建窗口** |
| 逃生口 | option `stealth-allow-ui` / 环境变量 `HOSTCORE_STEALTH_UI=1` | `Y` / `1` | 维护时临时开窗（前者持久，已安装时经 `--stealth allow-ui` 同时写服务端配置 ⇒ 全机生效；后者只对那一次进程有效） |
| 控制端能力 | option `stealth-allow-client` | `Y` | 放开主动连出（`--connect`、uni-link、白板），用 `--stealth allow-client`。默认关：纯被控端 |

判定集中在 `src/stealth.rs`：`is_stealth()` / `is_authorized()` / `allow_ui()` / `allow_client()`；纯判定核 `stealth_active(build, mode, env_ui)` 有单测（`cargo test --lib stealth`）。

Flutter / Kotlin 读同一个源，不新增 FFI、不用重生成 bridge：
`src/common.rs::get_builtin_option()` 对 key `stealth-mode` 特殊应答 ⇒ Dart `bind.mainGetBuildinOption(key:'stealth-mode')`（封装成 `flutter/lib/common.dart::isStealthMode()`）、Kotlin `FFI.getBuildinOption("stealth-mode")`（`MainService.kt`）都走这条路。

命令行（`src/core_main.rs` 的 `--stealth` 分支 → `src/stealth.rs::cli()`）：

```
rustdesk --stealth                              # = status
rustdesk --stealth status                       # build/active/authorized/approve-mode/id + 服务器 baked/current
rustdesk --stealth on|off                       # 运行时开关（本机 + 通过 IPC 写服务端配置）
rustdesk --stealth authorize --password <pw>    # 首次授权，见下
rustdesk --stealth server <id-server> <key> <api> <relay>   # 设中继（`-` = 不改那一项）；同时 IPC 推给服务
rustdesk --stealth pin Y|N                      # Y（默认）= 每次启动重申预定义服务器；N = 不再重申
rustdesk --stealth allow-ui|deny-ui             # 临时允许/禁止开窗（已安装时同时写服务端配置，全机生效）
rustdesk --stealth allow-client|deny-client     # 放开/收回主动连出（默认收回）
rustdesk --stealth reset                        # 清掉授权标记 ⇒ 首次运行窗口回来
```

### 1.1 预定义中转服务器（开机即连，不靠手填）

编译期烘进二进制（`src/stealth.rs` 的 `option_env!` 常量 `BAKED_SERVER/BAKED_KEY/BAKED_API_SERVER/BAKED_RELAY_SERVER`）：

```powershell
$env:HOSTCORE_STEALTH_SERVER = 'rs.example.com'   # ID/rendezvous 服务器（不带端口，默认端口 21115）
$env:HOSTCORE_STEALTH_KEY    = '<该服务器的公钥>'  # web console / pk 后端拿到的 key
$env:HOSTCORE_STEALTH_API    = 'https://api.example.com'
$env:HOSTCORE_STEALTH_RELAY  = '1.2.3.4:21117'    # 可选：固定中继，省去选举
powershell -ExecutionPolicy Bypass -File stealth\build-windows.ps1 -Server rs.example.com -Key '<key>' -Api https://api.example.com -Relay 1.2.3.4:21117
```

四个变量都可不设 ⇒ `BAKED_*` 为空 ⇒ 行为与原来完全一致，改由 `--stealth server ...` 设一次。

「故意没有这个值」写成哨兵：Windows 环境块装不下空变量（PowerShell `$env:X=''` 等于删变量），所以 `-Key ''` 这类请求由 `stealth/identity-env.ps1` 写成 `none`。`src/stealth.rs` 的 `baked_value()` / `server_options()`（1.75 的 `const` 里不能 `match` `&str`，只能在用值的地方折叠）把 `none`/`-` 折成空串；`clear_sentinel_options()` 再把**老版本写进配置的那个词**清掉（否则 `key = 'none'` 会变成每次连接都用的垃圾公钥）。单测：`a_baked_network_value_is_never_the_no_value_sentinel`、`a_no_value_sentinel_left_in_a_config_by_an_earlier_build_is_cleared`。

写入时机（`apply_baked_server()`，只在值不同才写；`has_baked_server()==false` 时仍会做一次哨兵清理）：

| 进程 | 调用点 |
|---|---|
| Windows 服务 `--service`、`--server`、`--cm`、`--tray`、便携版、Flutter runner | `src/core_main.rs`（`load_custom_client()` / `bootstrap()` 之后第一件事）⇒ Windows 走 `rustdesk_core_main_args`（`src/flutter.rs:151`）、Linux 走 `flutter/linux/main.cc:59` 的 `rustdesk_core_main`、macOS 走 `flutter/macos/Runner/MainFlutterWindow.swift:59` 同名符号，全部覆盖 |
| Android 开机（`MainService.onCreate` → JNI）| `src/flutter_ffi.rs::Java_ffi_FFI_startServer`（`APP_DIR` 刚设完，配置路径已正确） |
| Android 手动/亮屏唤起 | `src/flutter_ffi.rs::Java_ffi_FFI_startService` |
| 首次授权 | `apply_lockdown()` 先 `apply_baked_server()`，再 `push_current_server_options()` 经 `ipc::set_options` 写进服务自己的配置（Windows 服务读系统 profile 的配置，必须两边都写） |

option 键就是上游那四个：`custom-rendezvous-server` / `key` / `api-server` / `relay-server`（`libs/base/src/config/keys.rs:74/80/82/155`），所以自建服务器上的 web console、`--config`、custom client 的内置 option 全都兼容。

优先级与改法：

- **编译期的值最大**：默认（`stealth-pin-server` ≠ `N`）每次启动把配置里的值改回 baked 值 ⇒ 现场改配置/手填 UI 都会在下次启动被覆盖，这正是「开机预定义」的含义。
- 想用**非编译期**的服务器：`rustdesk --stealth server <host> <key> <api> <relay>`（写本机 + IPC 推服务）。若该二进制里有 baked 值，先 `rustdesk --stealth pin N`，否则下次启动会被 baked 值覆盖。
- custom client 的 `custom.txt` 也能写 `id-server`/`key`；baked 值会覆盖它（`apply_baked_server()` 在 `load_custom_client()` 之后跑）。
- `build.rs` 已加 `cargo:rerun-if-env-changed=HOSTCORE_STEALTH_{SERVER,KEY,API,RELAY}`，换服务器不会命中旧的目标文件。
- 核对：`rustdesk --stealth status` 会打印 `baked=` 与 `current=` 四行；Android 上看日志文件 `<files>/log/rustdesk2.txt` 里的 `stealth: predefined server applied, N of 4 options written`。

`--stealth authorize` 做的事（`src/stealth.rs::authorize()`）：
1. 要求已安装 + 管理员/root；
2. 设固定密码（`ipc::set_permanent_password`）；
3. 写 `LOCKDOWN_OPTIONS`（本机配置 + `ipc::set_options` 写进服务配置，两边都写）：
   `approve-mode=password`、`verification-method=use-permanent-password`、`allow-hide-cm=Y`、`hide-tray=Y`、`enable-check-update=N`、`allow-auto-update=N`、`stop-service=`（空）、`stealth-mode=Y`，外加 `stealth-authorized=Y`；
   —— 前三个正好让 `hostbase::password_security::hide_cm()` 返回 true（`libs/hostbase/src/password_security.rs:88-92`），即上游官方「隐藏连接管理窗」的条件；我们比它更彻底：窗口根本不建。
4. `platform::install_service()`（Windows `sc create <app> … "--service" start= auto`；Linux `systemctl enable`；macOS LaunchDaemon）。Windows 分支最后 `std::process::exit(0)`，不返回。

> 为什么编译期 feature 才是主开关：option 存在**每个用户自己的**配置文件里，Windows 上服务进程（SYSTEM）读的是自己的配置；feature 编在二进制里，`--service`/`--server`/`--cm`/`--tray`/GUI 每个进程看到的都一样。运行期开关和授权标记只是逃生口和首屏豁免。

#### 实测：把「连接中继」整条链在真 hbbs/hbbr 上跑一遍（2026-12-12，本机）

被测对象就是交付用的那个单文件 `build\out\stealth-soft-portable-windows-x86_64.exe`（烘的是中性身份：`_SERVER=relay.example.com`、`_KEY=none`、端口基座 22116），服务器用的是**上游原版** rustdesk-server 1.1.16（`hbbs -p 22116 -r 127.0.0.1:22117` + `hbbr -p 22117`，首启自己生成 ed25519，公钥 `jNs6QMZNja8eBr+SFpLd4x+z02sHjWZPfna8Xj9UnpY=`）。脚本 `build\test-relay.ps1`（每步都从三个独立地方回读：app 自己的日志、磁盘上的 `<app>2.toml`、hbbs/hbbr 的日志），证据 `build\logs\relay-20261212-163718.log`。

先说明一个本机限制：**同一台机器同一个 app 名只有一个配置目录 ⇒ 只有一个 id**，RustDesk 拒绝连自己的 id，所以「注册 + 关键 + 钉死 + 看门狗」这一段用单身份测，「完整会话（两个 id 过 hbbr）」要第二个身份，见 §9 同日更新。

代码侧逐个环节确认过的点：

| 环节 | 结论（v1.5.5 + 本补丁的实际代码） |
|---|---|
| 烘的值什么时候进配置 | `apply_baked_server()` 三个调用点：`src/core_main.rs:71`（所有桌面进程，**在解析参数之前** ⇒ 服务 / `--server` / `--cm` / `--tray` / 便携版 / CLI 全覆盖）、`src/flutter_ffi.rs:3108`（android `startServer`）与 `:3115`（`startService`）、`--stealth authorize` 的 `apply_lockdown()`（本机 + IPC 推服务两份） |
| 换服务器会不会命中旧对象 | 不会：`libs/hostbase/build.rs` 对 `SERVER/KEY/API/RELAY/PORT_BASE/DOCS/UPDATE_HOST/VER_TYPE` 逐个 `cargo:rerun-if-env-changed`，根 `build.rs:98-104` 对同一组也声明 ⇒ 常量不会陈旧 |
| 端口 | 全部从**一个基座**推导（`libs/hostbase/src/config.rs:183` + `parse_port`）：rendezvous=基座、relay=+1、ws=+2/+3；`check_ws()`（`libs/hostbase/src/websocket.rs:471`）也是按端口算术判定走不走 websocket，不看域名 ⇒ 换基座就整块离开 21115-21119 这个「网络特征块」（`rustdesk-utils doctor <host>` 只会探 21114-21119，本机它全 ERROR ⇒ 说明这台机器上确实没有任何东西落在上游默认块里） |
| 会不会偷偷回落上游公共服务器 | 不会：`Config::get_rendezvous_server()`（`config.rs:1140-1156`）的回退链末端就是烘进二进制的 `RENDEZVOUS_SERVERS`；实测烘 `relay.example.com` 且没网时，日志只有 DNS 解析失败重试，没有任何 `*.rustdesk.com` 连接 |
| `@public` / `/r` | `@public` 取 `RENDEZVOUS_SERVERS[0]`（`src/client.rs:478-486`），即自建中继自己；`/r` 后缀在 `Client::initialize` → `handle_relay_id()`（`src/ui_interface.rs:1680`）里剥掉并置 `force_relay=true` ⇒ 强制过 hbbr（直连/打洞全被跳过），这正是中继会话测试要的 |
| 只有中继、没有 api 时的噪音 | 上游行为：api 地址由 rendezvous 端口 **-2** 推导（`src/common.rs:1310/1332`）⇒ 每几秒 `HTTP POST to http://<relay>:22114/api/sysinfo failed ... trying TCP proxy fallback` + `TCP proxy fallback also failed: Handshake failed: invalid public key from rendezvous server`（fallback 走 hbbs 的 tcp，握手要 api 的签名 key）。它不影响注册与会话；要消掉就设/烘 `api-server`，或者跑平台版 api |

实测结果（都是日志原文，不是「应该如此」）：

1. **注册**：`--stealth pin N` → `--stealth server 127.0.0.1 <key> - -` → 重启 `--server` ⇒ app 日志 `start rendezvous mediator of 127.0.0.1` + `start udp: 127.0.0.1:22116` + `Latency of 127.0.0.1:22116: 0.49ms` + `register_pk of 127.0.0.1:22116 due to key not confirmed`；同一秒 hbbs 侧 `update_pk 217581503 [::ffff:127.0.0.1]:53454 <uuid> <pk>` ⇒ 这台被控端在自建中继上注册上了，id 与 `--stealth status` 报的 `id=217581503` 一致。
2. **key 是真校验**：把 key 换成一把假公钥 ⇒ hbbs 侧**没有**新的 `update_pk`，app 侧 api 的 tcp fallback 报 `Handshake failed: invalid public key from rendezvous server` ⇒ 服务器公钥不是装饰字段。换回真 key 后恢复。
3. **烘的值最大（pin）**：`--stealth pin Y` 后手改 `custom-rendezvous-server = '9.9.9.9'` ⇒ 下次启动被改回烘的 `relay.example.com`（运行期设的 key 保持不变）⇒ 「开机预定义」不会被现场改配置顶掉。想临时换服务器要先 `pin N`（测试里就是这么做的）。
4. **看门狗 + 中继**：杀掉 `--server` 进程后，watchdog 在 20 s 一拍内把它拉回来，新进程**立刻**重新拨 `127.0.0.1:22116`（有一次因 ipc 命名管道还没释放报 `拒绝访问 (os error 5)` 自行退出，下一拍又起一个稳定的）⇒ 反杀链路和注册链路是接在一起的，不是各自成立。

顺带查出两块**新的品牌/外发残留**（已进 §7）：STUN 服务器仍是上游默认（`stun.cloudflare.com` / `stun.nextcloud.com` / `stun.antisip.com` ⇒ 每次启动有外发 DNS/UDP）、IPv6 打洞失败时的 `nip.io` 回退（`libs/hostbase/src/socket_client.rs:311`）。

#### 实测（续）：两个身份、强制 `/r` 过 hbbr 的完整会话

上面单身份测不了「会话」这一步：桌面 id 是 **MAC 推导**的（`libs/hostbase/src/config.rs:1276-1299 get_auto_id()`，取 `mac_address::get_auto_id()` 后 3 字节 `& 0x1FFFFFFF`）⇒ **同一台机器上换多少个身份都同一个 id**（本机两个身份都是 `217581503`）。于是第二轮改成两个身份（被控端 = 交付用 soft 单文件 `%APPDATA%\DeskRelay`，控制端 = 12-10 的 hard 单文件 `%APPDATA%\RustDesk`，它的 `RENDEZVOUS_PORT` 常量还是 21116 ⇒ 运行期 `--stealth server 192.168.1.126:22116 <key> - -` 必须写显式端口），脚本 `build\test-relay-session.ps1`。

一次过之前踩了五个坑，都是**环境 / 上游行为**（不是本补丁）的，值得记下来，否则同样会「hbbr 建链瞬间两端同时失败」：

1. **hbbr 把回环来源的 relay 请求当成自己的管理控制台**（rustdesk-server 1.1.16 `src/relay_server.rs::handle_connection`：`if !ws && ip.is_loopback() { check_cmd(..); return }`）。两端都注册在 `127.0.0.1` 时，relay 连接从 `127.0.0.1` 来 ⇒ hbbr 读一行「命令」、回空、关掉连接，**配对根本不发生**。症状（`build\logs\relay-session-20261212-170016.log`）：客户端 `47.79ms used to establish Relay connection with TCP punch` 紧跟 `Connection closed: Reset by the peer(0)`，服务端 `Failed to create relay connection ... (os error 10053)`，且 **hbbr 日志一行都不增**（它的 `handle_connection` 在这条分支上不写日志）。修法 = 让两端注册到 **LAN 地址**（`hbbs -p 22116 -r 192.168.1.126:22117`，本机连过去的 local endpoint 就不是回环），或走 websocket 口（22119，`ws` 分支不受该特例影响）。
2. **要第二个 id 只能手改配置**：上游 `--change-id` 被「已安装 + root」闸挡住（绿色版用不了）⇒ 直接在 `<App>.toml` 里写明文 `id = '160000001'` **并删掉 `enc_id` 行**（`Config::load()` 的采纳条件见 `config.rs:845-876`：`id` 非空 + `enc_id` 为空 + `id` 本身不是密文，然后它自己把明文重新加密回 `enc_id`）。写文件必须**不带 BOM**：PowerShell `Set-Content -Encoding UTF8` 带 BOM ⇒ toml 解析失败 ⇒ 整个配置被当默认值 ⇒ id 又被生成成 MAC 那个。验证 = `--get-id`。
3. **hbbs 自己也用 `%APPDATA%\RustDesk\config`**（它日志里 `DB_URL=C:\Users\hiim\AppData\Roaming\RustDesk\config\db_v2.sqlite3` 就是证据）并在启动时按自己的 MAC 重写 `RustDesk.toml` 的 id ⇒ 上一步改好的明文 id 会被**下一次 hbbs 启动**冲掉（本会话前反复失败就是这一条）。实测：重启 hbbs 前后该文件 sha256 由 `9D808DAE…` 变成 `B5ADCE85…`、`enc_id` 又变回 MAC 那把；但 `key_pair` 不动（与 17:12 的备份逐字节一致）⇒ 被冲掉的只有 id。顺序必须是：先起 hbbs/hbbr，**再**改 id。真实交付不会有这问题（我们的 app 名不是 `RustDesk`，配置目录不撞）。
4. **`pk mismatch, fall back to non-secure` 不是 uuid 归并**，是 hbbs 库里残留的旧 pk。机制（rustdesk-server 1.1.16 `rendezvous_server.rs::handle_udp` 的 `RegisterPk` 分支 + `get_pk()`）：pk 按 **id** 存（`PeerMap` + `db_v2.sqlite3`），uuid 只当防伪用（不一致回 `UUID_MISMATCH`）；这台机器上两个身份**先后都叫过 217581503**，所以库里那条记录的 pk 是旧的，被控端的 `register_pk` 直到 17:18:14（会话之后 13 s）才把它更新上去（`update_pk 217581503 …` 那条日志就是）⇒ 那次握手降级。id 改对之后重跑（17:22:08）整场**没有** `pk mismatch`，走的是 pk 验签通过、`set_negotiated_key()` 那条分支；第三轮（`relay-baked-20261212-173712.log`）更直接：先把 hbbs 的 `db_v2.sqlite3(-wal/-shm)` 删掉再起服务，两端各自 `register_pk`，握手同样干净 ⇒ 定性成立（脚本 `build\test-relay-baked.ps1 -FreshDb`）。
5. **uuid 确实是机器级**（`hostbase::get_uuid()` = `machine_uid::get()`，Windows 读 `MachineGuid`）⇒ 同机两身份同一个 uuid（日志里都是 `6baf0a73-e474-4009-bf38-ec5aa98ef9af`）。这是上游行为、真实部署两端本来在不同机器，本补丁不动；但它是一个会发给中继的**机器级标识**，已记进 §7 残留。

跑通的那一遍（`build\logs\relay-session-20261212-172144.log`，两端 `RUST_LOG=debug`，`--connect 217581503/r --password 123456`）：

| 位置 | 日志原文 |
|---|---|
| hbbs | `update_pk 160000001 [::ffff:192.168.1.126]:51356 <uuid> <pk-A>`、`update_pk 217581503 ... <pk-B>` ⇒ 两个身份都注册在自建中继上，pk 各不相同 |
| 控制端 | `#1 TCP punch attempt with 192.168.1.126:52751, id: 217581503` → `19 ms used to TCP punch hole, relay_server: 192.168.1.126:22117` → `#1 request relay attempt ... uuid: 2e478354-...` → `22.2278ms used to establish Relay connection with TCP punch` → `TCP punch secure_connection ok` → `handle_peer_info :PeerInfo { username: "hiim", hostname: "atom", version: "1.5.5", ... }` → `Received first video frame` |
| hbbr | `New relay request 2e478354-... from [::ffff:192.168.1.126]:52756` → `Relayrequest 2e478354-... from [...]:52755 got paired` → `Both are raw` → 40 s 后会话结束 `Relay of [...]:52755 closed` ⇒ 画面/键鼠确实过 hbbr，不是打洞直连 |
| 被控端（交付用的 soft 单文件，只有 `--server` + 无头 cm，GUI 从未出现） | `#359 Connection opened from 192.168.1.126:52753.` → `stealth: starting headless connection manager` + `Started ipc_cm server at path: \\.\pipe\DeskRelay\query_cm` → `new video service: monitor0` → `connection count: 1, used preference: Auto, encoder: AV1` → 收尾 `cm ipc connection closed from connection request` |

⇒ 「烘服务器 / 只连自建中继 / 强制过 hbbr / 无头被控 + 固定密码自动放行 / 反杀复活」这套东西在真 hbbs+hbbr 上是**端到端成立**的；剩下的缺口只有 CI 额度（`targets=all` 未在新 sha 复绿）和 hard 变体的本轮同步（见 §9）。

#### 实测（续 2）：控制端的中继**只来自二进制**（零运行期配置）

上面两轮的「控制端」都是 12-10 那个 hard 老包（它的烘值是上游默认 ⇒ 必须运行期 `--stealth server` 补一刀）。这一轮换成正经烘过中继的第二身份 `RelayPeer`：`stealth\identity-env.ps1` 用 `-Server 192.168.1.126:22116 -Key <hbbs 的公钥>` 编出来的包（`build\out\peer-relaypeer\`，这台身份端口基座仍是上游 21116，所以烘进去的服务器串**必须带显式端口**）。脚本 `build\test-relay-baked.ps1`，证据 `build\logs\relay-baked-20261212-173712.log`：

- `--stealth status`，此前**没写过任何运行期中继配置**：`build=true active=true`、`server: pinned=true baked="192.168.1.126:22116" current="192.168.1.126:22116"`、`key: baked="<hbbs 公钥>" current=` 同一个值 ⇒ 配置目录是新的，中继和 key 全靠编译期常量在跑。
- 起 `--server` 后它自己拨上 hbbs：`start rendezvous mediator of 192.168.1.126:22116` + `register_pk of 192.168.1.126:22116 due to key not confirmed` + `Latency of 192.168.1.126:22116: 1.698ms`；hbbs 侧两条 `update_pk 160000002 <uuid> <pk-C>` / `update_pk 217581503 <uuid> <pk-B>`（这次先把 hbbs 的 `db_v2.sqlite3` 清了，见坑 4）。
- `--connect 217581503/r --password <pw>`（命令行里只有 id，没有服务器）⇒ 控制端 `#1 request relay attempt ... relay_server: 192.168.1.126:22117, secure: true` → `1.3236ms used to establish Relay connection with TCP punch` → hbbr `Relayrequest 275d2128-... got paired` + `Both are raw` → 控制端 `Received first video frame`；被控端（交付用的 soft 单文件）`stealth: starting headless connection manager` + `Got new connection`，进程表里同时多出 `stealth-soft.exe --cm` ⇒ 无头 cm 是被连上时现起的，GUI 始终没出现。
- 一个小观察（上游行为，不是本补丁）：第一发 `New relay request 7fe73f7e-...` 在 hbbr 里没配对，客户端 `Connection closed: Reset by the peer(0)`，1 s 后第二发才成环。原因是同网段时（日志里 `is_local: true`）客户端同时试 hbbs 给的 local addr 和 relay，`create_relay` 被这次抢跑消耗 ⇒ 上游为此专门协调了一个新 uuid（`src/client.rs:1126-1131` 的注释就是讲这个），重试把它兜住了。

---

## 2. Rust 改动清单

| 文件 | 改动 |
|---|---|
| `Cargo.toml` | 新增 feature `stealth = []`（纯附加，普通版行为一字不变） |
| `src/stealth.rs` **新** | 上述开关、`LOCKDOWN_OPTIONS`、预定义服务器（`BAKED_*` + `SERVER_OPTIONS` + `baked_value()`/`server_options()` 哨兵折叠 + `clear_sentinel_options()` + `apply_baked_server()` + `push_current_server_options()`）、`ensure_background()`、无头 CM（`NoUiCm` + `run_headless_cm()`）、看门狗（`run_guard()`/`ensure_guard()`/`revive_listener()`/心跳文件 + pid 判活/`listener_up()`/`should_start_listener()`/每拍重读开关）、`--stealth` 子命令与 `authorize()`、单测 |
| `src/lib.rs` | `pub mod stealth;` |
| `src/common.rs` | `get_builtin_option()` 对 `stealth-mode` 直接应答（Rust 与 Flutter/Kotlin 同一事实源） |
| `src/core_main.rs` | ① 空参数 / 空 uni-link 启动：隐密 + 已授权 ⇒ `ensure_background()` 后 `return None`（**根本不建窗口**）② `--tray`：不建托盘 ③ `--cm`：起**无头连接管理** ④ 新增 `--stealth` 子命令 ⑤ 空参数时自动拉 `--tray` 的分支跳过 ⑥ 主动连出（`--connect` 等 `_is_flutter_invoke_new_connection`）默认拒绝 ⑦ uni-link（Win/mac/Linux）默认拒绝 ⑧ `--whiteboard` 不开窗 ⑨ `--silent-install` 的 Toast 不发 ⑩ **`apply_baked_server()`：每次启动写预定义中继（见 §1.1）** |
| `src/flutter_ffi.rs` | Android JNI `Java_ffi_FFI_startServer`（开机路径）与 `Java_ffi_FFI_startService` 里先 `apply_baked_server()` 再起服务 |
| `src/tray.rs` | `start_tray()` 隐密下直接 return（macOS 菜单栏图标同样没了）；`stealth` feature 下 `res/tray-icon.ico`、`res/mac-tray-*.png` 的字节**不再嵌进二进制** |
| `src/server/connection.rs` | `try_start_cm_ipc()` 里不再 `run_as_user(["--tray"])` |
| `src/platform/windows.rs` | 安装脚本不写 `%PROGRAMDATA%\Microsoft\Windows\Start Menu\Programs\Startup\<app> Tray.lnk`（`install_me` 与 `get_install_service_commands` 两处）；`run_after_run_cmds` 不拉 `--tray`、只有未授权才开新窗口 |
| `build.rs` | sciter/`inline` 版图标可用 `HOSTCORE_ICON` 覆盖（flutter 版图标来自 runner 资源，见 §4）；`cargo:rerun-if-env-changed=HOSTCORE_STEALTH_{SERVER,KEY,API,RELAY}`（`option_env!` cargo 追不了）；导出 `BUILD_APP_NAME`/`BUILD_ORG`（见 §2.1） |
| `libs/hostbase/**` | **子模块已 vendor 进父仓库**（`git rm --cached libs/hbb_common` + 删 `.gitmodules`）⇒ 中继地址、公钥、端口、文档链接、APP_NAME/ORG、ver-type 都能改，不必 fork 子模块、不必第 5 枚 patch。`build.rs` 读 `HOSTCORE_STEALTH_*` 导出 `HBB_IDENTITY_*`；`src/config.rs`：`DEFAULT_APP_NAME`/`DEFAULT_ORG`、`LINK_DOCS_*`（含 `LINK_DOCS_MAC_PERMISSION`/`LINK_DOCS_WAYLAND`/`LINK_DOCS_LOGIN_SCREEN`）、`RENDEZVOUS_SERVERS`/`RS_PUB_KEY`、四连端口 `RENDEZVOUS_PORT`+0..3（`parse_port()` 在 1.75 的 `const` 里手解数字）、`HELPER_URL` 键名去品牌、`Config::get_option_from_file()`（绕过进程内 `CONFIG2` 缓存读文件，看门狗每拍用它 ⇒ `--stealth guard off` 能让**已在跑**的看门狗自己退，见 §2.2）；`src/lib.rs`：`VER_TYPE_*` + 更新检查 URL |
| `src/common.rs` | `PORTABLE_APPNAME_RUNTIME_ENV_KEY` = `RUNTIME_APPNAME`（packer→payload 的环境变量名也不带品牌）；`is_rustdesk()` 比 `DEFAULT_APP_NAME`；新增 `api_port()`（= `RENDEZVOUS_PORT - 2`，取代硬编码 `:21114`） |
| `libs/portable/build.rs` | 单文件 packer 自己的 PE 版本资源（`ProductName`/`FileDescription`/`InternalName`/`OriginalFilename`/`CompanyName`/`LegalCopyright`）用 `set()` 覆盖掉 `Cargo.toml` 的 `[package.metadata.winres]`（`winres::WindowsResource::new()` 先读 Cargo.toml，后 `set()` 赢；空串 = 整个条目不写）。名字来自 `HOSTCORE_STEALTH_APP_NAME`/`_ORG`，不设则退回上游。不加这条，23 MB 单文件 exe 的属性页仍写「RustDesk Remote Desktop / Purslane Tech Pte. Ltd.」 |
| `stealth/windows-brand.ps1` **新** | 桌面 exe 的 PE 版本资源改写器（`flutter/windows/runner/Runner.rc` 六个字段），身份取自 `HOSTCORE_STEALTH_APP_NAME`/`_ORG`；`-Mode restore` 用 `git checkout` 还原。CI windows 腿（`Brand the desktop version resource`）与本机 `build/local-windows-build.ps1`（`windows-brand` / `windows-brand-restore` 两步）都调它，`stealth/strip-assets.sh` 从此**只**管品牌图，不再动 `Runner.rc`（一个文件只让一个写入者碰）；`stealth/strip-assets.ps1 -NeutralizeVersionInfo` 也改成调它 |
| `src/lang.rs` + `src/lang/*` | 只留 `en/cn/tw`（删 51 个语言文件＝二进制里最大的品牌串来源）；表内**值**里的产品名一律换成 `%APP%`（键不动，查表仍按英文原文）；文档链接换 `%DOCS_MAC%`/`%DOCS_WAYLAND%`；`translate_locale()` 运行时替换成 `get_app_name()` / `LINK_DOCS_*`；单测改成「值里不得出现产品名」「占位符不得凭空出现」「docs 键必须用占位符」「`translate()` 会填掉 `%APP%`」 |
| `src/rendezvous_mediator.rs` | 测试里的 relay 地址走 `relay_addr()`（用 `hostbase::config::RELAY_PORT`），不写死 `:21117` |
| `src/platform/windows.rs` | `get_create_service()` 追加 `sc failure … restart/5s/30s/60s` + `sc qservice`（反杀 §2.2）；`portable_service_logon_helper_paths()` 的目录/文件名、`try_remove_temp_update_files()` 的前缀都跟着 APP_NAME |
| `flutter/windows/runner/service_control.h` | `InstallService()` 调 `ConfigureFailureActions()`（`ChangeServiceConfig2W`，API 装服务那条路同样有恢复动作） |
| `src/privacy_mode/win_topmost_window.rs`、`src/platform/windows/verified_update.rs`、`libs/portable/**` | 窗口类名/进程名/更新文件前缀改走 `env!("BUILD_APP_NAME")`；packer 魔数 `b"rustdesk"`→`b"PKGDATA1"`、PE 资源名 `RDPKG`→`PKGDATA` |

### 2.1 身份 / 网络：一个环境变量改全部名字

单一源头 = **编译期 env**（不是 `option_env!`，因为 cargo 会把 `cargo:rustc-env` 值算进 fingerprint，改名才会重编；`option_env!` 看不见 ⇒ 改名后静默复用旧 obj）。

| 变量 | 导给谁 | 决定的东西 |
|---|---|---|
| `HOSTCORE_STEALTH_APP_NAME` | `HBB_IDENTITY_APP_NAME` + `BUILD_APP_NAME`（root/portable build.rs） | 配置/日志目录、配置文件名、服务名 + DisplayName、防火墙规则名、ipc 管道 / unix socket、窗口标题、uni-link scheme、logon helper 目录/文件、更新临时文件前缀、单文件 packer 的解压目录名与杀进程名、**两个 exe 的 PE 版本资源**（`Runner.rc` 走 `stealth/windows-brand.ps1`，packer 走 `libs/portable/build.rs`，见 §4） |
| `HOSTCORE_STEALTH_ORG` | `HBB_IDENTITY_ORG` | macOS `ORG`；Android 包名前缀（gradle）；PE 版本资源的 `CompanyName`（上游是 `Purslane Tech Pte. Ltd.`） |
| `HOSTCORE_STEALTH_PORT_BASE` | `HBB_IDENTITY_PORT_BASE` | `RENDEZVOUS_PORT`=base、`RELAY`=+1、`WS_*`=+2/+3、`api_port()`=base−2。自建 hbbs/hbbr 要用同一组端口跑 |
| `HOSTCORE_STEALTH_DOCS` | `HBB_IDENTITY_DOCS` | `LINK_DOCS_*` 四个链接；**空值** = 译文里的帮助链接渲染成空串。Windows 环境块装不下空变量（`$env:X=''` 等于删变量），所以「不要文档主机」要写成哨兵 `none`（`build.rs` 映射成空串）；`identity-env.ps1 -Docs ''` 与 CI 的 `inputs.stealth-docs \|\| 'none'` 就是干这个的 |
| `HOSTCORE_STEALTH_SERVER` / `_KEY` | `HBB_IDENTITY_*` | `RENDEZVOUS_SERVERS` / `RS_PUB_KEY` ⇒ `rs-ny.rustdesk.com` 与内置公钥根本不进二进制 |
| `HOSTCORE_STEALTH_UPDATE_HOST` / `_VER_TYPE` | `HBB_IDENTITY_*` | 更新检查 URL 与 `rustdesk-client`/`-server` 两个类型名（`_VER_TYPE` 同样认 `none` 哨兵 = 两个类型名都留空） |
| `HOSTCORE_STEALTH_APP_ID` / `_APP_LABEL` / `_NATIVE_LIB` | gradle（`flutter/android/app/build.gradle`） | apk 包名 / 启动器标签 / `lib<名字>.so`（见 §3.1） |
| `HOSTCORE_STEALTH_ICE_SERVERS` / `_PUNCH_DOMAIN` / `_PUBLIC_DOMAIN` | `HBB_IDENTITY_*`（`libs/hostbase/build.rs`）| 上游内置的公共 STUN 列表（`stun.cloudflare.com` / `stun.nextcloud.com` / `stun.antisip.com` …）、打洞失败时拼 `<v4>.<域>` 查 AAAA 的域（上游 `nip.io`）、以及「哪些主机算上游公共网络」的判定域（`is_public()`、api 兜底 URL、`is_our_rendezvous()`）。**空值 / `none` = 一个公共端点都不连** ⇒ 只连自建中继（§7「外发网络特征」）|
| `HOSTCORE_STEALTH_UPSTREAM_APP_NAME` / `_UPSTREAM_ORG` | `BUILD_UPSTREAM_APP_NAME` / `BUILD_UPSTREAM_ORG`（root `build.rs`）| 「这个构建是不是上游自己的客户端」的**判定值**：`is_custom_client()`、macOS 更新包 id（`public_macos_bundle_id()`）、release tag 解析、updater 的 owner/repo 校验、2FA `issuer()`、tabbar 的 deep-link 前缀都问它，源码里不再写死字面量。`identity-env.ps1` 在传了 `-App` / `-Org` 时写 `none` ⇒ 判定为自定义客户端 |

上游默认值全部保留为 fallback ⇒ 变量不设 = 完全等同上游构建。
派生名（目录、服务名、防火墙规则、ipc、窗口标题、scheme）都在运行时从 `APP_NAME` 长出来，所以只有上表这几个变量需要设。
编译脚本统一走 `stealth/identity-env.ps1` 的 `Set-StealthIdentity`（`build-windows.ps1` / `build-android.ps1` / `build-macos-cross.ps1` 同一个入口，别让三处漂移）。CI 用 workflow inputs `stealth-app` / `stealth-org` / `stealth-port-base` / `stealth-docs` / `stealth-ver-type`（默认值即本机试用的 `DeskRelay` / `com.deskrelay` / `22116` / 无 docs）。

本机试用值（最终名字未定稿）：`DeskRelay` / `com.deskrelay` / 端口基座 `22116` ⇒ 配置目录 `%APPDATA%\DeskRelay`、服务名 `DeskRelay`、direct-access 端口 `22118`。

### 2.2 反杀（杀软/端点工具杀掉后自己回来）

| 层 | 位置 | 做法 |
|---|---|---|
| 服务恢复动作 | `src/platform/windows.rs::get_create_service()` | `sc failure <app> reset= 86400 actions= restart/5000/restart/30000/restart/60000` + `sc qservice`（把「起来就退」也算快速失败 ⇒ 恢复动作继续生效）。延迟递增 ⇒ 反复杀我们的人变不成重启风暴，计数器每天清一次 ⇒ 第三档用不尽 |
| API 装服务那条路 | `flutter/windows/runner/service_control.h::ConfigureFailureActions()` | 同一组恢复动作，`ChangeServiceConfig2W(SERVICE_CONFIG_FAILURE_ACTIONS)`；`CreateServiceW`/`OpenServiceW` 多要 `SERVICE_CHANGE_CONFIG` |
| 桌面看门狗（双进程互守护） | `src/stealth.rs::run_guard()/ensure_guard()/revive_listener()` | `--stealth guard [on\|off\|status\|<slot>]`。`GUARD_SLOTS=2`、`GUARD_INTERVAL_SECS=20`：两个看门狗互相看守，谁没了另一个 20s 内拉回来；`revive_listener()` 先 `sc start <app>`（装了服务）再保证有 `--server` 在听（绿色版没服务，这条就是全部）。由 `--server` 与 `ensure_background()` 挂上 |
| 看门狗怎么认对方 | 同上，`guard_lock()/guard_running()/claim_guard_slot()/guard_pid_alive()` | **心跳文件** `<log 目录>/guard-<slot>.lock`（内容=pid，每拍重写），不是扫进程名：单文件版 payload 跑在解压目录里，两次启动路径不同，扫 exe 路径/参数认不出彼此。锁目录在各平台都是按用户的（`%APPDATA%`、`/tmp/<app>-<uid>`、`~/Library/Logs/<app>`）⇒ 同一台机器两个用户不互抢槽位。判定「活着」= 心跳没超过两个周期 **且** 文件里的 pid 还在（`guard_pid_alive()` 走 `hostbase::sysinfo`）：只看时间戳的话，被杀掉的看门狗留下的新文件会把槽位再占 40s，两个一起被杀时没人清文件 ⇒ `--stealth guard on` 在这个窗口里会以为看门狗好好的、什么都不启动，机器就此没人守（单测 `a_dead_watchdogs_slot_is_free_even_while_its_heartbeat_is_new` 钉住这条）。文件里读不出 pid（老版本写的）只按时间窗判定。抢不到槽位/写不了心跳 ⇒ 自己退出（绝不堆进程） |
| 看门狗怎么认「有没有人在听」 | 同上，`listener_up()`/`is_our_listener()`/`should_start_listener()`/`listener_start_stamp()` | **自己扫进程表**（`hostbase::sysinfo`：exe 名去掉路径与 `.exe` 比对 + argv[1..] 里有 `--server`/`--service`），不用上游的 `check_process()` —— 它在 Windows 上是 `wmic.exe get commandline,processid`，而**近期 Windows 11 已经把 wmic 拆掉**（本机实测 `wmic` 不存在）⇒ 永远答「没有」⇒ 每一拍各起一个 `--server`，几个 `--server` 抢同一个 ipc 管道（日志 `Failed to start ipc server … 拒绝访问` → `ipc is occupied by another process, try kill it`）互相打死 ⇒ 机器上其实一个监听都没有，`guard status` 也一直 `server-running=false`。`--service` 也算「有人在听」（装了服务就不该再多起一个 `--server`）。两个看门狗同一拍同时检查 ⇒ 起第一个的人写 `<log 目录>/listener-start.lock` 时间戳，另一拍内不再起第二个（单测 `a_listening_process_is_recognised_from_its_command_line`、`two_watchdogs_start_at_most_one_listener_per_beat`） |
| 看门狗怎么知道「操作者已经不想守了」 | `guard_switches_from_file()` + `hostbase::config::Config::get_option_from_file()`（vendor 侧新增） | `Config` 的 option 是**进程内缓存**（`lazy_static CONFIG2` 只在首次访问时 load 一次），长跑的看门狗读到的永远是启动时的值 ⇒ 只按内存值判断的话 `--stealth guard off` / `--stealth off` / `--stealth reset` 都叫不走它。所以每一拍从配置文件重读三个开关（`stealth-mode` / `stealth-guard` / `stealth-authorized`），授权标记在装了服务的机器上还可能只存在服务自己的 profile 里 ⇒ 文件说没授权时再**即时**问一次服务 ipc（不用启动时的缓存，否则 `reset` 之后看门狗赖着不走）。单测 `a_watchdog_notices_a_switch_flipped_while_it_was_running`、`an_option_written_by_another_process_is_readable_from_the_file` |
| Android 心跳 | `KeepAlive.kt` + `KeepAliveReceiver.kt` + `MainService.kt` | `AlarmManager.setExactAndAllowWhileIdle`（15 min，doze 下框架本来也只给这个频率），闹钟属于**包**不属于进程 ⇒ 进程被杀也会投递；`stealth-mode!=Y` 或 `stop-service=Y` ⇒ 撤销闹钟；`canScheduleExactAlarms()` 不给就降级 `set()` |

关掉看门狗不用重编：`--stealth guard off`（写 `stealth-guard=N`，在跑的看门狗下一拍从文件读到就自己退，≤20s）。没 `authorize` 过的机器一个看门狗都不会起。


机制要点：
- Windows flutter 版 `flutter/windows/runner/main.cpp:58-67`：`rustdesk_core_main_args()` 返回空 ⇒ runner 直接 `EXIT_SUCCESS`，**Flutter 引擎和窗口都不创建**。这就是「return None = 彻底无窗」的证据。
- 上游被控端的可见 UI 全在 `--cm` 进程（连接请求框、会话条、提权横幅）。官方 `hide_cm` 只是把窗口 opacity=0 + minimize（`flutter/lib/main.dart`），进程/窗口/Flutter 引擎都还在。本补丁让 `--cm` 不启动 Flutter，而是在该进程里用 `NoUiCm`（`InvokeUiCM` 空实现）跑 `ui_cm_interface::start_ipc()`（`src/ui_cm_interface.rs:845-879`），Linux 还照 `src/flutter.rs:1617-1628` 起 `ipc::start_pa`。协议、会话、文件传输、端口转发、权限模型都在 IPC 任务里 ⇒ 照常工作；只有「画东西」的回调变成空函数。
- server 侧不需要改：它连 `_cm` IPC，连不上就拉 `--cm`（`src/server/connection.rs:6652-6707`，`async fn start_ipc`），我们的无头 `--cm` 正是那个服务端。

### 2.3 三层改名：符号 / crate / 字符串（可复现的工具链）

2026-12-12 这轮把「按字节写签名的检测面」清了一遍：产物文件名与导出符号、crate/包名、字符串层各有一套工具，都在仓库里、可重跑、幂等（改完再跑一次都是 `0 files, 0 replacements`）。所以改名不是一次性人工编辑，而是补丁的一部分。

| 工具 | 干什么 |
|---|---|
| `stealth/av-rename.py` | 结构改名：`[lib] name = "hostcore"` ⇒ 产物是 `hostcore.dll` / `libhostcore.so` / `libhostcore.a`（不是盲替 `librustdesk`，那会得到 `liblibhostcore`）；四个 C-ABI 入口 `hostcore_main` / `hostcore_main_args` / `get_hostcore_app_name` / `hostcore_is_disable_installation`；`set(BINARY_NAME "hostcore")` ⇒ 桌面 exe 叫 `hostcore.exe`；crate `hbb_common`→`hostbase`（目录是 `git mv`、路径依赖、`Cargo.lock` 一起动）；packer crate `rustdesk-portable-packer`→`hostcore-portable-packer`（它的 `[package] name` 就是产物文件名，`build.py`、两个 workflow、`build\local-portable-pack.ps1` 都引用它）；dart 包 `flutter_hbb`→`hostcore_app` ⇒ `libapp.so` 里的 `package:` URI 跟着变；protobuf `package hbb`→`package wire` ⇒ 生成符号是 `wire.MessageOuterClass`、kotlin 也 `package wire;`；ipc channel `org.rustdesk.rustdesk/*`→`hostcore.ipc/*`；文件传输虚拟路径 `/@rustdesk/`→`/@hostcore/`（kotlin `DocumentStorage.kt` 与 dart `file_model.dart` 同时改，两端必须一致）；idd 驱动对 `rustdesk_idd`→`hostcore_idd`、`RustDeskIddDriver`→`HostcoreIddDriver`、消息头 `HostcoreIdd: `；`RUSTDESK_*`→`HOSTCORE_*` |
| `stealth/av-strings.py` | 字符串层：翻译 key（key 与调用点同时改，`src/lang.rs` 的 `%APP%` 渲染在**结果**上，key 未命中走 fallback 时也会渲染 ⇒ 带品牌词的句子 key 可以安全改名）；临时/标记文件前缀（`.hostcore-import-*`、`.hostcoreupdate-root-*`、`/tmp/.hostcore_`、`test_hostcore.log`）；更新元数据常量（`UPDATE_APP`、`PUBLIC_UPDATE_PACKAGE_ID`、`b"Hostcore update metadata v1"` —— 这是我们自己签、自己验的域分隔值，改名只影响哪些构建互读元数据）；绕过翻译表的用户可见文案（`Service output` 标题、`service control failed` 等）；帮助 URL 换成空串（`= HOSTCORE_STEALTH_DOCS=none` 的语义）；deep-link `hostcore://config` |
| `stealth/av-scrub.py` | **产物层**改写：build 之后、pack/闸之前，直接把烘在二进制里的禁用串等长重写。覆盖的都是源码改不到、`--remap-path-prefix` 也管不到的（编译它们的不是 rustc，是 clang / cmake+ninja / dart）：git 插件自己的编译路径与日志前缀（`rustdesk: Flutter window did not render...`）、插件作者烘进去的家目录（`C:\Users\kingtous\Desktop\mouse.png`）、dart AOT 快照里生成文件的 `file:///.../flutter/.dart_tool/...` URI、dart 里 `hintText: '21118'` 这种上游端口占位。CI 上同一格是 `/home/runner/work/rustdesk/...`，规则里也有对应一条。等长是安全的前提：只有两字节盘符锚缩短（`E:`→`/b`、`C:`→`/u`，和 `av-archive.py` 对 vcpkg 归档同一手法），其余字符原地换字形 ⇒ PE 没有内容校验要更新、`.rdata` 的相对偏移不动、dart AOT 的 `OneByteString` 长度前缀不变；端口换成我们自己基座的同长度数字（`2111x`→`2211x`），不谎报上游默认值。实测 2026-12-12：windows bundle 里 5 个文件 / 8 处（源码修掉 1 处后 4 文件 / 7 处），扫过之后三个形态的闸都是 0 命中；跑闸前它自己带 `--check`（用 `build/av-gate.ps1` 的 pattern 表回扫改后的字节）。两种目标形态：loose 文件（`--dir`，桌面 bundle / android 的 `jniLibs/<abi>/*.so`）与**档案条目**（`--zip`，改 apk 里 `lib/arm64-v8a/libapp.so` 这种 flutter 自己编的 blob；ZipInfo 原样保留、只变 CRC，代价是整档重压 +1.17 MB，且改完必须 `zipalign` + `apksigner` 重签）。规则里另有 `DOTDIRS`（`.cargo\`→`/cargo\`、`.cargo/`→`/cargo/`）：`cc` crate 自己编 C 时把编译行烘进 `.so` 的 DWARF，`--remap-path-prefix` 看不到，而闸是按 `\.cargo[\\/](registry|git)` 这种**无盘符**形态也命中来判的，只砍盘符不够 |
| `stealth/cmake-hygiene.ps1` | flutter 桌面腿的 CMake 缓存卫生：`Clear-StaleFlutterCMake -Root <树> -Platform windows -ExpectGenerator ...`。改名（`set(BINARY_NAME ...)`）之后旧 `flutter/build/windows` 会在 generate 阶段炸：缓存里烘着 `$<TARGET_FILE_DIR:<旧名>>`，而 flutter 模板只在 `CMAKE_INSTALL_PREFIX_INITIALIZED_TO_DEFAULT` 时才重算这个 genex（`flutter/windows/CMakeLists.txt:81-83`）⇒ 源码里已经没有旧名，报错却说 `No target "rustdesk"`。同一个函数也管 generator 不匹配（VS 2026 那套映射）；`stealth/build-windows.ps1` 与 `build\local-windows-build.ps1` 都在 flutter 步骤前调 |
| `stealth/bridge-hygiene.ps1` | flutter 腿的**生成物**卫生：`Test-StealthBridge -Root <树> [-From <另一棵树>]`。`flutter/lib/generated_bridge.dart`（flutter_rust_bridge 生成的 dart API）是 **gitignored**（`flutter/.gitignore:44`，上游由 `.github/workflows/bridge.yml` 生成、`build.py` 下载），所以它既不跟随分支切换、改名工具也改不到它 —— 而库里名决定生成名：crate `hostcore` ⇒ dart 类叫 `HostcoreImpl`、按字符串查 `hostcore_core_main` / `get_hostcore_app_name`。旧桥留着 ⇒ 已改名的 dart 调用点找不到类型，`flutter build windows` 22 s 炸出 ~190 行 `error G5FE39F1E: Type 'HostcoreImpl' not found`（实测 2026-12-12 hard 腿）。函数按编译期身份（`HOSTCORE_STEALTH_NATIVE_LIB`）推出应有的类名来断言，必要时从另一棵树拷一份；`stealth/build-windows.ps1`、`stealth/build-android.ps1`、`build\local-windows-build.ps1`（`-BridgeFrom`）都在 `flutter pub get` 之前调 |
| `stealth/av-rules-check.py` | 三段自查，`exit=0` 才算规则表没退化。① **av-strings 29 条**：把规则表套到「上游原样一行」上，断言改完必须出现什么、不能再出现什么。钉住的正是当初手工修过的坑：dart 的 `'rustdesk.com'` 被裸词规则改成四个引号（dart 读成三引号起始＝语法错）、临时文件前缀规则吃掉 macOS bundle id token 的尾巴、wayland 前缀数组的引号、`IddController.c` 长句版 `...then reinstall RustDesk with the cert option.`（短句版有规则、长句版没有 ⇒ 它真进了 `dylib_virtual_display.dll`）。② **av-scrub**：每对规则必须等长，样本串（上面那几种真实形态 + CI 形态 + android 的 `/u\Users\..\.cargo\git\checkouts\kcp-sys-...\ikcp.c` 与 `C:\Users\..\.cargo\registry\src\index.crates.io-...\brotli-3.4.0`）改写后不能再被 `build/av-gate.ps1` 的 pattern 命中；再加一段 **`--zip` 往返**：临时 apk 里三个条目（脏的 `lib/arm64-v8a/libapp.so` + 干净的 `classes.dex` + `META-INF/MANIFEST.MF`）改写后条目不丢、能解压、长度不变、禁用串没了、干净的条目不动、**再跑一次是 no-op**（builder 会重复 scrub 已 scrub 过的档案）。③ **av-rename 4 条**：kotlin 的 `import hbb.KeyEventConverter` / `import hbb.MessageOuterClass.KeyEvent` → `wire.`、`.proto` 的 `package hbb;` → `package wire;`、dart 的 `package:flutter_hbb/` → `package:hostcore_app/`（kotlin 那两条就是 2026-12-13 apk 腿挂在 gradle 编译的真实原因） |
| `stealth/av-archive.py` | vcpkg 预编译 `.lib`/`.a`/`.o`/`.obj` 里**已经烘进去的编译机路径**（`D:\vcpkg\buildtrees\...`、VS/Windows SDK 目录）——`--remap-path-prefix` 管不到它们。等长改写（盘符前缀保持 ⇒ COFF 符号偏移/节大小不动），两种分隔符都写，`.cargo\`→`/cargo\`（8→9 字符的偏移由同串里前面的路径压缩吸收），幂等；实测 `arm64-android` 32 个归档 / 79 987 处、`x64-windows-static` 6 个 / 139 778 处，之后普查 0 |
| `stealth/vcpkg-repair.ps1` | vcpkg 的修复/预检：用 **classic 模式**重装指定 triplet 的端口（manifest 模式会卸载别的 triplet 的包，`VCPKG_MANIFEST_PRUNE=0` 拦不住，见 §6.3 点 14），装完断言 4 个头文件（`vpx/vp8.h`、`aom/aom.h`、`opus/opus_multistream.h`、`libyuv.h`）再自动重跑 `av-archive.py`；`-Check` 只查不装（1 秒，`stealth/build-windows.ps1` 用它做预检，退出码 1 = 缺）、dot-source 只定义函数（`Test-VcpkgHeaders` / `Invoke-VcpkgRepair`；脚本里别 dot-source，param 默认值会进调用方作用域） |
| `stealth/build-flags.py` + `.ps1` | 读仓库自己的 `.cargo/config.toml` 里的 rustflags 再**合并** remap（只设 `RUSTFLAGS`/`CARGO_ENCODED_RUSTFLAGS` 会让 cargo 丢掉 config 里的 `-Ctarget-feature=+crt-static`）；映射表按 root 长度升序（rustc 只认最后一条匹配的 `--remap-path-prefix`）；`Set-StealthRustFlags` 用 0x1f 连接写 `CARGO_ENCODED_RUSTFLAGS` |
| `stealth/av-gitdeps-census.py` | 只读普查：`~/.cargo/git/checkouts` 里第三方源码（会被编进产物）还剩多少品牌拼写（实测 78 处），用来决定要不要打补丁 |

规则表里有两条**反向守卫**（顺序排在裸词规则之后 ⇒ 重跑会自我修复、并保持幂等），都是踩了坑加的：

1. `com.carriez.rustdesk` 这个 token 不能改：它是被**比较**的值（macOS 的 plist 模板名、`src/manual_update.rs`、`expected_update_package_id` 单测都按原拼写写死）。
2. `github.com/rustdesk-org/...` 不能改：那是 cargo 依赖的**来源地址**，仓库属于上游。改了 cargo 就去 fetch 不存在的仓库——这一轮的编译冒烟第一次就死在这里（`git fetch https://github.com/hostcore-org/hwcodec`，31 处 manifest 行）。全仓现在 36 处依赖 URL 全是 `rustdesk-org`。

`package hbb;` 改成 `package wire;`，但 `rendezvous.proto` / `message.proto` 两个**文件名**没改：进产物的是生成符号命名空间（`<package>.<Message>`、`*.MessageOuterClass`），proto 文件名不进二进制；改文件名要搅动 143 处 `message::` 路径与 java 绑定，换不到任何二进制变化。`build/av-gate.ps1` 的 `proto-hbb` 因此只看 `\bhbb\.[A-Za-z]` 与 `package hbb;`。

crate 改名之后 `Cargo.lock` 要让 cargo 自己重写（手工改字符串不够，条目还要重排序）：

```
cargo metadata --offline --format-version 1     # 重写 Cargo.lock
cargo build --locked ...
```

`libs/portable/Cargo.lock` 不在 workspace 里，是独立 lock，改名时要手工同步（已同步）。

只改符号名、**故意没改**的（release 不导出这些符号，改了只是让 diff 变大）：`is_rustdesk()`、`is_rustdesk_virtual_display()`、`try_kill_rustdesk_main_window_process()`、`DeleteRustDeskTestCertsW()`。源码级扫描会命中它们，产物扫描不会。

读旧段落的对照：文中 2026-12-12 改名**之前**的实测数字仍写旧名字（`librustdesk.dll`、`rustdesk.exe`、`libs/hbb_common`、`hbb_common::`），那是当时的证据，改数字会毁掉它；目录与产物的现名见上表。

## 3. Flutter / Android 改动清单

| 文件 | 改动 |
|---|---|
| `flutter/lib/common.dart` | 新增 `isStealthMode()`；`loadPowered()` / `loadLogo()` / `loadIcon()` 隐密下返回 `SizedBox.shrink()` / `Offstage()`（“powered by rustdesk.com”、页头 logo、标签栏/CM 图标全灭） |
| `flutter/lib/desktop/widgets/tabbar_widget.dart` | 自绘标题栏里的 logo 和硬编码 `"RustDesk"` 文字隐密下隐藏 |
| `flutter/android/app/src/main/kotlin/com/hostapp/core/MainService.kt` | 前台服务通知（Android 去不掉）降级：渠道 `IMPORTANCE_MIN`、无声音/无灯、标题与正文为空、`VISIBILITY_SECRET`（非隐密仍是 `VISIBILITY_PRIVATE`）、`CATEGORY_MINIMAL`（API≥24）、渠道名不再含 RustDesk、通知标题 = 启动器标签（`notifyTitle()` 取代写死的 `DEFAULT_NOTIFY_TITLE`）、wake lock 标签 `<app>:*`、虚拟屏名 `HostVD`、日志/文档目录前缀 `host-`。**亮屏即唤起**：`onCreate` 里（仅 `stealth-mode=Y` 时）动态注册 `ACTION_SCREEN_ON` 接收器，收到就 `PARTIAL_WAKE_LOCK`(10s) + `FFI.startService()`；`onDestroy` 注销；同时 `KeepAlive.schedule(this)` 装心跳 |

### 3.1 Android 包名 / 类包 / 原生库（改名的连带项）

上游 `com.carriez.flutter_hbb` 既是代码包又是发布包名 ⇒ dex 字符串表里到处是它。本补丁拆开：

- **代码（类）包固定中性**：`com.hostapp.core`（目录 `flutter/android/app/src/main/kotlin/com/hostapp/core/`，17 个文件重写包名/import；工具 `stealth/android-rename-package.py`）。
- **安装身份跟编译环境**（`app/build.gradle` 顶部）：`applicationId` = `HOSTCORE_STEALTH_APP_ID`，否则 `<ORG>.<app 小写>`，都没设 = `com.hostapp.core`；`namespace "com.hostapp.core"`；`buildFeatures.buildConfig=true` + `buildConfigField NATIVE_LIB`。
- **manifest 不带品牌**：删 `package=` 属性（相对名 `.MainService` 由 namespace 解析），`android:label` / 无障碍服务 label / deep-link scheme 用 `${appLabel}` / `${inputLabel}` / `${uniLinkScheme}` 占位符（`manifestPlaceholders`），开机测试 action 与心跳 action 用 `${applicationId}.DEBUG_BOOT_COMPLETED` / `${applicationId}.KEEP_ALIVE`。
- **原生库文件名去品牌**：cargo `[lib] name` 不动，`stealth/build-android.ps1` 把 `liblibrustdesk.so` 拷成 `jniLibs/<abi>/lib<NATIVE_LIB>.so`（默认 `hostcore`）**并删掉旧的 `librustdesk.so`**，否则两个 .so 一起打包；`ffi.kt` 用 `System.loadLibrary(BuildConfig.NATIVE_LIB)`。
- **保活**：`KeepAlive.kt`/`KeepAliveReceiver.kt`（§2.2）+ `SCHEDULE_EXACT_ALARM` 权限 + `.KeepAliveReceiver`（`exported=false`）。
- `BootReceiver` 的 toast 用启动器标签，且 `stealth-mode=Y` 时不发。

连带影响（动到 apk 的人要知道）：包名变了 ⇒ **必须全新安装**（升级装不上），外部注入/自动化脚本里写死的 `com.carriez.flutter_hbb`、`com.carriez.flutter_hbb.MainService`、`librustdesk.so` 都要跟着换；`adb shell am broadcast -a <pkg>.DEBUG_BOOT_COMPLETED` 之类同理。
JNI 符号不受影响：rust 侧没有 `Java_com_carriez*` 符号（上游 CI 的 `grep 'com/carriez' src libs` 检查照旧通过，见 `.github/workflows/flutter-build.yml:1602-1614`）。

`flutter/lib/desktop/pages/server_page.dart` 的 CM 图标（`_AppIcon` → `loadIcon(30)`）随 `loadIcon` 自动消失；Android 的 scam 大图（`flutter/lib/mobile/pages/server_page.dart:350`）靠换图处理（§4）。

## 4. 图标 / 标志 / 资源

`stealth/strip-assets.ps1`（Linux/macOS/Android 用 `stealth/strip-assets.sh`）把品牌图换成 `stealth/assets/blank.{png,ico,icns}`（由 `stealth/make-blank-assets.ps1` 生成的全透明图），原图备份到 `stealth/backup/`，`-Restore` 一键还原：

- Windows：`res/icon.ico`、`res/tray-icon.ico`、`flutter/windows/runner/resources/app_icon.ico`（exe 图标实际来源）
- Linux：`res/{icon,32x32,64x64,128x128,128x128@2x}.png`、`res/tray-icon.ico`
- macOS：`flutter/macos/Runner/AppIcon.icns`、`res/mac-icon.png`、`res/mac-tray-{light,dark}-x2.png`
- Android：`res/mipmap-*/ic_launcher*.png`（`-KeepLauncherIcons` 可保留启动器图标）、`ic_stat_logo.png`（通知小图，必换）
- iOS：`AppIcon.appiconset/Icon-App-*.png`、`LaunchImage*.png`
- 通用：`flutter/assets/scam.png`（被控端那张 scam 大图）

PE 版本资源（文件属性页那六个字段）由 `stealth/windows-brand.ps1` 单独管，不再混在品牌图脚本里：

- 桌面 exe：改 `flutter/windows/runner/Runner.rc` 的 `ProductName/FileDescription/InternalName/OriginalFilename/CompanyName/LegalCopyright`（上游 = `RustDesk` / `RustDesk Remote Desktop` / `rustdesk.exe` / `Purslane Tech Pte. Ltd.` / 带 Purslane 的版权行）。`LegalCopyright` 直接留空（空 `VALUE` 照样编译，也不假称版权人）。
- 单文件 packer exe：`winres` 的字符串来自 `Cargo.toml` 的 `[package.metadata.winres]`，`Runner.rc` 管不到 ⇒ 在 `libs/portable/build.rs` 里 `set()` 覆盖（见 §2）。
- 还原：`windows-brand.ps1 -Mode restore`（`git checkout`）。品牌图脚本的 `-Restore` 也走它，不留 `stealth/backup/Runner.rc` 这种「备份可能已是改写版」的副本。

仓库级品牌图（`res/{logo,logo-header,rustdesk-banner,scalable,design}.svg`）不进二进制，发布时可直接删。

## 5. 各平台行为 / 自动激活

| 平台 | 常驻 & 开机激活 | 隐密后还剩什么 |
|---|---|---|
| Windows | 服务 `sc create <app> … "--service" start= auto`；服务在用户会话内自动拉起/重启 `--server`（`src/platform/windows.rs:818-828`、`:780-795`） | 只有服务 + `--server` + 无头 `--cm`；无窗口、无托盘、无任务栏项、无 Startup 快捷方式。额外保险：`deploy-windows.ps1 -Task`（登录时跑 `--server` 的计划任务） |
| Linux | `systemctl enable <app>`（`res/rustdesk.service`），`--server` 由服务在会话内拉起 | 无窗口、无托盘（上游已不用 `~/.config/autostart`） |
| macOS | LaunchDaemon（`RunAtLoad`+`KeepAlive`）+ LaunchAgent 跑 `--server`；`Info.plist` 的 `LSUIElement=1` 已无 Dock 图标 | 无菜单栏图标（`start_tray` 直接返回）、无窗口 |
| Android | `BootReceiver` 开机自启 + `MainService` 前台服务 + **`ACTION_SCREEN_ON` 动态接收器（亮屏即唤起，见 §5.1）** | 必有的一条前台通知：无文字、最小化、锁屏不可见、小图透明；启动器图标可 `adb shell pm disable-user --user 0 <pkg>/.MainActivity` 隐掉（服务不受影响） |
| iOS | 系统限制，被控端必须在前台 | 只能做到「无标志/无图标/无 scam 图」；真要隐密走 Windows/Linux/macOS |

### 5.1 Android「亮屏即唤起」

`flutter/android/app/src/main/kotlin/com/hostapp/core/MainService.kt`：

- `onCreate()`（在 `FFI.startServer()` + `createForegroundNotification()` 之后）→ `if (stealthMode()) registerScreenOnReceiver()`；`onDestroy()` → `unregisterScreenOnReceiver()`。非隐密模式完全不注册，上游行为一字不变。
- 接收器必须是**动态**注册：Android 8 起 `ACTION_SCREEN_ON` 这类广播不会投递给 manifest 声明的接收器，所以亮屏这条不加组件（也就不多一个可被外部看到的组件）；§2.2 的 `AlarmManager` 心跳不一样，它必须是 manifest 里的 `.KeepAliveReceiver`。Android 13+（targetSdk 36）必须给 flag ⇒ `registerReceiver(receiver, filter, Context.RECEIVER_NOT_EXPORTED)`（`SDK_INT >= TIRAMISU` 分支），低版本走两参重载。
- 收到 `ACTION_SCREEN_ON`：拿 `PARTIAL_WAKE_LOCK`（10s 自动释放，防握手途中又睡着）→ 若当前没有会话（`!isStart && !isAudioStart`）就调 `FFI.startService()`。后者是 Rust 的 JNI 入口 `Java_ffi_FFI_startService`（`src/flutter_ffi.rs:3113`，本补丁后行号）＝ `stop-service=""` + `RendezvousMediator::restart()` ⇒ 中继连接立刻重建，一秒内重新在服务器上注册；有会话时不动它（会话有自己的连接）。
- 与 §1.1 串起来：`Java_ffi_FFI_startService` 里先 `apply_baked_server()` ⇒ **每次亮屏唤起都会重新确认预定义中继**。

必须知道的限制（Android 自身，不是补丁引入）：

1. 动态接收器随进程存活。进程被杀后没人监听亮屏；`force-stop`（设置里「强制停止」）会连带清掉本包的 `AlarmManager` 闹钟（Android 自己的行为），所以「手动强制停止」只能靠下次开机 `BootReceiver` 或人再打开一次恢复。厂商 LMK / 崩溃 / 系统回收不会把包置成 stopped 状态 ⇒ §2.2 的心跳下一拍（≤15 min）把服务拉回来。`onStartCommand` 返回 `START_NOT_STICKY`（上游有意如此，sticky 的新实例会丢失控制权）。
2. Doze / 厂商省电（华为、小米、OPPO 的「自启动」「后台运行」）会把服务整组冻结 ⇒ 通知里点不掉，但要在系统设置里给：电池优化白名单（`REQUEST_IGNORE_BATTERY_OPTIMIZATIONS` 已声明）、自启动/关联启动允许、锁屏后台运行。`adb shell dumpsys deviceidle whitelist +<package>` 可加白名单。
3. 灭屏期间中继连接仍会被 Doze 拖慢/断开，「亮屏唤起」解决的是亮屏那一刻（§5.1），`AlarmManager` 心跳解决的是「进程没了」（§2.2）；两者都不等于「灭屏也秒达」——那需要 `电池优化白名单 + 关闭 Doze`。
4. `MainService` 的 `foregroundServiceType="specialUse|mediaProjection|microphone"`（`AndroidManifest.xml:95`）不变；Android 14+ 前台服务类型要求已满足。

## 6. 编译与部署

```powershell
# Windows（需要 rust+MSVC、vcpkg(VCPKG_ROOT)、flutter SDK）
powershell -ExecutionPolicy Bypass -File stealth\build-windows.ps1                      # 默认身份 DeskRelay / com.deskrelay / 端口基座 22116
powershell -ExecutionPolicy Bypass -File stealth\build-windows.ps1 -App Remote -Org com.example.remote -PortBase 22116
powershell -ExecutionPolicy Bypass -File stealth\build-windows.ps1 -KeepBranding        # 上游身份（不改名、不改端口）
#  = strip-assets（品牌图）+ windows-brand（两个 exe 的 PE 版本资源）→ cargo build --release --lib --features flutter,hwcodec,stealth → flutter build windows
# 中继服务器写死在二进制里（开机即连，见 §1.1）：
powershell -ExecutionPolicy Bypass -File stealth\build-windows.ps1 -App Remote -Server rs.example.com -Key '<pubkey>' -Api https://api.example.com -Relay 1.2.3.4:22117
# 端口基座改了，自建 hbbs/hbbr 也要按同组端口跑：rendezvous=基座、relay=+1、ws=+2/+3；api 口 = 基座-2（22116 ⇒ 22114）

# 目标机上一次性首次授权（管理员 PowerShell）
powershell -ExecutionPolicy Bypass -File stealth\deploy-windows.ps1 -Password <pw> [-Id <固定ID>] [-Server <自建中继主机> -Key <该服务器公钥> -Api <api> -Relay <host:port>] [-Task]
powershell -ExecutionPolicy Bypass -File stealth\deploy-windows.ps1 -Status     # 只查状态
```

不想装服务/写注册表（绿色单 exe、放哪都能跑）走另一条：产物 `stealth-<soft|hard>-portable-windows-x86_64.exe`，见 §6.4。

Linux / macOS：

```bash
bash stealth/strip-assets.sh
HOSTCORE_STEALTH_SERVER=rs.example.com HOSTCORE_STEALTH_KEY='<pubkey>' \
  cargo build --release --lib --features flutter,hwcodec,stealth
sudo bash stealth/deploy-linux.sh -p <pw> [-i <id>] [-s <host> -k <key> -A <api> -R <relay>]   # 详见脚本用法头
# 或直接：sudo <app> --silent-install && sudo <app> --stealth authorize --password <pw>
```

Android：`--features flutter,stealth,mediacodec`（+`hwcodec`）编 `librustdesk.so`，`strip-assets.sh` 换 `mipmap-*`，再 `flutter build apk`。Android 没有 CLI，首次授权 = 首次打开授予权限 + 设固定密码 + 打开「永久密码」/`approve-mode=password`（可用 custom client 的内置 option 预先写死）。

### 6.1 GitHub Actions 出各平台测试包（`.github/workflows/stealth-build.yml`）

手动触发：Actions → **Stealth Build** → Run workflow。**分支决定变体**：在 `stealth` 上跑 = 软版，在 `stealth-hard` 上跑 = 硬版（两分支同一份工作流文件，靠 `VARIANT` 区分）。推送这两个分支不会触发上游任何 CI（上游只在 `master` push / PR 上跑）。

inputs：

- `targets`：`all`（windows + linux + macos + android）或单平台；`ios` 只能单独选 —— iOS 当不了被控端，产物只当「编得出来、链接得过」的证明，且未签名。
- `stealth-server` / `stealth-key` / `stealth-api` / `stealth-relay`：编译期内置中继（`HOSTCORE_STEALTH_*` → `stealth::BAKED_*`，见 §1.1）。留空 = 不内置（行为同从前）。
- `stealth-app` / `stealth-org` / `stealth-port-base` / `stealth-docs` / `stealth-ver-type`：构建身份（§2.1）。默认 `DeskRelay` / `com.deskrelay` / `22116` / 无 docs；**全留空 = 上游身份**（名字、端口、`rs-ny.rustdesk.com` 都跟从前一样）。同一次 run 的所有腿共用这份身份（job 级 env），Android 的包名/标签、两个 exe 的 PE 版本资源也从这个身份来。
- `stealth-app-id`（`HOSTCORE_STEALTH_APP_ID`）：apk 包名 / 桌面 app id，默认 `com.deskrelay.deskrelay`。它**不能从 `stealth-org` 在 workflow 表达式里推**（GitHub 表达式没有把两个 input 拼起来的大小写写法），而 linux/macos 的 `CMakeLists.txt` 直接读它做 `APPLICATION_ID`；留空时 CMake 现在退到 `_ORG`，再退到 `com.desklab.hostcore`，**不会再退到 `com.carriez.rustdesk`**（那是闸里的禁用串，`add_definitions(-DAPPLICATION_ID=...)` 会把它烘进 runner 可执行文件的 rodata）。
- `strip-brand`：软版构建前把品牌图换成空白（`stealth/strip-assets.sh`）；硬版资源在树内已是空白，此开关无效。
  PE 版本资源不受这个开关管：windows 腿有一步独立的 `Brand the desktop version resource`（`stealth/windows-brand.ps1`，见 §4），`strip-brand=false` 也照样改名 —— 属性页那六个字段是最容易被扫到的一块。

产物（每个 job 一个 artifact，名字里带变体）：

| 平台 | artifact | 拿到后怎么用 |
|---|---|---|
| Windows x86_64 | `stealth-<变体>-windows-x86_64`（zip，可直接跑的目录） | 解压 → 管理员 `hostcore.exe --silent-install` → `rustdesk.exe --stealth authorize --password <pw>`（或 `stealth\deploy-windows.ps1`） |
| Linux x86_64 | `...-linux-x86_64-deb`、`...-linux-x86_64-bundle` | `sudo dpkg -i` 后 `sudo bash stealth/deploy-linux.sh -p <pw>`；bundle 是免安装的 flutter 目录（glibc 2.35 ⇒ Ubuntu 22.04+） |
| macOS x86_64 / aarch64 | `...-macos-<arch>`（未签名 dmg） | 装好后 `sudo <app> --install-service && sudo <app> --stealth authorize --password <pw>`；未签名 ⇒ 右键打开或 `xattr -dr com.apple.quarantine` |
| Android arm64-v8a / armeabi-v7a / x86_64 | `...-android-<abi>`（debug 签名 apk，不需要你自己的 keystore） | 直接装；首次打开授权 + 设永久密码（Android 无 CLI，见 §5.1） |
| iOS aarch64 | `...-ios-aarch64`（未签名 ipa） | 仅证明 iOS 侧编译/链接通过、品牌资源已空 |

几个必须这么做的点：

1. 桥接码（`src/bridge_generated*.rs`、`flutter/lib/generated_bridge*.dart`、`Runner/bridge_generated.h`）被 `.gitignore`，所以 job `bridge` 直接调上游 `bridge.yml`，其余 job `download-artifact` 解回原位。
2. 顺序：cargo 先产出 `librustdesk.dll` / `liblibrustdesk.so` / `liblibrustdesk.a`，flutter 的 CMake / Xcode 只负责拷贝（`flutter/windows/CMakeLists.txt:106`、`flutter/linux/CMakeLists.txt:192`、`flutter/ios/Runner.xcodeproj` 按路径引用）。
3. `stealth` feature 通过 `RUSTDESK_CARGO_EXTRA_FEATURES` 注入：`build.py::get_features()` 与 `flutter/ndk_*.sh`、`flutter/ios_arm64.sh` 都读这一个变量 ⇒ CI 仍然走上游的 `build.py`/脚本，上游改脚本这里跟着受益。
4. 工具链钉法与上游 `flutter-build.yml` 一致（Rust 1.75 / macOS Rust 1.81 / Flutter 3.24.5 / NDK r28c / 同一个 `VCPKG_COMMIT_ID`），桥接码与 vcpkg 基线才不会漂。
5. macOS 两个 arch 都用 Flutter 3.24.5 ⇒ 全平台只需一份桥接码。arm64 仍要把 deployment target 一路 sed 到 12.3（`build.py` / `Podfile` / `Cargo.toml` / `Runner.xcodeproj` 四处，工作流有这步）；`--screencapturekit`（cpal 的 ScreenCaptureKit 音频后端）没开，上游只在 arm64 + Flutter 3.44 那条腿用它，要开得连桥接码一起换成 `bridge-artifact-flutter-3.44` 并照抄上游 `flutter-build.yml` 的 arm64 步骤。
6. Android 里 `flutter/ndk_*.sh` 产的 `.so` 要拷到 `flutter/android/app/src/main/jniLibs/<abi>/`（`flutter/.gitignore:40` 把 jniLibs 排除了），gradle 只从那里取；apk 用 `--split-per-abi` 且把 `build.gradle` 的 `signingConfigs.release` 换成 `debug` ⇒ 不需要你自己的 keystore 也能侧装。
7. 冒烟：windows 产物 `hostcore.exe --stealth status`、linux 产物 `bundle/hostcore --stealth status`（名字跟着 `flutter/linux/CMakeLists.txt` 的 `set(BINARY_NAME "hostcore")` 走），都断言输出含 `stealth: build=`（即部署脚本要用的那条 CLI 在新产物里活着）；硬版另加一步 `cargo check --locked --bins --features stealth`（在 `crate-type` 被 sed 成 `cdylib` 之前跑，否则 bin 没有 rlib 可链，失败原因就假了），依据见 `stealth/README-HARD.md`。
8. **本地 rustc 比 CI 新，别只靠本地编译**。CI 钉 1.75（macOS 1.81），1.83 才把 `Option::unwrap_or` 变成 const fn ⇒ 首跑就是因为 `option_env!("...").unwrap_or("")` 写在 `const` 里挂在三个平台的 cargo 步骤上（E0015 / E0658）。现在 `BAKED_*` 用 `match` 写法。改过 rust 代码后先本地按 CI 的版本过一遍：`rustup toolchain install 1.75.0 --profile minimal` 然后 `cargo +1.75.0 check --locked --lib --no-default-features --features use_dasp,stealth`（不开 flutter ⇒ 不需要桥接码；`inline`/sciter 那套也照样编）。
9. windows job 里凡 *nix 写法（`$VCPKG_ROOT/vcpkg install ...`）必须 `shell: bash`。默认 pwsh 会把 `$VCPKG_ROOT/vcpkg` 当成「变量 `/` 表达式」⇒ `ParserError: You must provide a value expression following the '/' operator`；上游 windows 各腿都钉 bash，失败时那串 `find … -name '*.log'` 打印也是上游的（vcpkg 自己只说「see build logs」）。
10. linux apt 清单里 `libunwind-dev` 不能省：`libgstreamer1.0-dev` 在 ubuntu-22.04 上硬依赖它而 runner 镜像不预装，缺了就是 `E: Unable to correct problems, you have held broken packages.`（上游 `ci.yml` / `flutter-build.yml` 的 linux 腿都有这一项）。
11. android job 也要显式钉 Rust（`dtolnay/rust-toolchain` + `RUST_VERSION`），不能只 `rustup target add` 用 runner 自带工具链 —— 那会让 `.so` 的 ABI 随镜像漂，也和上游不一致。
12. 每个 leg 的 vcpkg 步骤两侧都挂上游自带的 `.github/actions/vcpkg-cache-restore` / `-save`（`name` 用 Rust target 三元组，跟上游同名同 key），所以 opus / libvpx / aom / ffmpeg / sodium 这些端口第二趟起直接下预编译包；key 前缀一致 ⇒ 上游 master push 存的缓存这里也能命中。`if: always()` 是为了「这轮后面失败了、但端口编出来了也照样存下来」。
13. NDK sysroot 里放 `libc++_shared.so` 的目录名**不总是** Rust target 名：32 位 arm 的 NDK 目录是 `arm-linux-androideabi`，Rust target 是 `armv7-linux-androideabi`。上游 `flutter-build.yml` 两处都是硬编码，我这里改成 matrix 里的 `ndklib` 列（arm64/x86_64 两者同名，所以只有 armv7 会挂：`cp: cannot stat '.../sysroot/usr/lib/armv7-linux-androideabi/libc++_shared.so'`）。
14. Android 侧只能用公开 SDK 里的符号：`Notification.CATEGORY_MINIMAL` 看着像是「Android 15 最小提醒」的正解，其实 android.jar 里根本没有这个常量（AOSP 把它藏在 framework/SystemUI 内部），Kotlin 直接 `Unresolved reference 'CATEGORY_MINIMAL'` ⇒ `:app:compileReleaseKotlin` 挂、整条 apk 腿挂。静音靠 `IMPORTANCE_MIN` 渠道 + `PRIORITY_MIN` + `setVisibility(VISIBILITY_SECRET)` + `setSilent(true)` + `setLocalOnly(true)`（都是 `NotificationCompat` 公开 API）。
15. **Flutter SDK 下载会自己断**：`Install flutter` 里那 1.46G 归档偶尔在中途死掉（`curl: (56) Recv failure: Operation timed out`，退出码 56），整条腿白跑。现在每条腿的 `Install flutter` 都是「attempt 1 `continue-on-error: true` + attempt 2（`if: steps.flutter-a.outcome == 'failure'`）必成」；同理 `Setup vcpkg` / `Install Rust toolchain` / `Install LLVM` 也各挂一对，`apt` 加 `Acquire::Retries "5"`、macOS 的 `brew install` 与 `wget`（nasm）套重试循环，并给全局加 `CARGO_NET_RETRY` / `CARGO_HTTP_MULTIPLEXING=false` / `RUSTUP_MAX_RETRIES`（rustup 与 cargo 自己会重试，比让整条腿失败便宜）。
16. **maven central 会限流**：三条 android 腿同时抢 `repo.maven.apache.org`，它会回 `429 Too Many Requests`（实测挂在 `javawriter-2.5.0.pom` / `asm-9.1.pom`，任务 `:gradle:compileGroovy`），而 gradle 默认只试一次 ⇒ `FAILURE: Build failed with an exception`。修法三层：① 往 `flutter/android/gradle.properties` 追加 `systemProp.org.gradle.internal.http.{connectionTimeout,readTimeout}=120000`、`org.gradle.internal.repository.max.{tentatives,retries}=5`、`initial.backoff=1000`；② matrix 里加 `lead`（arm64 0s / armv7 600s / x86_64 1200s），apk 步骤前 `sleep ${{ matrix.job.lead }}` 把三条腿的 gradle 阶段错开，并给 `~/.gradle/caches/modules-2` + `~/.gradle/wrapper/dists` 挂 `actions/cache/restore`+`save`（和仓库自带的 vcpkg 缓存同一个 action pin，key 里带 `run_id`/`run_attempt`/abi，`restore-keys` 用 `gradle-<os>-` 前缀读上一轮）；③ `Build apk` 步骤再套一层循环（5 次，等待按 attempt×120s 递增），但**只在日志命中网络特征串**（`429 Too Many Requests` / `Could not (GET|download|resolve)` / `Recv failure` / `Connection reset` / `timed out`）时重试，真编译错误第一次就报出来，不藏。实测限流窗口能撑到 ~10 分钟，所以「3 次 × 90 秒」不够。
17. **别把 bash 循环塞进 windows 腿的默认 shell**：我给 `Get Flutter packages` 加 `for attempt in 1 2 3; do ...` 循环时忘了 windows job 默认是 pwsh ⇒ `ParserError: ... for attempt in 1 2 3; do`，两条 windows 腿同时挂（这条是我自己引入的回归，上一轮同一步还是单行 `flutter pub get`）。现在那步明确 `shell: bash`。自查脚本 `bash -n` 会把 windows 腿没钉 `shell: bash` 的 run 块列进「skipped non-bash」，看到列表里有自己刚改过的那步就是信号：当前应当只剩 `Build rustdesk` / `Smoke test` / `Pack` 三步（它们本来就该是 pwsh）。
18. **软版去品牌脚本漏了两个真文件**：清单里写的是 `flutter/assets/icon.png`，而树里根本没这个文件（真名 `icon.svg`），`repl`/`Replace-File` 对不存在的路径静默跳过 ⇒ 上一轮 soft 产物里 `data/flutter_assets/assets/icon.svg`(1177B) 和 `scam.png`(642KB) 还是原图。现在两个脚本都空 `flutter/assets/icon.svg` + `flutter/assets/scam.png` + `res/{logo,design,rustdesk-banner,scalable}.svg`（`stealth/assets/blank.svg` 是新占位图，字节与硬版那份一致），并在脚本末尾自查「这几个文件必须 ≤4KB」，否则 `exit 1`，不再让「静默跳过」混过去。本地自查：`bash stealth/strip-assets.sh` → `git status --porcelain -- flutter/assets res` 有改动 → `bash stealth/strip-assets.sh --restore` 后干净。
19. 外观问题（不影响产物）：job 名里的 `${{ github.ref_name }}` 在 **skipped** 的 job 上不会被求值，所以「ios aarch64 (${ { github.ref_name }})」就是这么显示出来的；GitHub 的 `jobs.<id>.name` 只允许 github/needs/strategy/matrix/vars/inputs 这些 context，没有比 `github.ref_name` 更好的写法。
20. ios 腿的 Rust 钉的是 `MAC_RUST_VERSION`（1.81）不是 `RUST_VERSION`（1.75）：它链的是 runner 自带的 iOS SDK，1.75 比 SDK 老（macOS 两条腿换 1.81 就是这个原因）；上游 ios 腿干脆不钉 rustc（直接吃镜像自带的，比 1.75 新），1.81 是最接近上游实际行为的写法。`targets=all` 不跑 ios（iOS 没有被控能力，产物只是「能编能链 + 品牌已去」的证据），要验就单独 dispatch `targets=ios`。
21. **`concurrency.group` 会按前缀吃掉别的分支**：原来写 `group: stealth-build-${{ github.ref }}`，`stealth` 的组名 `stealth-build-refs/heads/stealth` 正好是 `stealth-hard` 那串的前缀 ⇒ 07:54:20 dispatch `stealth`、07:54:22 dispatch `stealth-hard`，前者整条 run 连同所有 job 被 `cancelled`（37 秒就死，日志里什么错误都没有）。GitHub 的并发组键不是纯精确匹配，短的是长的前缀就算同一组。现在写成 `stealth-build-${{ github.ref }}-legs`（结尾挂一个常量，切断前缀关系）。判据：`GET /actions/runs/<id>` 是 `completed/cancelled`、所有 job 同时 `cancelled`、没有任何失败步骤 ⇒ 被并发组取消，不是编译挂了。
22. **ios 腿在 `macos-26` 上排队拿不到 runner**：单独 dispatch `targets=ios` 两次（run 48509519412 / 48513891920），job 都停在 `queued`，`started_at` 之后整 **15m02s** 被判 `cancelled`，`runner.name` 为空、**一个 step 都没有**（同一时间同一 workflow 的 `macos-26` / `macos-26-intel` 两条 macos 腿却能起跑跑完）。判据（和 §21 一样的读法）：job `queued/` 且 `steps` 空 ⇒ 排队问题，不是编译问题。对策：ios job 的 `runs-on` 改用上游 iOS 腿用的 `macos-latest`（`flutter-build.yml:872` 就是它），代价与上游一致；代价（≈300~400 计费分钟）与配额窗口由人决定何时跑，`targets=ios` 单独 dispatch 即可，其余腿不受影响。
23. **产物层 scrub 已接进 CI（四条腿各有位置，2026-12-13）**：本机口径见 §2.3 与 §7；CI 里 `build/av-gate.ps1` 不存在（`build/` 不入库），所以 `--check` 只是警告「跳过回扫」，改写照做。
    - windows：`Build rustdesk` 之后、`Pack` 之前一步 `python3 stealth/av-scrub.py --apply --check --dir ./rustdesk`（`./rustdesk` 就是被 `Move-Item` 改名的 Release 目录）。**顺序是关键**：zip 和单文件的 brotli payload 都是从这一步的输出打包出来的，压完就改不动了。
    - android：两拍。① `Stage the .so ...` 之后对 `jniLibs/<abi>/` 的解包态 `.so` 跑一次（清的是 `cc` crate 自己编 C 时烘进 DWARF 的 `\.cargo\git\...`）；② `Build apk` 之后 `--zip` 改条目，再 `zipalign -p -f 4` + `apksigner sign` + `apksigner verify`。重签的钥匙跟着 gradle 走：仓库里没有 `flutter/android/key.properties` ⇒ `signingConfigs.release` 的 `storeFile` 是 null ⇒ AGP 回落 runner 的 debug keystore（`androiddebugkey` / `android`），这一步默认用它；有 `key.properties` 就按里面的 `storeFile`（相对 `flutter/android/app` 解析）/ `keyAlias` / `storePassword` 签。改写数为 0 ⇒ 整步跳过，签名不动。
    - linux：`Package deb` 拆成 `Build the flutter bundle` + `Scrub the built binaries` + `Package deb` —— `build_flutter_deb()` 是「`flutter build linux` + 把 bundle 拷进 `tmpdeb` + `dpkg-deb -b`」一锤子，deb 里装的是 bundle 的**拷贝**，所以 scrub 必须夹在中间，deb 改用 `python3 ./build.py --package flutter/build/linux/x64/release/bundle` 从 scrub 过的 bundle 重打（`build_deb_from_folder`：control、md5sums、libdrmtap 都还是它自己生成/校验的，`--package` 只是不再编译任何东西）。顺手修了冒烟步的旧路径（`bundle/rustdesk` → `bundle/hostcore`，见点 7）。
    - macos：`Build rustdesk` 之后、`Create unsigned dmg` 之前扫 `RustDesk.app` 整目录。`Contents/MacOS/<name>` 是无扩展名的 Mach-O ⇒ 靠 `stealth/av-scrub.py` 的 `SCRUB_NAMELESS` 才吃得到（现在含 `app.so` / `hostcore` / `rustdesk` / `RustDesk`）；那个 exe 里的 `APPLICATION_ID` 串是 CMake 配置期 `add_definitions(-DAPPLICATION_ID=...)` 烘进去的，所以同一轮把 `flutter/linux/CMakeLists.txt` 的兜底从 `com.carriez.rustdesk` 改成 `_APP_ID` → `_ORG` → `com.desklab.hostcore`（空 env 也算 `DEFINED`，原来的兜底在 CI 上永远走不到）。
    - CI 里仍然没有的一步：跑闸本身（`build/av-gate.ps1`）。要在 CI 上验收「逐 pattern 0 命中」，得先把那脚本从 `build/`（gitignore）挪成 tracked 文件，顺带 `av-scrub.py` 的 `find_gate()` 才找得到 pattern 表。

### 6.2 补丁包（不带 git 的历史，只有两枚 patch）

分支上是「功能 commit + 一路 CI 修补」的增量历史；对外交付是**四枚**文件（基线都是上游 rustdesk master，当前 `3f009d1` = v1.5.5）：

| 文件 | 是什么 | 怎么打 |
|---|---|---|
| `0001-stealth-….patch` | 软版（基线 → `stealth` 树），压成一枚 commit | `git am --binary -3` |
| `0002-stealth-hard-….patch` | 硬版（叠在 0001 上，基线 → `stealth-hard` 树） | `git am --binary -3` |
| `rustdesk-stealth.patch` | 软版相对基线的整体 diff | 给人看 / `git apply --binary`（见下面的坑） |
| `rustdesk-stealth-hard.patch` | 硬版相对基线的整体 diff | 同上 |

生成方式是把每个变体的树压成一枚合成 commit 再 `format-patch`：

```bash
base=3f009d166548db8110cd890c8582ee4dc919b9b4
soft=$(git commit-tree "$(git rev-parse refs/heads/stealth^{tree})" -p $base -m "stealth: ...")
hard=$(git commit-tree "$(git rev-parse refs/heads/stealth-hard^{tree})" -p $soft -m "stealth-hard: ...")
git format-patch --binary -o ../patches -1 $soft     # 0001
git format-patch --binary -o ../patches -1 $hard     # 0002（改名成 0002-…）
git diff --binary --output=../patches/rustdesk-stealth.patch      $base refs/heads/stealth
git diff --binary --output=../patches/rustdesk-stealth-hard.patch $base refs/heads/stealth-hard
```

> PowerShell 下别用 `>` 重定向 patch：它写 **UTF-16LE**，patch 直接废掉。用 `--output=` / `-o`。`refs/heads/stealth^{tree}` 要引号包住，否则 `^{tree}` 会被 PS 展开成别的东西（表现为 `error: unknown switch 'e'`）。

复验（必须在干净基线上做，不能在分支工作树里）：

1. **`git apply` 复现不了软版这条腿** —— 软版分支把 `libs/hbb_common` 从 submodule 变成了 vendored 目录，patch 里就是「删 gitlink + 加 33 个文件」。基线 worktree 里 `git apply` 后 `git ls-files -s libs/hbb_common` 里那条 `160000` gitlink 仍在（`git apply` 只改工作树，gitlink 的删除又不在它落盘的文件里，`git add -A` 便跳过这个目录）⇒ `git write-tree` 差 34 个条目。反过来先 `git rm --cached libs/hbb_common` 再 `git apply`，patch 里那条 gitlink 删除会报 `error: libs/hbb_common: No such file or directory`。2026-12-12 两条路都试过，都不等。
2. **用 `git am --binary -3`**（`git am` 走 commit，index 状态正确）：`git worktree add --detach <tmp> $base`（**不要** `--recurse-submodules`，基线的 `libs/hbb_common` 目录保持空），依次
   ```bash
   git am --binary -3 < 0001-….patch   # tree 应等于 $(git rev-parse refs/heads/stealth^{tree})
   git am --binary -3 < 0002-….patch   # tree 应等于 $(git rev-parse refs/heads/stealth-hard^{tree})
   git write-tree
   ```
   `--binary` 在 `git am` 上是 no-op（git 会警告 "will be removed"），留着只为与 `format-patch --binary` 口径一致。
   2026-12-12 实测（vendoring + PE 版本资源那一轮之后）：`0001` 打完 `write-tree` 与 soft 分支树一致；再打 `0002` 与 hard 分支树一致，两个都是 `True`，一字不差。逐文件条目数与字节数随分支头变，只对 `git apply --numstat --binary` 的条目总数做个 sanity（那一轮：0001 = 168 条、0002 = 247 条）。
3. **硬版那条腿带上 submodule**：`0002` 里含「`.gitmodules` 加回 + `libs/hbb_common` 退回 gitlink `4aa4ed26519b15ede45ca3fa5b955c687b4cd3ae`」，即**硬版的 `hbb_common` 仍是上游 submodule** —— 本轮 `hbb_common` 的改动（中继/公钥/端口/docs/`ver-type`、`get_option_from_file()`）只进了软版。硬版要吃到同一批改动，得单独一轮把 vendored 目录同步进 `stealth-hard`（届时 0002 里不再出现 gitlink 倒退）。

四枚 patch 随分支头重生成，放在 `E:\work\`（不入 git），逐文件大小 + sha256 见同目录 `sha256sums.txt`。

### 6.3 本机 Windows 编译（校验 + debug 用）

`build\local-windows-build.ps1`（gitignored，不进交付树）= 本机构建入口，步骤与 CI 的 windows 腿一致：strip-assets → `cargo build --locked --features flutter,stealth --lib` → `flutter build windows` → 把 `dylib_virtual_display.dll` 拷进包 → 落到 `build\out\stealth-soft-<profile>-windows-x86_64` 并跑 `--stealth status`。

```powershell
# 一次 UAC 跑全程（flutter 的插件构建必须有符号链接权限，见下）
powershell -NoProfile -ExecutionPolicy Bypass -File build\run-build-elevated.ps1 -Profile release -Only all
powershell -NoProfile -ExecutionPolicy Bypass -File build\local-windows-build.ps1 -Only env      # 只自检工具链
powershell -NoProfile -ExecutionPolicy Bypass -File build\local-verify.ps1 -Run                  # 校验行为
```

本机工具链（与 CI 钉的版本一一对应，装法见 `build\logs\install-*.ps1`）：

| 组件 | 版本 | 装在哪 | 为什么必须 |
|---|---|---|---|
| Rust | `1.75.0`（`RUSTUP_TOOLCHAIN` 已在脚本里钉） | rustup | 同 CI `RUST_VERSION` |
| VS 2022 BuildTools | 17.14 / MSVC 14.44 | `C:\Program Files (x86)\...\2022\BuildTools` | flutter 3.24.5 的 CMake 生成器写死 `Visual Studio 17 2022`，本机另装的 VS2026 不算 |
| LLVM | 15.0.6（`C:\Program Files\LLVM\bin\libclang.dll` → `LIBCLANG_PATH`） | winget 钉版本 | bindgen（`Cargo.toml` + `libs/scrap/build.rs`）要 libclang |
| NASM | 3.01（`D:\vcpkg\downloads\tools\nasm\nasm-3.01\`，脚本自动回退） | vcpkg 自带 | libjpeg-turbo / magnum-opus 汇编 |
| vcpkg | `9e593bb1` + `x64-windows-static` 的 `aom libvpx libyuv opus` | `D:\vcpkg` | `libs/scrap/build.rs` 只 `find_package("libyuv")` + `gen_vcpkg_package("libvpx"/"aom")`，`magnum-opus` 的 build.rs 要 `opus/opus_multistream.h`（bindgen）；`ffmpeg()` 整块被注释、`libmfx` 属 hwcodec ⇒ 精简档不用编。装的时候在 vcpkg 根目录跑（在仓库目录里是 manifest 模式，`vcpkg install <pkg>` 会拒绝包名参数） |
| Flutter | 3.24.5 + `.github/patches/flutter_3.24.4_dropdown_menu_enableFilter.diff` | `D:\flutter\flutter` | 同 CI `FLUTTER_VERSION` + `Patch flutter` 步骤 |
| bridge 生成文件 | 从 CI `bridge-artifact` 解包（`build\logs\get-bridge.ps1 -RunId <soft run>`） | `src/bridge_generated*.rs`、`flutter/lib/generated_bridge*.dart` | 这些文件 gitignored，本机没有就没法编 flutter |

踩过的坑（本机侧，别重复）：

1. **flutter 步骤必须跑在提权 token 里**：`flutter pub get/build` 检查符号链接权限；Developer Mode 打开（`HKLM\...\AppModelUnlock\AllowDevelopmentWithoutDevLicense=1`）后，非提权 token 仍没有 `SeCreateSymbolicLinkPrivilege`（该权限在登录时写进 token），提权 token 立刻有 ⇒ 用 `build\run-build-elevated.ps1`。
2. **cargo 不能换 `CARGO_TARGET_DIR`**：`flutter/windows/CMakeLists.txt:104-108` 用 `../../target/{debug|release}/librustdesk.dll`（相对 `flutter/windows`）。
3. **release 档 `strip = true`（`Cargo.toml [profile.release]`）⇒ 没有调试符号**；要下断点就 `-Profile debug`（dev 档 `debug = 1`，pdb 会自动拷进包里）。
4. vcpkg 自带下载器在 python.org 上会卡死（0 字节十几分钟）⇒ 用 curl 先把 `python-3.14.2-embed-amd64.zip` 抓进 `D:\vcpkg\downloads\`（vcpkg 会用缓存文件）。
5. `bindgen` 找不到 libclang ⇒ 设 `LIBCLANG_PATH`（脚本已自动探测）。
6. **`dylib_virtual_display.dll` 要单独编**：它不是 rustdesk lib 的依赖（`libs/virtual_display/src/lib.rs` 运行期按名字加载），`cargo build --lib` 不会产出它；`build.py`（L945-949）先 `cd libs/virtual_display/dylib && cargo build --release`，脚本照做。
7. 精简档 features = `flutter,stealth`，CI 的 windows 腿是 `flutter,hwcodec,vram,stealth`（`build.py --hwcodec --vram`）⇒ 本机包缺硬编解码/显存拷贝（对隐密行为校验无影响，体积/硬件加速有差）；要对齐就补装 vcpkg 的 `ffmpeg`/`mfx-dispatch` 端口并加 `-ExtraFeatures stealth,hwcodec,vram`。
8. **flutter 3.24.5 认不出 VS2026**：`packages/flutter_tools/lib/src/windows/visual_studio.dart` 的 `cmakeGenerator` 只把 major 17 映射成 `Visual Studio 17 2022`，其它一律 `Visual Studio 16 2019`；本机 vswhere 选出的是 VS2026（major 18）⇒ CMake 报「Visual Studio 16 2019 could not find any instance」。对策 = 给 SDK 打 `build\patches\flutter-vs2026-generator.patch`（major ≥17 也用 2022 生成器，实际由 VS2022 实例编译），脚本会自动打（幂等）。注意 `_majorVersion` 是 `int?`，补丁里得写 `(_majorVersion ?? 0) >= 17`，否则 flutter 工具快照都编不出来。
9. **改了 SDK 源码要砸快照**：`bin\internal\shared.bat` 按 SDK 的 *git revision* 缓存 `flutter_tools.snapshot`，工作树被改不会触发重建 ⇒ 打完补丁删 `bin\cache\flutter_tools.stamp` + `flutter_tools.snapshot`（脚本已做）。
10. 换过 CMake 生成器之后，`flutter\build\windows\x64\CMakeCache.txt` 里的 `CMAKE_GENERATOR` 还是旧的 ⇒ 报「generator : Visual Studio 17 2022 Does not match the generator used previously」；脚本会检测并删掉 `flutter\build\windows`。
11. **magnum-opus 也要 vcpkg 头文件**：漏了 `opus` 端口时 cargo 在 `opus_ffi.h:1:10: fatal error: 'opus/opus_multistream.h' file not found` 处 panic（bindgen），报错发生在 `scrap` 之后，容易误判成 scrap 的问题。
12. **`Start-Process -Wait -RedirectStandardOutput` 会假死**：flutter 步骤日志都写完了（`Built build\windows\x64\runner\Release\rustdesk.exe`），但 PowerShell 的 `-Wait` 等的是重定向管道 EOF，而 flutter 留下的孙进程还握着句柄 ⇒ 步骤永不返回，后面的拷 vdll / stage / 冒烟全不跑。脚本的 `Run-Step` 已改成 `cmd /c "<exe> <args> > log 2>&1"`（真文件句柄，孙进程继承也不挡退出）。补救不用重编：`-Only stage` 会把包拷到 `build\out`（顺手补 `dylib_virtual_display.dll` / pdb）。提权进程在普通 shell 里杀不掉（`taskkill` 拒绝访问），要么再开一个提权 shell 杀，要么忽略。
13. `flutter pub get` 会顺手重写 `flutter/pubspec.lock`（只是给 git ref 加引号，2 行）⇒ 别提交，`git checkout -- flutter/pubspec.lock`。
14. **vcpkg 的 manifest 模式会 prune 掉别的 triplet 已装的包**（2026-12-12/13 撞了三次，机制已确认）：在仓库根跑 `vcpkg install --triplet <t>` 是 manifest 模式（仓库带 `vcpkg.json`），它会**把 installed 树同步到该 triplet 的计划**：计划里没有的包全部卸载 —— 包括另一个 triplet 的。实测：为修 windows 腿跑的 manifest install 把 9 个 `*:arm64-android`（aom / cpu-features / ffmpeg / libjpeg-turbo / libsodium / libvpx / libyuv / openssl / opus）连同 `arm64-android\include` 整个删掉（404 个头文件）；反过来为修 android 腿跑的 install 又卸掉 `x64-windows-static` 的头文件。也就是说 **两条腿会互相删对方的 C 库**，而报错要在几分钟后才出现在 bindgen 里：`libs/scrap/src/bindings/vpx_ffi.h:1:10: fatal error: 'vpx/vp8.h' file not found`（`libs/scrap/build.rs:161` panic）。
    **`$env:VCPKG_MANIFEST_PRUNE='0'` 没法阻止它**（vcpkg 2026-07-27 实测，之前 README 这里写错了）：设了还是打印并执行 `The following packages will be removed: aom:arm64-android ...`。可信的只有 **classic 模式**（在 vcpkg 根目录按港口名装，不做同步）。工具就是入库的 `stealth/vcpkg-repair.ps1`：
    ```powershell
    # 修 x64-windows-static（windows 腿要的那套）：classic 模式 + 装完自己重跑 av-archive
    powershell -NoProfile -ExecutionPolicy Bypass -File stealth\vcpkg-repair.ps1
    powershell ... -File stealth\vcpkg-repair.ps1 -Triplet arm64-android   # android 腿那套
    # 只查不装（1 秒；`stealth/build-windows.ps1` 的预检用的就是这个，退出码 1 = 缺）：
    powershell ... -File stealth\vcpkg-repair.ps1 -Check
    # 交互时也可以 dot-source（只定义函数：`Test-VcpkgHeaders` / `Invoke-VcpkgRepair`）——
    # 但脚本里别 dot-source：它的 param 默认值会写进调用方的作用域（`$Tree` 首当其冲）
    ```
    实测：`x64-windows-static` 被 prune 后修复 **23 s**（263 → 424 个文件、4 个头文件齐）；已是全套时再跑一次 **1 s**（幂等 no-op）；同一趟前后对比 `arm64-android` 570 / `arm64-osx` 360 / `x64-windows` 224 全部不变 ⇒ classic 模式确实不 prune。「没 binary cache 时 `aom` 2 min、`ffmpeg` 源码编译 15 min 级 ⇒ 修一次 20-40 min」只在**冷缓存**成立（`D:\vcpkg\packages\` 和 binary cache 还在时只是秒级），别照着它安排时间。修完照例要重跑 `stealth\av-archive.py`（新落地的 `.lib` 里又带上本机编译路径；`vcpkg-repair.ps1` 自己会调，`stealth\build-windows.ps1` 也会调）。android 腿与 windows 腿**先后跑、别并行**（同一 `target\`、同一 `D:\vcpkg\installed`），而且每跑完一条腿取另一条腿之前先用 `Test-VcpkgHeaders` 自查一次。

本机实测（release / soft）：`cargo build --lib --features flutter,stealth` 冷编 6m57s、`dylib_virtual_display` 1m46s、`flutter build windows --release` 124s；产物 `build\out\stealth-soft-release-windows-x86_64` = 15 个顶层文件 / 91 个文件 / 73.9 MB，与 CI 的 windows 包（15 / 91 / 75.6 MB）逐项对齐，差的 1.7 MB 就是 `hwcodec`/`vram`。包内品牌图（`icon.svg` 85 B、`scam.png` 133 B）已空白；直接跑包里的 `hostcore.exe --stealth status`：

```
stealth: build=true active=true authorized=false allow-ui=false allow-client=false
id=217581503   server/key/api/relay: baked="" current=""（未预置中继）
```

行为校验用 `build\local-verify.ps1`（清单 + 品牌图 + `--stealth status` + `-Run` 无窗口/进程/监听检查）。注意 `authorized=false` 时首次授权还没做，`-Run` 一定会看到窗口 —— 先把「安装 + 固定密码」跑完（`--silent-install` 然后提权 `--stealth authorize --password <pw>`）再验隐密行为。

### 6.4 Windows 绿色单文件（portable，一个 exe）

**先说清为什么 flutter 版必然是一堆 dll**（91 文件 / 74 MB，不是配置没调对）：

| 文件 | 为什么在 |
|---|---|
| `rustdesk.exe` 376 KB | 只是 flutter 的 Win32 runner 壳（`flutter/windows/runner/main.cpp`），`BINARY_NAME` 见 `flutter/windows/CMakeLists.txt:7` |
| `flutter_windows.dll` 18 MB | flutter 引擎官方只发 dll（Skia/合成栈在里面），按文件名加载 ⇒ 没法静态链进 exe |
| 12 个 `*_plugin.dll` | 每个 flutter 插件在 CMake 里都是独立 dll：desktop_drop、desktop_multi_window、file_selector_windows、flutter_custom_cursor、flutter_gpu_texture_renderer、screen_retriever、texture_rgba_renderer、uni_links_desktop、url_launcher_windows、window_manager、window_size |
| `dylib_virtual_display.dll` 300 KB | `libs/virtual_display/dylib` 单独 cargo 编，运行期按名字加载（见 §6.3 坑 6） |
| `librustdesk.dll` 37.6 MB | rustdesk 核心是 `crate-type = ["cdylib", ...]`（`Cargo.toml:13`），runner 经 frb bridge FFI 调它，`flutter/windows/CMakeLists.txt:106-108` 把它当 runtime 组件拷过去 |
| `data\flutter_assets` | 字体 / 图片 / l10n，运行期按路径读 |

「单 PE」在 flutter 线上做不到；老 sciter 线也不行 —— `inline` feature（`build.py:318`）只把 UI 的 css/tis 文本内联进 exe，`sciter-rs` 依赖是 `branch = "dyn"`，sciter.dll 仍然要落盘。所以绿色单文件只能是「一个 exe + 首启动自解压」。

**做法 = 上游自带的 packer**（`libs/portable`，即 `build.py:888-903` 那条没传 `--skip-portable-pack` 的路）：`generate.py` 把整个 bundle 用 brotli(level 11) 压成 `data.bin`，`bin_reader.rs:10` 的 `include_bytes!` 烘进 packer exe，同时烘一份 `app_metadata.toml` 的时间戳。CI 已经出这个产物：`stealth-<soft|hard>-portable-windows-x86_64.exe`（windows 腿的 `Pack single-file portable` + `Smoke test the single file` 两步）。本机对应 `build\local-portable-pack.ps1`：

```powershell
# soft：载荷就是本机 soft 产物目录，主 exe 改名 => 进程名和解压目录都跟着变
powershell -NoProfile -ExecutionPolicy Bypass -File build\local-portable-pack.ps1 `
  -Payload build\out\portable-src -ExeName stealth-soft.exe `
  -Out build\out\stealth-soft-portable-windows-x86_64.exe
# hard：载荷取 hard worktree 的产物，packer 仍在 soft 树里编（libs/portable 是所在树的
# workspace 成员，exe 内容只取决于烘进去的 data.bin，跟哪个树编的无关 ⇒ 复用依赖少编 2 分钟）
powershell -NoProfile -ExecutionPolicy Bypass -File build\local-portable-pack.ps1 `
  -Payload build\out\portable-src-hard -Src E:\work\rustdesk-hard\build\out\stealth-hard-release-windows-x86_64 `
  -ExeName stealth-hard.exe -Out build\out\stealth-hard-portable-windows-x86_64.exe
```

本机实测（都是 release / 精简档 `flutter,stealth`）：

| 变体 | 载荷目录 | blob（烘进 exe 的 `data.bin`） | 单 exe |
|---|---|---|---|
| soft | 91 文件 / 77 495 672 B（`librustdesk.dll` 37 591 040，含 `authorize` 便携分支那次改动） | 23 124 414 B | **23 960 576 B = 22.9 MB** |
| hard | 91 文件 / 75 214 200 B（`librustdesk.dll` 35 309 568，物理删了 sciter UI ⇒ 少 2.2 MB） | 22 396 204 B | **23 232 512 B = 22.16 MB** |

`generate.py` brotli-11 压缩约 145 s，packer 全量编 50 s（复用同一棵树的依赖时约 20 s）。跑法与目录包完全一致：

```
stealth-soft-portable-windows-x86_64.exe --stealth status   → build=true active=true authorized=false ... id=217581503
                                     --get-id               → 217581503（二次启动 329 ms，只打 skip xxx.dll）
                                     --server               → 被控端进程 = %LOCALAPPDATA%\stealth-soft\stealth-soft.exe
stealth-hard-portable-windows-x86_64.exe --stealth status   → 同上，被控端进程 = %LOCALAPPDATA%\stealth-hard\stealth-hard.exe
```

绿色语义（这就是它和 zip 包的差别）：

- 首启动把 91 个文件解压到 `%LOCALAPPDATA%\<载荷 exe 名>\`（soft 实测 93 文件 / 77.6 MB，hard 93 文件 / 75.4 MB，多的两份是 `meta.toml` 和隐私模式用的 `RuntimeBroker_rustdesk.exe`）；exe 里烘的时间戳一致就复用（打 `skip`），换了新版本才重建。
- **不写注册表、不进 `Program Files`、不装服务** ⇒ 也就没有自启。绿色常驻用计划任务：
  `schtasks /Create /TN stealth /SC ONLOGON /TR "\"C:\path\stealth-soft-portable-windows-x86_64.exe\" --server"`
  反过来，愿意放弃绿色就用它自带的 `--silent-install`（我们的 `#[cfg(windows)]` CLI：解压 → 装服务 → 固定密码一步完成）。
- 载荷里的主 exe 改名成 `stealth-soft.exe` / `stealth-hard.exe` 是刻意的：packer 的解压目录和进程名都跟着它（`src/main.rs app_dir_name`），而 zip 包里保留 `rustdesk.exe`（`res/msi`、`stealth/deploy-windows.ps1` 按这个名字找路径）。
- 单文件上 `--stealth authorize --password <pw>`、`--stealth server` 一样能用（配置还是 `%APPDATA%\RustDesk`）。
- `authorize` 在**未安装（绿色）状态**下走的是便携分支（`src/stealth.rs::authorize()` 的 `!is_installed()` 分支）：写固定密码 + 写锁死 option + 拉起 `--server`，**不装服务、不要求管理员**；已安装状态仍走原路径（IPC 设密码 + `install_service()`）。便携分支的输出会直接告诉你缺了什么：

  ```
  .\stealth-soft-portable-windows-x86_64.exe --stealth authorize --password 123456
    Stealth authorized (portable build, no boot service): approve-mode=password, permanent password
    required, tray and windows disabled. `--server` is running now; to keep it running after a
    reboot add a logon task: schtasks /Create /F /TN stealth /SC ONLOGON /TR "<this exe> --server". id=217581503
  ```

  落盘复核（`%APPDATA%\RustDesk\config\`）：`RustDesk2.toml [options]` 里 `stealth-mode='Y'`、`stealth-authorized='Y'`、`approve-mode='password'`、`verification-method='use-permanent-password'`、`allow-hide-cm='Y'`、`hide-tray='Y'`、`enable-check-update='N'`、`allow-auto-update='N'`；`RustDesk.toml` 里 `password` 已写。之后 `--stealth status` = `authorized=true approve-mode=password verification-method=use-permanent-password allow-hide-cm=Y`。
- 回环「能不能被连接」实测（`stealth\test-green-direct.ps1`，同一台机器两个变体互连；脚本已随补丁入库，纯 ASCII、PS 5.1 直接跑）：绿色版没有服务 ⇒ 也没有服务侧配置可隔离（配置目录来自 Windows 的 Roaming Known Folder，改 `$env:APPDATA` 无效，两个变体共用同一个 id），所以走 **direct access**：`RustDesk2.toml [options]` 加 `direct-server='Y'`、`direct-access-port='21118'` → 服务端日志 `Direct server listening on: Some(Ok([::]:21118))` → 另一端先 `--stealth allow-client`（隐密版默认禁出站，`--connect` 会被自己的策略挡住）再 `--connect 127.0.0.1:21118 --password 123456` → 服务端出现 `direct access from [::ffff:127.0.0.1]:56649`、无头 CM `Got new connection`、`new video service: monitor0`、`new encoder: AOM(... width=2560, height=1600)`，说明**密码通过、不需要点接受**，会话已建立。

坑：

1. `generate.py` 要 python 的 `brotli`（CI 里加了 `pip install -r libs/portable/requirements.txt`）。
2. packer 是 **workspace 成员**（`Cargo.toml:224`）⇒ 产物在仓库根 `target/release/hostcore-portable-packer.exe`，不在 `libs/portable/target`。
3. packer 解压后 `spawn` 完就退出（`main.rs execute()`），`--stealth status` 那行是孙进程写在继承的句柄上的 ⇒ 冒烟测试必须轮询输出文件，不能假定 `cmd /c` 返回时输出已落地。反过来也别等它：`authorize` 会拉起 `--server`，那个孙进程一直持有 stdout 句柄，`Start-Process -Wait` / `cmd /c "... > file"` 的管道都会挂死。
4. **别用 `cmd /c "exe args > file 2>&1"` 跑这个冒烟**：cmd 只在引号内没有重定向元字符时才剥掉最外层引号，带 `>` 时不剥 ⇒ 它把 `.` 当命令执行（CI 里报 `'.' is not recognized as an internal or external command`）。CI 与本机都改成 `Start-Process -FilePath <full path> -ArgumentList ... -RedirectStandardOutput/-RedirectStandardError`，完全不过 cmd 的引号层（PowerShell 里 `'"' + $x + '"'` 拼引号也踩过：多行字符串拼接时 `\r\n` 会钻进引号中间）。
5. `libs/portable/data.bin` 和 `app_metadata.toml` 是构建产物（时间戳要烘进 exe），已加进 `libs/portable/.gitignore`，别提交。
6. 单 exe 自己的图标仍是上游 `res/icon.ico`（`libs/portable/build.rs` 写死 `../../res/icon.ico`）；soft 的品牌中性化只做了 flutter 侧资源 ⇒ 连 exe 图标一起中性化得改 build.rs 的图标路径。hard 分支已把 exe 的版本信息烘成中性（`flutter/windows/runner/Runner.rc:93-98`：`ProductName=Remote`、`OriginalFilename=remote.exe`），soft 那份还是 `RustDesk`。
7. `-e` 指的路径必须在 `-f` 目录里面（generate.py 会校验），改名要在 generate 之前做。
8. 绿色版被连接的两条路都要自己确认：中继路线没有烘进服务器就回落公共 `rs-ny.rustdesk.com`（`--stealth status` 里 `pinned=true`，现场改要 `--stealth pin N`）；直连路线要 `direct-server='Y'`（上游 `--option` 要求「已安装 + root」，绿色版用不了 ⇒ 直接改 `RustDesk2.toml`）。
9. 本机 shell 所在的窗口站不是完整交互桌面时，服务端会刷 `HDR DuplicateOutput1 failed: hr=0x80070005` + `Error of monitor0 service: Failed to copy screen to Windows buffer` —— 会话照样建立（有 `new video service` / `new encoder`），只是画面是黑的；这是跑测试的环境，不是隐密改造的问题。
10. 两个变体同机互连会有 `Rejected unauthorized connection on ipc channel due to executable mismatch`（soft 的服务端 ↔ hard 的客户端，上游 v1.5.5 的本地 ipc 会校验对端 exe 路径）——只是本机 ipc 的噪音，不影响 tcp 会话。实际部署两端用同一个 exe 就不会出现。

### 6.5 本机 Android 编译（Windows 宿主，出 apk）

`stealth\build-android.ps1`（已入库）与 CI 的 android 腿同序：vcpkg C 库 → `cargo ndk` 编 rust 核心 → 拷 `jniLibs` → gradle 补丁 → `flutter build apk` → 改名 + sha256。本机口径（2026-12-11 定）：**只 arm64-v8a** + **soft** + **debug 签名**（不用 keystore，可直接 sideload）。

**本机 android 的两个「故意脏」文件**（不入库，`stealth-hard`/`stealth` 分支上都没有）：`flutter/android/gradle.properties`（`-Xmx1024M` → `-Xmx3g` + gradle 仓库重试/超时）和 `flutter/android/app/build.gradle`（release 的 `signingConfig signingConfigs.release` → `.debug`）。它们是本机跑 gradle 的临时补丁；CI 的 android 腿自己打补丁（`flutter/build.yml` 那套），不靠这两处。看到 `git status` 里有它们别顺手 commit。

```powershell
stealth\build-android.ps1 -Abi arm64-v8a -Only all          # deps → lib → apk 全程
stealth\build-android.ps1 -Abi arm64-v8a -Only deps         # 只装 vcpkg C 库（含 openssl/libsodium + x64 COFF 件）
stealth\build-android.ps1 -Abi arm64-v8a -Only lib -Clean   # 只 rust 核心（-Clean 清掉被我们改过 build.rs 的 crate 缓存）
stealth\build-android.ps1 -Abi arm64-v8a -Only apk          # 只 gradle/flutter 打包
# hard 变体：-Tree E:\work\rustdesk-hard（分支名决定 soft/hard，产物名自动跟着变）
```

前置件（版本全部钉 CI android job 的值，env 单一真源 = `D:\android-env.cmd`）：

| 组件 | 版本 | 装在哪 |
|---|---|---|
| JDK | 17.0.13+11 | `D:\java\jdk-17.0.13+11` |
| Android SDK | platform-tools + `platforms;android-36` + `build-tools;36.0.0`（许可已 accept） | `D:\Android` |
| NDK | **r28c** | `D:\Android\ndk\android-ndk-r28c` |
| cargo-ndk | 3.1.2 | `cargo install` |
| Rust | **1.75.0** + `aarch64/armv7/x86_64-linux-android` | rustup |
| Flutter | 3.24.5（+ `flutter_3.24.4_dropdown_menu_enableFilter.diff`） | `D:\flutter\flutter` |
| vcpkg | `D:\vcpkg`，triplet `arm64-android`（真件）+ `x64-windows-static`（宿主 COFF 件） | 见坑 1/3 |
| LLVM | 15.0.6（bindgen 的 libclang，NDK r28 不带） | `C:\Program Files\LLVM\bin` |
| Git bash | `C:\Program Files\Git\bin\bash.exe`（跑 `flutter/ndk_arm64.sh`） | 已有 |

本机实测（soft / arm64-v8a / debug 签名 / `--features flutter,hwcodec,stealth`）：

- rust 腿（= `flutter/ndk_arm64.sh`）冷编 **9m16s** ⇒ `target/aarch64-linux-android/release/liblibrustdesk.so` **38 676 696 B**，脚本把它 + NDK 的 `libc++_shared.so`（9 236 352 B）放进 `flutter/android/app/src/main/jniLibs/arm64-v8a/`（这两个文件被 `flutter/.gitignore:40` 排除，不入库）。
- apk 腿 ⇒ `flutter/build/app/outputs/flutter-apk/app-arm64-v8a-release.apk`（flutter 报 29.2 MB）→ `build\out\stealth-soft-android-arm64-v8a.apk` = **30 665 114 B**，sha256 `C850AD8C7E7AD2EB1C42D542254CF840258CCB16CF8B641C7CB0D3A5B37DA2A0`。
- 产物复核（`D:\Android\build-tools\36.0.0\aapt.exe dump badging`）：`package: name='com.carriez.flutter_hbb' versionCode='2073' versionName='1.5.5'`、`sdkVersion:'22'`、`targetSdkVersion:'36'`、`native-code: arm64-v8a`；zip 内 `lib/arm64-v8a/{librustdesk.so 38 676 696, libflutter.so 10 714 752, libapp.so 12 518 304, libc++_shared.so 9 236 352}`；签名 = debug key（`META-INF/CERT.RSA`）。名字与 CI 的 artifact 一致（`stealth-<变体>-android-<abi>`，workflow L1064-1065）。
- 隐密行为不看 apk 看代码：android 侧没有 CLI（`src/stealth.rs` 的移动端分支没有 `--stealth`），首次授权 = 首启动打开授权 + 在 App 里设固定密码；常驻与「亮屏即唤起」见 §5.1，通知小图/启动器图标见 §4。
- 同一 apk 的补充复核（`build\apk-extra-checks.ps1`）：签名 = **Android Debug key**（`apksigner verify --print-certs` ⇒ `CN=Android Debug`，可直接 sideload，与 CI 同口径）；包内 `res/` 337 条目、launcher 图标全是被换白后的 **81 B** 级 png（`assets/.../icon.svg` 85 B、`scam.png` 133 B）；`classes.dex` 里 `hostcore` **1**（`System.loadLibrary(BuildConfig.NATIVE_LIB)`）、`com.hostapp.core` 2、`org.rustdesk` 0；dart 侧 `libapp.so`（12 518 304 B）`org.rustdesk` / `carriez` / `Purslane` **0**、`rustdesk.com` 5、`rustdesk` 47（都是 dart 侧的链接与标识符，见 §7 遗留）。
- **2026-12-13 重跑 + 产物层闸（soft / arm64-v8a，`build\logs\av-android-20261213b.log`）**：这一轮 android 的产物层要清**两处**，`stealth\build-android.ps1` 都做了 —— ① `jniLibs/arm64-v8a/` 落地后（`libhostcore.so` **33 430 584 B** + NDK `libc++_shared.so` 9 236 352 B）跑 `python stealth\av-scrub.py --apply --check --dir <jniLibs>` ⇒ **1 文件 / 3 处**（`C:\Users\hiim`→`/u\Users\hiim`、`RUSTDESK`→`HOSTCORE`、`.cargo\`→`/cargo\`；第三条是这轮新加的 `DOTDIRS` 规则，清的是 `cc` crate 烘进 DWARF 的 `\.cargo\git\checkouts\kcp-sys-…\kcp\ikcp.c`）；闸对这两只 `.so` ⇒ `TOTAL banned hits: 0`（改名前 12-12 21:02 那只 apk 是 **1767 命中**：`brand-hbb` 137 / `proto-hbb` 157 / `brand-rustdesk` 52 / `upstream-relay` 12 / `ipc-channel` 2 / `build-path-ws` 1405 / `build-path-user` 1 / `brand-in-file` 1）。② apk 出好后（`lib/arm64-v8a/libapp.so` 是 flutter 自己编的 dart AOT，**不在 jniLibs**）跑 `av-scrub --zip --apply --check` ⇒ **1 条目 / 3 处**（`file:///E:/work/rustdesk/…` 的 dart 源 URI、`rustdesk`、`21118` 占位），再 `zipalign -p -f 4` + `apksigner sign`（debug keystore）重签 ⇒ `apksigner verify` 通过。
- 最终产物：`build\out\stealth-soft-android-arm64-v8a.apk` = **30 802 116 B**、sha256 `ca0ba768d2303723…` ⇒ `build\av-gate.ps1 -Strict -Expect hostcore,HOSTCORE_,libhostcore,hostbase,hostcore_app` 对 486 条目 **0 命中** + 五个 token 全 `present=True` + `GATE: PASS`；`build\av-scan.ps1` ⇒ `VERDICT: CLEAN`（raw `build\logs\av-scan-stealth-soft-apk-20261213-013614.raw`）。腿本身：全腿（`-Only all`）第一跑 15 min、缓存热后第二跑 **2 m 49 s**（cargo/gradle 全 up-to-date）。apk 比改名前大 1.17 MB = 条目重写后整档重压（见坑 15）。**依旧没有 adb 设备/模拟器 ⇒ 只做到「编出来 + 条目级静态核验 + 重签验证」，没装过、没跑过。**
- `-Only apk` 快路径实测（2026-12-13 02:00 那一跑，只改 `stealth\build-android.ps1` 之后）：`build\run-av-android-20261213.ps1 -OnlyApk` 全程 **1 m 57 s**（02:00:28 → 02:02:25），其中 ANDROID 段 **79 s** —— 跳掉 vcpkg 依赖步与 `cargo ndk` rust 腿，只跑 gradle/flutter 打包 + 两拍 scrub + 重签。jniLibs 那一拍是 **no-op（0 文件改写）**（上一次全腿已把 `.so` 洗过，`--apply` 幂等），apk 那一拍仍改写 **1 条目 / 3 处** 并重签 ⇒ 产物与全腿那一跑**逐字节相同**（同一个 `ca0ba768d2303723…`）⇒ 这条快路径适用于「只改 flutter / kotlin / 资源」的迭代。顺带修了 runner 自己的传参坑：`Run-Child x $f @(a,b) + $only` 只把 `@(a,b)` 传进去，`+ $only` 变成裸参数⇒ 想跑 `-Only apk` 实际跑的是全腿（先把参数拼进一个变量再传）。
- 同一轮改名后、产物层 scrub 接上去之前的那一跑（对照数据，闸在那跑报 **1782 命中**，见上一条的 ①）⇒ `.so` 改名放进 jniLibs 为 `libhostcore.so` **33 449 208 B**（+ NDK `libc++_shared.so` 9 236 352 B）；apk 腿 ⇒ `build\out\stealth-soft-android-arm64-v8a.apk` **29 635 977 B**、sha256 `52e198919856d777b3398929f0a140b1787988c0c153a0a3b8a8403fa1359bbf`。`aapt dump badging`：`package: name='com.deskrelay.deskrelay' versionCode='2073' versionName='1.5.5'`、`sdkVersion:'22'`、`targetSdkVersion:'36'`、`native-code: arm64-v8a`、`application-label:'DeskRelay'`（所有 locale 都是 `DeskRelay`）、`launchable-activity: com.hostapp.core.MainActivity`（AGP namespace，见 §3.1）、权限含 `SCHEDULE_EXACT_ALARM`（§2.2 的 `AlarmManager` 心跳）。包内 486 条目、`.so` 只有 `libhostcore / libapp / libflutter / libc++_shared` ⇒ **`librustdesk.so` 0 条**；`assets/flutter_assets/assets/icon.svg` 85 B、`scam.png` 133 B（已空白）。抽出 `libhostcore.so` 用 `build\strings-scan.ps1`：`org.rustdesk` / `Purslane` / `rs-ny` / 上游公钥 / `carriez` **0**，`rustdesk.com` 8（多为文档链接与 `admin.rustdesk.com`）、`DeskRelay` 1、`relay.example.com` 2（baked 中继已烘进去）、`rustdesk` 157（crate 路径 / panic 位置，见 §7）。**没有 adb 设备/模拟器 ⇒ 只做到「编出来 + 包内静态核验」，没装过、没跑过。**

坑（都是「Windows 宿主编 android」特有的，Linux/CI 上不存在）：

1. **vcpkg 的 C 库要本地 overlay triplet**：aom 的 `enable_language(ASM)` 在 Windows 上找裸 `as`，NDK 只给 clang/llvm-as ⇒ 用 `D:\xcompile\triplets\arm64-android.cmake`（钉 `CMAKE_ASM_COMPILER` 到 NDK clang）：`vcpkg install --triplet arm64-android --x-install-root=D:\vcpkg\installed --overlay-triplets=D:\xcompile\triplets`（等价 `flutter/build_android_deps.sh arm64-v8a`，产出 aom/libavcodec/libavformat/libavutil/libvpx/libyuv/libopus/libjpeg-turbo/cpu_features/ndk_compat）。脚本另跑一次 `deps-extra`：`openssl:arm64-android libsodium:arm64-android openssl:x64-windows-static libsodium:x64-windows-static`。仓库 `vcpkg.json` 不动 ⇒ CI 的依赖集不变。
2. **vendored OpenSSL / libsodium 在这台机器上编不出来**（`openssl-src` 要 Unix make、`libsodium-sys` 要 autotools）⇒ 一律指向已编好的 vcpkg 件：`OPENSSL_DIR` + `OPENSSL_STATIC/OPENSSL_NO_VENDOR/NO_PKG_CONFIG/NO_VCPKG`、`SODIUM_LIB_DIR`。`libsodium-sys 0.2.7` 在 msvc 宿主下按 `cfg!(target_env="msvc")` 拼库名 ⇒ 目标端要 **`liblibsodium.a`**（`libsodium.a` 的拷贝，脚本自动做）。
3. **MSVC 宿主会把交叉 triplet 里的 ELF 归档打进 rlib**：rustdesk 自己的 build script 是按宿主编的，也看到上面那些 env，rustc 会把找到的原生归档塞进 rlib ⇒ 宿主 link 挂 `error: linking with link.exe failed: exit code: 1136`（`LNK1136: 无效或损坏的文件` + 一串 `LNK2019: crypto_*`）。对策：交叉 lib 目录里同时放 **x64 COFF** 的 `libssl.lib/libcrypto.lib/libsodium.lib`（宿主取它们，目标端仍取 `.a`）。
4. **cargo-ndk 在 Windows 生成的 `cc.exe/cxx.exe` 包装只传裸 `--target=<triple>`** ⇒ `__ANDROID_API__` 完全未定义：bionic 头把 API 门控符号全藏了，libc++ 头还在用 ⇒ oboe 报 `condition_variable.h:226:14: use of undeclared identifier 'pthread_cond_clockwait'`（Linux 上 cargo-ndk 用的是 `aarch64-linux-android21-clang++` 这种自带 API 的包装，没这问题）。对策：`CFLAGS_aarch64_linux_android` / `CXXFLAGS_...`（含大写拼法）= `-D__ANDROID_API__=21`，与 `--platform 21` 一致。
5. **bindgen**：NDK r28 不带 `libclang.dll` ⇒ `LIBCLANG_PATH` 指 LLVM 15；libclang 不会自己算 driver 的 builtin 头目录（`stddef.h` 找不到，报在 bionic 的 `stdint.h:35`）⇒ 显式 `-resource-dir C:/PROGRA~1/LLVM/lib/clang/150~1.6`（**必须 8.3 短路径**：hwcodec 的 build.rs 补丁把这个串按空白切成 `.clang_arg()`，带空格会被切坏）；sysroot 用正斜杠（libclang 在 Windows 上吃反斜杠）。
6. **`-Clean` 里的 `cargo clean -p X` 必须带 `--release`**：android 腿是 release 档，不带只清 debug（`Removed 0 files`）⇒ 改过 build.rs 或换过归档选择的 crate 复用旧 rlib，坑 3 修好了还报同样的 LNK1136。
7. gradle 两处本机补丁**不入库**（CI 用 sed 干同样的事）：`flutter/android/gradle.properties`（`-Xmx3g` + repository 重试）、`flutter/android/app/build.gradle`（`signingConfig signingConfigs.release` → `debug`）。`flutter/android/local.properties`（gitignored）= `flutter.sdk=D:\\flutter\\flutter` + `sdk.dir=D:\\Android`。
8. 品牌图：默认跑 `stealth\strip-assets.ps1`（`-KeepBranding` 跳过；工作树处于 blanked 状态时**别提交**，CI 自己有 strip 步骤）。apk 的 `application-label` 不再写死 —— `AndroidManifest.xml` 用 `${appLabel}`/`${inputLabel}`/`${uniLinkScheme}` 占位，`app/build.gradle` 从身份 env 填（§3.1），实测所有 locale 都是 `DeskRelay`。
9. gradle 首跑会下 maven/SDK（本机自己会 accept「SDK Platform 32」之类），日志里 Kotlin 的 `exception:` 前缀行只是插件编译告警，`Could not close incremental caches` 的 `AssertionError` 也不是失败（真正失败会有 `FAILURE: Build failed`）。CI 那侧的网络失败重试逻辑（workflow L1037-1046）本机没搬，遇 429/DNS 直接重跑 `-Only apk`。
10. 同树不能并行：一个 worktree 只有一个 `target/` 锁 ⇒ android 与 macOS 交叉同时在 `E:\work\rustdesk` 上跑会互相等锁。并行办法 = mac 交叉用 `-Tree E:\work\rustdesk-hard`。
11. **Git bash 的 `link.exe` 会抢掉宿主 MSVC 链接器**（12-12 踩的，脚本已修）：`lib` 腿是 `bash -c ./flutter/ndk_arm64.sh`，Git 把 `/usr/bin` 塞到 PATH 前面，那里有个 coreutils 的硬链接工具也叫 `link.exe`。rustc 用**裸名** `link.exe` 链宿主产物（proc-macro2 / serde / winapi / typenum / thiserror / parking_lot_core / `windows_x86_64_msvc` 的 build script 与 proc macro），于是几十个 crate 同时报
    `error: linking with 'link.exe' failed: exit code: 1`（细看是 `/usr/bin/link: extra operand '...rcgu.o'`）。对策（`build-android.ps1` 里已入库）：`CARGO_TARGET_X86_64_PC_WINDOWS_MSVC_LINKER` = vswhere 找到的绝对 `VC\Tools\MSVC\<ver>\bin\Hostx64\x64\link.exe`，绝对路径不会被 PATH 抢。别改 PATH 顺序：flutter 3.24.5 的 CMake generator 只认 VS17，而这台机器 vswhere 默认给的是 VS18 BuildTools。
12. **`AndroidManifest.xml` 的注释里不能出现 `--`**（12-12 踩的，已修）：本分支在该文件的注释里写了「… is gone with it -- the AGP namespace …」，XML 规范禁止注释内含 `--`，于是 apk 腿挂在
    `Execution failed for task ':app:processReleaseMainManifest'` + `ManifestMerger2$MergeFailureException: Error parsing .../src/main/AndroidManifest.xml`（`flutter build apk` 只给这一行，看不出原因；本地 `[xml](Get-Content -Raw ...)` 一 parse 就指到行号）。这条与宿主无关 ⇒ CI 的 android 腿在新 sha 上也一定会挂，改前的 `targets=all` 复跑都要记得先确认这条已修；CI 侧已加守卫步骤 `Check the android XML files parse`（`stealth-build.yml` android 腿，在 `Gradle heap + debug signing + fetch retries` 之后）。本机自查一行：
    `Get-ChildItem flutter\android -Recurse -Include *.xml | ForEach-Object { [xml](Get-Content -Raw $_.FullName) }`
13. **android 腿会顺手把 Windows 腿的 vcpkg 件删了**（12-12 踩的，脚本已修）：`deps` 步骤从仓库根跑 `vcpkg install --triplet arm64-android`，仓库根有 `vcpkg.json` ⇒ manifest 模式会 prune 掉本次计划之外的已装包，`x64-windows-static` 被砍到只剩 `libsodium`/`openssl` ⇒ 下一次 Windows 重编死在 `magnum-opus`（`opus/opus_multistream.h` not found，见 §6.3 坑 14）。修法 = 该步骤前 `$env:VCPKG_MANIFEST_PRUNE='0'`（`vcpkg install` 没有 `--no-prune` 这个开关）。注意 `deps-extra` 那一步在 vcpkg 根跑、带显式包名 ⇒ 是 classic 模式，本来就不 prune；出事的只有带 `--triplet` 的 manifest 那一跑。代价：修复要重装 22 个端口（无 binary cache ⇒ `aom` 2 min、`ffmpeg` 15 min 级，总 20-40 min）。
14. **改名把 kotlin 的 import 改悬了**（12-13 踩的，`stealth/av-rename.py` 已修）：proto 包 `hbb`→`wire` 的规则原来只匹配 `package hbb;` 和 `hbb.MessageOuterClass`，而 `InputService.kt:37` 是 `import hbb.KeyEventConverter`（`KeyEventConverter` 是我们自己在 `KeyboardKeyEventMapper.kt` 里的类，它的 `package hbb;` 已经改名）⇒ `:app:compileReleaseKotlin` 报 `Unresolved reference 'hbb'` / `'KeyEventConverter'`（挂在 1 m 53 s，前面 cargo 腿白编）。规则改成通用的 `\bhbb\.([A-Za-z])` → `wire.\1`，并在 `stealth/av-rules-check.py` 里补了 4 条针对 `av-rename.py` 的用例（就是这两条 kotlin import + `package wire;` + `package:hostcore_app/`）。
15. **apk 里的产物层串必须「改写条目 + 重签」**（12-13，脚本已做）：两处 loose 文件之外的地方 —— `libhostcore.so` 里 `cc` crate 烘进 DWARF 的 `\.cargo\git\...`（规则加 `DOTDIRS`）、以及 flutter 自己编的 `lib/arm64-v8a/libapp.so`（dart AOT，**不在 jniLibs**：里面是 `file:///E:/work/rustdesk/flutter/.dart_tool/...` 这条 dart 源 URI + `21118` 占位）。apk 条目有 CRC、整档又被签名覆盖 ⇒ `stealth/av-scrub.py --zip <apk>` 按条目等长改写，然后 `zipalign -p -f 4` + `apksigner sign`（默认 debug keystore，`-Keystore/-KsAlias/-KsPass` 可换真 key）。代价：重写要整档重压，486 条目 ⇒ **29 635 977 → 30 802 116 B（+1.17 MB）**，`compresslevel=9` 也没省下来。自查：`python stealth\av-scrub.py --apply --check --zip <apk>`（`--check` 会直接按闸的 pattern 回扫全部条目）+ `apksigner verify`。

16. **runner 里 `Run-Child x $f @(a,b) + $extra` 不会把 `+ $extra` 传进去**（12-13）：命令位置上 `@(a,b)` 是一个参数，后面的 `+ $extra` 变成游离的裸参数 ⇒ 想加的 `-Only apk` 没加上，整腿照跑（表面看只是「慢一点」，实际是没走到那条快路径）。先把数组拼进变量再传：`$a = @(..) + $extra; Run-Child x $f $a`。

### 6.6 macOS：本机只能做「交叉编译校验」

Windows 上没有 Xcode / `xcodebuild` ⇒ **出不了 `.app`/`.dmg`**（上游 mac 腿的 `flutter build macos --release` 必须在 mac runner 上）。本机可达的最高保真度 = 把 rust 核心按 darwin 三元组编到 **链接通过**：`stealth\build-macos-cross.ps1`（已入库）。

```powershell
# 只做类型检查（含 hwcodec 的 bindgen + C++），最快
stealth\build-macos-cross.ps1 -Tree E:\work\rustdesk-hard -Arch arm64 -Profile debug -Only check -Clean -Features 'flutter,stealth,hwcodec,unix-file-copy-paste'
# 真链接出 dylib
stealth\build-macos-cross.ps1 -Tree E:\work\rustdesk-hard -Arch arm64 -Only build -Features 'flutter,stealth,hwcodec,unix-file-copy-paste'
```

口径：rust **1.81.0**（= workflow 的 `MAC_RUST_VERSION`，windows/android 腿仍 1.75）、clang/linker = **LLVM 15.0.6** + `-fuse-ld=lld`、SDK = `D:\xcompile\sdk\MacOSX13.3.sdk`、C 库 = `arm64-osx` staging 目录（真头文件 + **桩归档**，生成器 `D:\xcompile\mac-stage-libs.cmd`）。zig 路线已放弃：ziglang.org 下载 ~16 KB/s、镜像全 404。

本机实测（hard 树 / debug / 上述 features）：`check` = 558 crates、1m49s、exit 0；`build --lib` = 2m39s、链接出 `target/aarch64-apple-darwin/debug/liblibrustdesk.dylib` **134 722 512 B**、magic `CF FA ED FE`（= Mach-O 64 位 arm64）。**桩归档只保证「链接可解析」，不代表能跑** ⇒ 本机的 darwin 产物只用于编译/链接校验，交付的 mac 包仍取 CI 的。

坑：

1. **链接器必须是 `.exe`，不能是 `.cmd` 包装**：cmd.exe 命令行 8191 字符上限，而 rustc 每个 rlib 给一个参数 ⇒ 大链接行被截断，报错只剩光秃秃一行 `error: linking with ... failed: exit code: 1`（真正的 lld 诊断看不见）。用 `CARGO_TARGET_AARCH64_APPLE_DARWIN_LINKER=C:\Program Files\LLVM\bin\clang.exe`，`--target` / `-isysroot` / `-fuse-ld=lld` / `-Wl,-undefined,dynamic_lookup` 全放进 `CARGO_TARGET_AARCH64_APPLE_DARWIN_RUSTFLAGS`（每个参数一个 `-C link-arg=`）。
2. **`.cargo/config.toml` 里 `cfg(target_os="macos")` 表加的 `-C link-args=-sectcreate __CGPreLoginApp __cgpreloginapp /dev/null`**（rustc 会把复数 `link-args` 按空白拆成 4 个链接参数），而 `CARGO_TARGET_<TRIPLE>_RUSTFLAGS` 与那张 cfg 表是**合并**、不是替换 ⇒ `/dev/null` 一定到得了 lld，Windows 上就是 `ld64.lld: error: cannot open /dev/null: no such file or directory`。`/dev/null` 在 Win32 里是**驱动器相对**路径（= `<cwd 所在盘>:\dev\null`，而 cargo 的 cwd 是每个 crate 自己的目录），所以脚本在 workspace 所在盘和 cargo home 所在盘各建一个空 `dev\null`（用 `ld64.lld` 单独验证过：文件存在时这条错误消失）。
3. 自己往 rustflags 里加参数要用单数 `-C link-arg=<一个 token>`；复数 `link-args="a b c"` 会被 cargo 的空白拆分漏成 rustc 的输入文件（`multiple input filenames provided`）。
4. 「把**宿主** cfg 当**目标** cfg」是一整类必修问题：仓库侧 `build.rs`（winres 的 `Can only compile resource file when target_env is "gnu" or "msvc"`）、`libs/clipboard/build.rs`、`libs/scrap/build.rs` 已按 `CARGO_CFG_TARGET_OS` 改好并入库；git 依赖 `machine-uid`、`hwcodec`、`keepawake-rs` 只能改 `~/.cargo/git/checkouts` 里的 checkout（副本在 `D:\xcompile\{machine-uid,hwcodec,keepawake}-build.rs`，换机要重新覆盖）。hwcodec 还多两处：bindgen 不读 `BINDGEN_EXTRA_CLANG_ARGS` ⇒ 补丁读 `RUSTDESK_XCOMPILE_CLANG_ARGS` 并逐 token `.clang_arg()`；`#[cfg(windows)]` 的 `d3d11/dxgi` 链接与 `platform/win/win.cpp` 改成按 target 分派。
5. LLVM 15 配 NDK r28 的 libc++ 只能解析 **C** 头（C++ 报 `Libc++ only supports Clang 16 and later`）；darwin 侧没问题（SDK 的 libc++ 版本老）。android 侧 hwcodec 的五个头（`common.h`、`callback.h`、`ffmpeg_ffi.h`、`ffmpeg_ram_ffi.h`、`mux_ffi.h`）在 `-fsyntax-only`（C 模式）下全 exit 0，真 C++ 由 NDK 自己的 clang（19.0.1）编。
6. 跑本机 cargo 前必须设 `VCPKG_ROOT`（`magnum-opus` 的 build.rs 直接 `env::var("VCPKG_ROOT").unwrap()`）。
7. 已知无害告警：`patch for the non root package will be ignored ... libs\hostbase\Cargo.toml`；`rustfmt.exe is not installed for toolchain 1.81.0`。

### 6.7 本机回路会话（两个 exe 在同一台机器上互连）的三条硬限制

被测的是被控端，控制端也得起一个进程；同一台机器上跑两个包有三条限制，踩之前先看：

1. **同一身份不能自己连自己，跨变体（soft ↔ hard）也一样**。两个包只要身份相同（`HOSTCORE_STEALTH_APP_NAME` 都是 `DeskRelay`），就共用 `%APPDATA%\DeskRelay`、同一组端口、同名命名管道 `\\.\pipe\DeskRelay\query`。控制端连过去时会摸到被控端那个同名管道，而上游 IPC 信任校验是按**可执行文件路径**认人的 ⇒ 日志刷
   `Rejected untrusted Windows IPC server at '\\.\pipe\DeskRelay\query': Peer executable path mismatch … peer_exe='…\stealth-hard.exe', current_exe='…\stealth-soft.exe'`
   （`src/ipc/windows.rs:100`、`src/ipc/auth.rs:676`），两边还要抢同一块桌面。⇒ **同身份同时只能有一个变体在跑**；回路会话必须用**两个身份**：
   `build\test-green-direct.ps1 -App <被控端身份> -ClientApp <控制端身份> -ServerExe <…> -ClientExe <…>`
   （`-ClientApp` 就是为这个加的）。本机现成的第二身份包 = 软树另烘的 `build\out\peer-relaypeer\rustdesk.exe`（身份 `RelayPeer`，配置目录 `%APPDATA%\RelayPeer`，§1.1 第三条实测用的也是它）。
2. **Windows 会话锁屏时采集必然失败**（与变体无关）：`LogonUI` 在跑 ⇒ DXGI `DuplicateOutput1` 返回 `0x80070005`，GDI 回落的 `BitBlt` 也返回 0（`libs/scrap/src/dxgi/gdi.rs:104`）⇒
   `WARN [libs\scrap\src\dxgi\mod.rs:223] HDR DuplicateOutput1 failed: hr=0x80070005` + `ERROR [src\server\service.rs:308] Error of monitor0 service: Failed to copy screen to Windows buffer`。
   锁屏状态下最多只能证到「连接被接受 + 起 `--cm` + `new video service: monitor0` + `new encoder: AOM(2560x1600)`」；要看到首帧/画面，console 会话必须保持解锁（17:37 那次中继实测就是这么拿到 `Received first video frame` 的）。
3. **包装脚本不能用 `Start-Process -Wait -RedirectStandard*`**：`-Wait` 等的是重定向管道到 EOF，继承了句柄的孙进程会把这一阶段吊住 —— 本轮真凶是 MSVC 的 `vctip.exe`（cl 的 telemetry helper，编译结束后还活几分钟），现象是「pack 阶段像卡死了 10 分钟」。走 `cmd /c "… > log 2>&1"`（§6.3 的 `Run-Step` 早就是这么写的，本轮把 hard 的 run 脚本也改成这个）。

`build\test-guard.ps1` 的哨兵判定也修了一条**测试自己留脏**的假失败：种 `key = 'none'` 之前先把 `[options]` 里
`key|custom-rendezvous-server|api-server|relay-server` 四行删掉。之前中继实测留下的真 `key = 'jNs6…'` 在插入行的**后面**，
toml 同一张表里重复键取后者 ⇒ 解析出来不是哨兵，`clear_sentinel_options()` 正确地没动手，检查 FAIL 跟代码无关。
修后 soft / hard 都是 **23/23**。

## 7. 注意 / 遗留

1. **无头 CM ⇒ 只能密码连接**：没有「点接受」的 UI。`authorize` 已把 `approve-mode` 锁成 `password`；若手动改回 `click`/`both`，连接会卡在等待接受（这是已知限制，不是 bug）。
2. **改 option 要让服务进程重新读配置**：走 `--option` / `--stealth on|off`（经 IPC 写服务端配置）；纯 `Config::set_option` 只影响当前进程。
3. 运行期开关是**按用户**的（option 在各自配置文件里）；要做到「整机永远隐密」就编译 `stealth` feature。授权标记会经 IPC 让别的用户进程也看得到（`src/stealth.rs::authorized_from_service()`，一次 `ipc::get_options()`）。
4. 隐密 ≠ 改名（旧条目，现已解决）：进程名/服务名/窗口标题/配置目录来自 `get_app_name()`（`src/common.rs:1235`），而 `get_app_name()` 的初值现在由编译期 `HOSTCORE_STEALTH_APP_NAME` 决定（§2.1）。运行期改名仍有另一条路：exe 同级的 `custom.txt`（`load_custom_client` `src/common.rs:2518`、`read_custom_client` `:2616`）+ `src/naming.rs`；custom.txt 的 advanced settings 还能把 `stealth-mode`、`conn-type=incoming`、`disable-settings`、`disable-installation` 作为内置/硬 option 出厂写死（`libs/hostbase/src/config.rs:2920/2929` 的 `is_incoming_only()`/`is_outgoing_only()`，安装时连托盘快捷方式都不写）。两条别混用：编译期身份是单一事实源，custom client 会再引入一套名字来源。
5. 隐私模式（全屏遮罩 `RustDeskPrivacyWindow`，`src/privacy_mode/win_topmost_window.rs`）默认关，本补丁不动它；隐密场景应保持关闭。
6. 卸载/回滚：`--stealth off` 或 `--stealth reset`（清标记）+ 图标 `strip-assets.ps1 -Restore`；服务走上游 `--uninstall-service` / `--uninstall`。
7. 首次授权前仍会出现安装页/主窗口（要把 ID 交给你）；已授权后双击 exe 只会「确保后台在跑」然后退出。安装包升级请用 `--silent-install`（隐密下不弹 Toast）。绿色单文件没有安装页：exe 同目录不会弹任何窗口，`--stealth authorize --password <pw>` 直接在控制台完成（便携分支，见 §6.4），ID 也从它的输出里读。
8. 本 fork 是 AGPL-3.0，fork 内没有上游授权记录；闭源商用「隐密版」需要 RustDesk 官方商业授权。
9. **Linux / macOS 上 `--stealth` 要用 `sudo`（已安装机器）**：`--stealth status|authorize|server|pin` 已加进上游的「root CLI 走用户主 ipc」名单（`src/core_main.rs:962 is_user_main_ipc_scope_cli_command()`），所以 `sudo <app> --stealth authorize` 读到/写的是当前登录用户的 `<app>` 主 ipc（`/tmp/<app>-<uid>/ipc`），不是 root 自己的 `/tmp/<app>-0/ipc`。不加 `sudo` 时它读写的是当前用户自己的配置，已安装机器上服务侧看不到 ⇒ `--stealth status` 会显示未授权。Windows 不需要 `sudo`，管理员 PowerShell 即可。
10. 隐密代码里所有 ipc 调用（读授权标记、推 option、设固定密码、取 id）都走 `src/stealth.rs::ipc()`：在独立工作线程上跑（那些 `ipc::*` 包装各自 `#[tokio::main(flavor="current_thread")]`，在已有 runtime 的线程上直接调会 panic），并且把 Linux/macOS 的 `UserMainIpcScope`（thread-local，`src/ipc.rs:119-157`）带到工作线程上，失败只记日志不炸进程。
11. **移动端 / darwin 的品牌与形态**（2026-12-11 状态）：Android 的包名 / 启动器标签 / deep-link scheme / 原生库文件名已跟着身份走（§3.1），apk 仍需真机安装复核；iOS 只出品牌产物（不出 `.ipa`）；macOS 的 `.app`/`.dmg` 只能在 mac runner 上出，本机只到链接校验（§6.6）。
12. **品牌串清理状态（2026-12-12 改名轮之后）**：符号层、crate/包层、字符串层都动了（工具与对照表见 §2.3）。验收口径是两道闸，不是「我觉得干净」：

    ```
    # 装好的目录 / 单文件解包目录（payload）
    build\av-gate.ps1 -Path <bundle 或 payload 目录> -Strict `
        -Expect @('hostcore','HOSTCORE_','hostbase','hostcore_app')
    # 单文件外层：payload 是 include_bytes! 烘进 section 的 brotli 字节（不是 PE overlay），
    # 给它 -PayloadBin <树>\libs\portable\data.bin，闸按 blob 自己的头尾 4096 B 在 exe 里定位
    # 那一段并跳过（压缩字节会假命中：实测 1 处 `hBb_` 撞 brand-hbb）；blob 的字节本来就由
    # payload 目录那一跑覆盖。定位不到就退回扫整档，并把这件事说出来。
    build\av-gate.ps1 -Path <单文件 exe> -Strict -Expect @('hostcore') `
        -PayloadBin <树>\libs\portable\data.bin
    # apk（native 库不解压存储，所以 .so 条目真能被扫到）
    build\av-gate.ps1 -Path <apk> -Strict `
        -Expect @('hostcore','HOSTCORE_','libhostcore','hostbase','hostcore_app')
    # android：打包前对 jniLibs 解包态的 .so 扫一遍（档案一旦签过就改不动了）
    build\av-gate.ps1 -Path <树>\flutter\android\app\src\main\jniLibs\arm64-v8a -Strict `
        -Expect @('hostcore','HOSTCORE_','hostbase')   # 别要 libhostcore：那是文件名，
                                                       # 闸只看内容 ⇒ 那条会假失败
    # 另：目录形态要单独断言 libhostcore.so 存在（`Test-Path`），名字不在内容里

    python stealth\av-scrub.py --apply --check --dir <bundle 目录> --tree <仓库根>   # 见 §2.3
    python stealth\av-scrub.py --apply --check --dir <jniLibs 目录> --tree <仓库根>  # android
    python stealth\av-scrub.py --apply --check --zip <apk> --tree <仓库根>           # android 条目层
    build\av-scan.ps1 -Path <单文件 exe>,<bundle 目录> -Tag <标签>        # 本机 Defender MpCmdRun
    ```

    `-Expect` 走数组要当心：`-File script.ps1 -Expect a,b,c` 在 PowerShell 里会变成**一个**字符串，数组只能在脚本内部传或用 `-Command`；在 runner 里调闸用 **hashtable splat**（`$sp = @{Path=…; Strict=$true; Expect=$expect }; & av-gate.ps1 @sp`），**数组 splat 会把 `Expect` 列表的第 2..n 个元素当位置参数**塞给别的参数（实测 `-Samples` 收到一个路径 ⇒ 参数绑定异常、闸什么都没扫还 `exit 0`）。`av-scan` 对每个目标单独起一次 `MpCmdRun`（它一次只吃一个 `-File`，多给就 `Bad Command line - Option already specified File`，hr `0x80070667` ⇒ 引擎根本没跑，别把这种 UNKNOWN 当干净）；三个目标都回 `found no threats` 才写 `VERDICT: CLEAN`，部分没解析出来写 `PARTIAL` 并 `exit 2`。

    `av-gate` 的 pattern 表就是我们认为的检测面（品牌词、`hbb`/`carriez`、上游中继域名与 `rs-xx`、STUN 列表、`nip.io`、上游四连端口、`RustDesk Remote Desktop`、packer 条目名、dart 包名、`hbb.` 生成符号…），`-Strict` 下**任一 pattern 命中即 exit 1**；`-Expect` 反过来要求改名后的名字**必须存在**，否则「闸过了」可能只是因为产物是空的。压缩过的单文件 exe 要**连 bundle 解包目录一起扫**（payload 是 brotli，只扫外层只得到偶然命中）。`av-scan` 只证明「本机这一个引擎不报」，别的引擎得线下送扫。

    闸的另外两条口径（2026-12-13 加）：
    - **产物的名字本身也是特征** ⇒ 闸把「相对扫描根的相对路径」（目录形态）与「档案条目名」（apk/zip）各当一个 blob 去扫；根路径自己不算（那是本机 checkout，不随产物走）。所以 `rustdesk.exe` / `librustdesk.so` 这种名字会单独算命中，不用再等字节里的字符串。
    - `-Expect`（改名有没有落地的正向检查）扫**整档**，含被跳过的 payload blob；banned-pattern 普查才跳过 blob。两者口径不同不是矛盾：blob 是压缩的，压缩字节里的假品牌串不能算命中，但「改名后的条目名在不在里面」正是我们要证的。

    已知残余（都有理由，别当漏改）：
    - 函数名 `is_rustdesk()` / `is_rustdesk_virtual_display()` / `try_kill_rustdesk_main_window_process()` / `DeleteRustDeskTestCertsW()`：release 产物里不留符号名，改它们只放大 diff。
    - 第三方 git 依赖源码里的品牌拼写（实测 78 处：`hwcodec` 的 `RUSTDESK_HWCODEC_*` 环境变量名、`arboard`/`rdev`/`kcp-sys`/`webrtc` 的注释与 Cargo.toml 里的 URL）。URL 类**不能改**（改了 fetch 不到）；真正会进产物的只有 hwcodec 那几个 env 名 —— 要不要打补丁由 `stealth/av-gitdeps-census.py` 的清单决定，本轮未打。
    - **产物层的第三方串已经处理**（2026-12-12 改名轮的第二跑查出 8 处，逐文件归属见 `build\logs\bundle-hits-20261212.txt`）：git 插件的日志前缀与编译路径、插件作者的家目录、dart 快照里的生成文件 URI、dart 的上游端口占位。它们不在我们源码里、`--remap-path-prefix` 也到不了，所以由 `stealth/av-scrub.py` 在 build 之后等长重写（见 §2.3）。我们自己的源码只剩一句要改：`IddController.c:100` 长句版 `then reinstall RustDesk with the cert option.`（已加规则）。
    - **闸的 `-Expect` 要按产物形态分档**：bundle / payload 要 `hostcore,HOSTCORE_,hostbase,hostcore_app`，单文件外层只能要 `hostcore` ⇒ 全档 `-Expect` 一把套会在单文件那条假失败。分档的实测理由（2026-12-13，soft 单文件 23 414 784 B、blob 22 564 539 B 在 offset 393 634）：`HOSTCORE_` / `hostbase` / `hostcore_app` 在压缩 blob 里 **0 处明文**，唯一能扫到的改名 token 是条目名表那一处 `.\hostcore.dll`（brotli 把那一小段当 literal 存），所以单文件那条证的是「payload 里装的是改名后的文件」，深层 token 只能靠 payload / bundle 两跑证。
    - **`av-scrub` 改的是已编译二进制的字节**：等长重写不动结构（PE 无内容校验、相对偏移不变、dart 字符串长度前缀不变），本机实测也跑起来了（单文件 `--stealth status` 正常输出 ⇒ rust 侧 dll、packer、配置链都活着）。但隐密构建**不创建窗口** ⇒ 被改过的 `data\app.so` 与 flutter 插件 dll 没有被运行期覆盖到；要覆盖就 `--stealth allow-ui` 或 `*_STEALTH_UI=1` 起一次 UI（见 §1）。
    - **android 的产物层是「改写条目 + 重签」两拍**（2026-12-13）：`libapp.so` 是 flutter 自己编的 dart AOT 快照（不在 jniLibs，也不在我们 `--remap` 的范围里），要清它只能改档案条目 ⇒ 条目 CRC 变了、签名也就废了，必须 `zipalign -p -f 4` 后 `apksigner sign`（`stealth\build-android.ps1` 已接上，默认 debug keystore，`-Keystore/-KsAlias/-KsPass` 换真 key）。副作用：重写要整档重压，**apk 大 1.17 MB**（29 635 977 → 30 802 116 B；`compresslevel=9` 无效），签名换成 `apksigner` 出的那一版（仍是 `CN=Android Debug`，`apksigner verify` 通过 ⇒ 能 sideload）。**没有设备 ⇒ 条目改写对 dart AOT 的「不跑坏」只静态验过（长度不变 + CRC 正确 + 闸干净），首启没验**。
    - **单文件 pack 的 packer 自己是另一次 cargo 编**（`libs/portable/generate.py` 生成 `data.bin` 后顺手 `cargo build -p hostcore-portable-packer`），**不继承**你 shell 里的 `CARGO_ENCODED_RUSTFLAGS` ⇒ 忘了注入时，bundle 与 payload 都干净，只有单文件**外层**多出 32 处 `C:\Users\<user>\.cargo\registry\src\index.crates.io-…\brotli-3.4.0\...`（`build-path-user`/`build-path-ws` 各 16，实测 2026-12-13 hard 腿）。⇒ `build\local-portable-pack.ps1` 现在自己 dot-source `stealth\build-flags.ps1` 并调 `Set-StealthRustFlags`；CI 的 portable 步骤如果在**新 job** 里跑，也必须重注入一次（每个 job 都要）。
    - macOS / iOS 的 `com.carriez.rustdesk` 模板 token 与被比较的 bundle id 值：要连 plist 模板、`res/` 脚本、LaunchAgents label 一起动，等 macOS 腿真机编译时处理（§6.6）。Linux 的 `flutter/linux/CMakeLists.txt` 的 `APPLICATION_ID` 已改成读 `HOSTCORE_STEALTH_APP_ID`。
    - proto 文件名 `rendezvous.proto` / `message.proto` 保持原名（理由见 §2.3）。
    - 上报给中继的机器 uuid（`hostbase::get_uuid()` = `machine_uid::get()`）不是字符串特征，但它是**外发**的机器级标识，改它要连 hbbs 的防伪口径一起考虑。

    这一轮清掉的（原来挂在本条下的都处理了）：`/@rustdesk/` 虚拟路径、`.rustdesk-import-*` / `.rustdeskupdate-*` / `rustdesk-screenshot-*` / `rustdesk-install-*` 之类前缀、dart 侧约 140 处品牌串与 channel 名 `org.rustdesk.rustdesk/host`、FFI 符号 `get_rustdesk_app_name`、`librustdesk.dll` 与 `rustdesk.exe` 两个文件名本身、`flutter/windows/runner/service_control.h` 与 `main.cpp` 的运行期文案、`--remap-path-prefix` 与 `res/blank.ico`/`HOSTCORE_ICON` 的接线、`https://admin.rustdesk.com` 兜底与 `is_public()` 的 `rustdesk.com` 后缀判断、以及 STUN / `nip.io` / api 三组外发特征（现在由 `HOSTCORE_STEALTH_ICE_SERVERS` / `_PUNCH_DOMAIN` / `_PUBLIC_DOMAIN` 烘死，见 §2.1）。实测对照：改名前代码里 `rustdesk` 命中 161 文件 / 703 行 ⇒ 改名后 122 文件 / 456 行（剩下的绝大多数就是上面那几条 + 依赖 URL）。
13. **两个上游「本机不响」的坑（2026-12-12 实机踩到，隐密层已绕开，别再照抄上游做法）**：
    - `crate::common::check_process()` 在 Windows 上走 `wmic.exe`（`src/platform/windows.rs:5019 get_pids_with_first_arg_by_wmic`）。近期 Windows 11 已把 wmic 拆掉（本机 `Get-Command wmic` 空）⇒ 它**恒答「没有这个进程」**。谁用它做「有没有人活着」的判断，谁就会每拍堆一个进程：看门狗就是这么堆出两三个 `--server` 让它们抢 `\\.\pipe\<app>\query` 互相打死（`src/server.rs:703 ipc is occupied by another process, try kill it`）。⇒ 隐密层自己扫进程表（`listener_up()`）。上游别处（`--server` 自己、`check_process` 的各种用法）同样受影响的点：本机绿色版没装服务，只走过我们这条链，其余留观察。
    - `hostbase::config::Config` 的 option 是 `lazy_static` **进程内缓存**（`libs/hostbase/src/config.rs:78 static ref CONFIG2`），只在首次访问时 load ⇒ 长跑进程（`--server`、看门狗）看不见别的进程改的 option。要看「外部改没改」必须走 `Config::get_option_from_file()`（vendor 侧新增）。上游 `--server` 里的 option 热更靠 ipc 推送，也是同一个道理。
14. **身份把公网 STUN 清空 ⇒ 上游那一次 IPv6 探测会 abort 整个进程**（2026-12-13 实机踩到，已修 `src/common.rs`）：`Set-StealthIdentity -IceServers ''` 让 `hostbase::webrtc::default_stun_servers()` 返回空 `Vec`，而 `src/common.rs::test_ipv6()` 直接把它交给 `futures_util::select_ok` ⇒ 空迭代器 panic（`select_ok.rs:38`）+ `[profile.release] panic = 'abort'` ⇒ 不是「探测失败」而是进程当场没了，`--server` 也一样死。现场长相：`--stealth authorize` / `--stealth guard on` 的输出里出现 `iterator provided to select_ok was empty`，看门狗 23 项里挂 5 项（全是「`--server` 在两拍之间自己死了」），紧随其后的 `--stealth status` 空输出 ⇒ 容易被误判成看门狗或配置链的 bug。⇒ 凡是「把外发端点清空」的身份，都要顺手查一遍上游「拿到列表就 select」的点：`client.rs` 另三处 `select_ok`（`:595` / `:1137` / `:1524`）不会空（前两个恒 `push`、最后一个先判 `is_empty`），`webrtc.rs::parse_ice_servers` 走的是另一条路（空串不动 ICE）。修法是空列表就跳过那次探测：本地 IPv6 bind 测试照旧、每分钟一次的戳照消耗、返回 `None`（唯一调用方 `test_ipv6_sync` 本来就把 `None` 当「这次没探」）。

## 8. 自查

```
<app> --stealth status        # build=true active=true authorized=true approve-mode=password ...
<app> --get-id                # 连接用的 ID
<app> --stealth guard status  # guard-enabled=true interval=20s slots=[1:true, 2:true] server-running=true
tasklist | findstr /i <app>   # 只应看到 <app>Service / <app>.exe --server / <app>.exe --cm / <app>.exe --stealth guard
dir "%APPDATA%\<app>\log\guard-*.lock"   # 看门狗心跳（内容=pid，20s 刷一次）
```

`<app>` = 构建身份（§2.1，本机试值 `DeskRelay`）；上游身份下就是 `rustdesk` / `%APPDATA%\RustDesk`。
期望：服务 + `--server` + 无头 `--cm` + 两个看门狗，没有任何窗口、托盘、任务栏项；Startup 文件夹里没有 `<app> Tray.lnk`。杀掉 `--server` 或任一看门狗 ⇒ 另一侧 20s 内补回；`--stealth guard off` ⇒ 20s 内全部自退。

绿色单文件（没有服务、进程名跟着载荷 exe 改名、配置在 `%APPDATA%\<app>`）：

```
stealth-<变体>-portable-windows-x86_64.exe --stealth status   # build=true active=true authorized=true approve-mode=password ...
stealth-<变体>-portable-windows-x86_64.exe --get-id
tasklist | findstr /i stealth-                                # 只应看到 stealth-<变体>.exe --server 与 stealth-<变体>.exe --cm
dir "%LOCALAPPDATA%\stealth-<变体>"                           # 首启动解压出来的载荷
```

期望：只有 `--server` + 无头 `--cm` 两类进程（没有 `<app>Service`），同样没有窗口/托盘/任务栏项。绿色版不会开机自启 ⇒ 按 §6.4 那条 `schtasks /SC ONLOGON` 建登录任务。整套回环检查（含密码连接、direct access）跑 `stealth\test-green-direct.ps1`。

## 9. 本补丁的验证状态（诚实记录）

- 已做：
  - 所有改动的 `.rs` 通过 `rustfmt --edition 2021 --config skip_children=true` 解析；其中 `src/stealth.rs` 本身 `--check` 干净，其余文件的 rustfmt 差异都在未改动的旧代码里（不做无关格式化）。
  - 逐个核对用到的上游符号（本仓库 v1.5.5 实际签名）：`ipc::{get_options,set_options,set_option,set_permanent_password,get_id}`（前两个是 `#[tokio::main]` 同步包装，不能在 async 里调）、`Config::{get_option,set_option,has_permanent_password}`、`base::config::keys::OPTION_*`（注意 key 常量在 `libs/base/src/config/keys.rs`，命名是 `OPTION_*`；`allow-hide-cm`/`stop-service` 在主 crate 里是字面量）、`platform::{is_installed,is_root,install_service`(→bool)`,`is_self_service_running`(仅 windows)`、`common::{check_process,run_me}`、`ui_cm_interface::{start_ipc,ConnectionManager{ui_handler},InvokeUiCM}`（8 个方法全部实现）、`ipc::start_pa`、`InvokeUiCM` 的 `Clone+Send`；Dart `bind.mainGetBuildinOption`、Kotlin `FFI.getBuildinOption`、`CLI --option/--password/--set-id/--get-id/--silent-install` 用法也核对过。
  - `stealth_active()`/`switch_on()` 等 6 个单测（`src/stealth.rs::tests`，本机 `cargo test --lib --release --features flutter,stealth stealth` = `6 passed; 0 failed`）；4 个 `.ps1` 用 PowerShell AST 解析器过、2 个 `.sh` 过 `bash -n`。
  - 补丁本身：在基线 commit（master `3f009d1`）的干净 worktree 上 `git apply --binary --check` 与 `git am` 都通过。
- 未做：本机没有 vcpkg / cmake / nasm / perl / flutter SDK（`openssl` 用 `vendored`，需要 perl+nasm），**没有跑过完整 `cargo build`/`cargo test --lib`/`flutter build`**。请在有工具链的机器上跑：
  `cargo build --release --lib --features flutter,stealth`（Windows 另加 `hwcodec`）、`cargo test --lib --features flutter,stealth`、`flutter build windows/apk`，按报错微调。
  也可以直接跑 §6.1 的工作流（两个分支各一份），首跑就是真机全平台编译；首跑最容易出问题的环节是 vcpkg 依赖编译与 flutter SDK 版本，不在本补丁的改动范围内。

2026-12-10 更新（上面那条「未做」已经补掉）：

- **CI 全绿**：`stealth`（run 48500307033）与 `stealth-hard`（run 48500323351）两条 run `completed/success`，非 skipped 的 job（bridge ×2 + windows + linux + macos×2 + android×3）全部 `success`，ios 在 `targets=all` 下 skipped。产物复核：`stealth-hard-1.5.5-windows-x86_64.zip`（15 顶层文件 / 91 文件 / 75.6 MB）里 `hostcore.exe --stealth status` = `build=true active=true authorized=false`，`data/flutter_assets/assets/icon.svg` 85 B、`scam.png` 133 B（已空白）。
- **本机 Windows 编译跑通**（§6.3）：`cargo build --locked --features flutter,stealth --lib --release` + `flutter build windows --release` ⇒ `build\out\stealth-soft-release-windows-x86_64`（15 / 91 / 73.9 MB，与 CI 包逐项对齐，差的 1.7 MB 是没编 `hwcodec`/`vram`），包内 `--stealth status` 输出 `build=true active=true authorized=false`、`id=217581503`、服务器未预置。
- **仍未做**：iOS 腿（两次都在 macOS runner 队列被取消，见坑 22，`runs-on` 已改 `macos-latest` 待跑）、「**装服务** + `--stealth authorize` ⇒ 重启后免登录就能被连」的真机行为（本机不装服务，见 §7 前置条件；绿色版那条已验证，见上一条）。

- **CI 已复绿（含单文件产物）**：`stealth`（run 48554353752，sha `f043c5d`）与 `stealth-hard`（run 48552519150，sha `97ea88c`）都是 `completed/success`，非 skipped 的 job（bridge ×2 + windows）全 `success`，windows 腿 28 步全绿（含 `Pack single-file portable` / `Smoke test the single file` / `Upload single file`）。产物：zip `stealth-<变体>-windows-x86_64`（33.5 MB 级）+ 单文件 `stealth-<变体>-portable-windows-x86_64`（soft 24 585 774 B artifact / 解出 exe `24 964 608 B`，hard 23 869 181 B / `24 248 832 B`）——比本机包大 1 MB 是因为 CI 编了 `--hwcodec --vram`。
- **CI 的单文件也复核过**：下载 soft 那个跑 `--stealth status` ⇒ `build=true active=true authorized=true approve-mode=password verification-method=use-permanent-password allow-hide-cm=Y`；解出来的 `librustdesk.dll` 41 677 312 B 里有 `portable build, no boot service` 这条新 `authorize` 的文案，也有 `hwcodec`。

2026-12-10 晚更新（Windows 绿色单文件，见 §6.4）：

- **工作流已加单文件产物**：windows 腿在原来的 zip `Pack`/`Upload` 之后多了 4 步 —— 装 `brotli` → 把载荷主 exe 改名成 `stealth-<variant>.exe` 后跑 `libs/portable/generate.py`（brotli-11 压成 `data.bin` 烘进 packer）→ `Smoke test the single file`（轮询孙进程写的 `--stealth status`）→ `Upload single file`。YAML 用 `python -c "yaml.safe_load(...)"` 解析过，步骤顺序确认（zip 先出，`rustdesk.exe` 名字保留在 zip 里）。
- **本机两个变体的单文件都实测过**（release / 精简档 `flutter,stealth`）：soft `23 961 088 B` → 修 `authorize` 后重编重打 `23 960 576 B`、hard `23 236 608 B` → 重编重打 `23 232 512 B`；`--stealth status` / `--get-id` / `--server` 都跑通，被控端进程分别是 `%LOCALAPPDATA%\stealth-soft\stealth-soft.exe`、`%LOCALAPPDATA%\stealth-hard\stealth-hard.exe`，`taskkill` 后无残留。hard 是在 worktree `E:\work\rustdesk-hard`（`git worktree add` + **`git submodule update --init --recursive`**（`libs/hbb_common` 是子模块，新 worktree 不 init 就报 `failed to read libs/hostbase/Cargo.toml`）+ 从 soft 树拷 gitignored 的 bridge 生成文件）编的：cargo 6m54s（改动后重编 5m13s）、`dylib_virtual_display` 1m04s、`flutter build windows --release` 133s。
- **修掉一个真 bug：绿色版 `authorize` 之前是空操作**。现象是「`--stealth authorize --password 123456` 跑完看不到后台进程」——旧 `authorize()` 一进来就 `if !is_installed() { return "Install first" }`，所以配置没写、进程没起。现在未安装态走便携分支（写密码 + 锁 option + 起 `--server`，见 §6.4）。soft 重编（cargo 4m20s）+ 重打单文件 ⇒ `23 960 576 B`。
- **绿色版「能被连接」已验证**（`stealth\test-green-direct.ps1`，同机回环 + direct access，soft↔hard 两个方向各跑一遍，都 exit 0）：`authorize` 后 `--server` 在跑（日志注册到 `rs-ny.rustdesk.com`，`Latency 202~228 ms`）、`Direct server listening on: Some(Ok([::]:21118))`，另一端 `--stealth allow-client` 后 `--connect 127.0.0.1:21118 --password 123456` ⇒ `direct access from [::ffff:127.0.0.1]:56649` + 无头 CM `Got new connection` + `new video service: monitor0` + `new encoder: AOM(...)`。黑屏（`Failed to copy screen to Windows buffer`）是测试所在窗口站没有可复制的桌面，见坑 9。
- **CI 三处踩坑已加固**（两个 `targets=windows` dispatch 各挂一处，另一次挂在加固本身引入的坑上）：① hard 腿 step `Patch flutter` 报 `which: no flutter` + `No such file or directory`，而上面 `Install flutter` 显示 success —— flutter-action 下载截断后自己解压失败（`mv: cannot stat 'D:\a\_temp/_unzip_temp/flutter': No such file or directory`）却不报红，SDK 根本没装 ⇒ 加 `Ensure the runner can unzip the SDK archive`、`Probe the flutter SDK after installing it`（让 retry 也能被触发）、`Check the flutter SDK is really installed`（`flutter --version`，失败点回到出事的地方）。② 新加的 `unzip -v | head -1` 在 `bash -e -o pipefail` 下被 SIGPIPE 打死（`exit 141`）⇒ `| head -1 || true`。③ soft 腿 `Smoke test the single file` 报 `'.' is not recognized...` —— `cmd /c "..."` 的引号规则（坑 4）⇒ 改 `Start-Process -RedirectStandardOutput`。单文件本身在 CI 里已出包成功（soft 腿产物 23.8 MB）。
- **单测本机跑过**：`cargo test --lib --release --features flutter,stealth stealth` ⇒ `test result: ok. 6 passed; 0 failed`（release 档复用构建缓存，编 test 二进制 12m13s）。这一步顺带查出测试模块自己编译不过：`src/stealth.rs::tests` 用了桌面侧的 `ipc()` 却没 import（`error[E0425]` 两处）——之前从没跑过 `cargo test --lib`，所以这个错误一直藏着，现已修掉。

2026-12-11 更新（本机 Android + macOS 交叉，见 §6.5 / §6.6）：

- **本机 Android 编译跑通**（soft / arm64-v8a / debug 签名 / `flutter,hwcodec,stealth`，`stealth\build-android.ps1`）：rust 腿 9m16s ⇒ `librustdesk.so` 38 676 696 B（+ `libc++_shared.so`）→ jniLibs；apk 腿 ⇒ `build\out\stealth-soft-android-arm64-v8a.apk` **30 665 114 B**、sha256 `C850AD8C7E7AD2EB1C42D542254CF840258CCB16CF8B641C7CB0D3A5B37DA2A0`；`aapt dump badging` 复核 `com.carriez.flutter_hbb` / `1.5.5(2073)` / minSdk 22 / targetSdk 36 / `native-code: arm64-v8a`，四个 `.so` 都在包里。**CI 的 android 腿没有在新 sha 上复跑**（本月 Actions 额度已超：12 257.8 核心分钟 / 免费 2 000），本机跑法与工作流 L906-1065 同序，全部本机偏差写在 §6.5 坑 1-4（vcpkg 代替 vendored openssl/libsodium、x64 COFF 同目录件、`-D__ANDROID_API__=21`、overlay triplet 钉 `CMAKE_ASM_COMPILER`）。
- **macOS 交叉到「链接通过」**（hard 树，rust 1.81 + LLVM 15 + MacOSX13.3.sdk）：`check` 558 crates / 1m49s / exit 0；`build --lib` 链接出 `target/aarch64-apple-darwin/debug/liblibrustdesk.dylib` **134 722 512 B**、magic `CF FA ED FE`（Mach-O 64 位 arm64）。C 库（ffmpeg/openssl）是**桩归档** ⇒ 这只证明 darwin 代码路径（含 hwcodec 的 bindgen 与 C++）和链接可解析，不代表能跑；正式 mac 包仍取 CI 产物。
- **交叉必修的「宿主 cfg 当目标 cfg」已入库**：`build.rs`、`libs/clipboard/build.rs`、`libs/scrap/build.rs` 按 `CARGO_CFG_TARGET_OS` 分派（soft `79b3693` / hard `42cb9f3`，同一 commit）；两个本机脚本入库（`8f532ba` / `416bd2e`）；darwin 链接器与 `/dev/null` 修复入库（`f62af72` / `0863483`）。cargo git 依赖（`machine-uid`、`hwcodec`、`keepawake-rs`）的同类修改只能落在 `~/.cargo/git/checkouts`，**不入库**，副本在 `D:\xcompile\*-build.rs`。
- **仍未做**：iOS 腿（本机无 Xcode，CI 两次被队列取消）、`targets=all` 在新 sha 上复绿（android/mac/linux/ios 腿都未在新 sha 上跑过 CI）、「装服务 + `--stealth authorize` ⇒ 重启后免登录可被连」的真机行为。

2026-12-11 晚更新（身份 / 反杀 / 语言包这一轮，soft `a27ac2d`）：

- **本轮改了什么**：① `libs/hbb_common` vendor 进父仓库（子模块删除）⇒ 中继 / 公钥 / 端口 / docs / ver-type 全部可改；② 身份单一源头 = 编译期 env（§2.1），windows / android / darwin 三个构建脚本统一走 `stealth/identity-env.ps1`，CI 用 workflow inputs；③ 反杀五层（§2.2）：`sc failure` + `qservice`、runner 侧 `ChangeServiceConfig2W`、双看门狗（心跳文件认对方）、Android `AlarmManager` 心跳；④ 语言包只留 `en/cn/tw`（删 51 个文件，二进制里最大的品牌串块），表值里的产品名换成 `%APP%`、帮助链接换成 `%DOCS_*%`；⑤ Android 类包改 `com.hostapp.core`，包名 / 标签 / scheme / `lib<native>.so` 跟着身份走（§3.1）。
- **已验证（本轮）**：`cargo test --locked --release --lib --features flutter,stealth`（身份 env：`DeskRelay` / `com.deskrelay` / `22116` / `DOCS=''`，rust 1.75 + vcpkg 静态）= **292 passed / 1 failed**，唯一失败是 `platform::windows::installer_handoff::directory::tests::protected_directory_enforces_creator_permissions`：非提权终端下 `fs::remove_dir` 拒绝访问，属环境性失败（该文件本轮未改）。上一轮 6 个失败（api 端口 / 2 个 lang / 2 个 rendezvous / 看门狗）全修好。改动 hunk 用 rustfmt 1.7.0（1.75 工具链）自查：`src/stealth.rs`、`src/lang.rs` 的新增部分、`libs/hostbase/build.rs`、`src/core_main.rs` 干净，其余文件的 rustfmt 差异都在未改的旧代码里（不做无关格式化）。5 个 `.ps1` 过 PowerShell AST 解析。
- **未验证（本轮，下次必须补）**：`targets=all` 在这个 sha 上复绿（android / mac / linux / ios 腿都没跑）；Android 全链路（gradle 打印的包名 `com.deskrelay.deskrelay`、`libhostcore.so`、`aapt dump badging`）没编过；Windows 重编 + 单文件打包 + `stealth\test-green-direct.ps1` 回环没跑（注意配置目录已是 `%APPDATA%\DeskRelay`、direct access 端口已是 `22118`）；看门狗实测（杀 `--server` / 杀看门狗 ⇒ 20s 内复活、`--stealth guard status`、`dir "%APPDATA%\DeskRelay\log\guard-*.lock"`）没跑；Defender 复扫与 `stealth\strings-scan.ps1` 前后对比没跑；**hard 分支（`stealth-hard` / `E:\work\rustdesk-hard`）还没同步这一轮改动**（它的 `libs/hbb_common` 仍是子模块 ⇒ vendor 要在 hard 上单独做一遍）。
- **交付补丁要重生成**：vendor 之后基线 worktree 复验必须**不初始化子模块**（同名文件会撞），并且要处理 gitlink 删除（patch 里是 `deleted file mode 160000`）——`git am` 能否直接吃这条待实测，不行就在复验脚本里先 `git rm --cached libs/hbb_common`。

2026-12-12 更新（清特征 / 清关键字 / PE 版本资源 + 看门狗实机，soft 分支）。

- **这轮改了什么**：
  - **PE 版本资源去品牌**（新发现的一块）：文件属性页那六个字段此前没人管 —— 桌面 exe 是 `RustDesk Remote Desktop` / `RustDesk` / `rustdesk.exe` / `Purslane Tech Pte. Ltd.` / 带 Purslane 的版权行，单文件 packer exe 也一样（它的字符串来自 `Cargo.toml` 的 `[package.metadata.winres]`）。现在：桌面腿走新脚本 `stealth/windows-brand.ps1`（`Runner.rc` 六个字段，身份取 `HOSTCORE_STEALTH_APP_NAME`/`_ORG`，`LegalCopyright` 留空，`-Mode restore` = `git checkout`），packer 腿走 `libs/portable/build.rs` 的 `set()` 覆盖。`stealth/strip-assets.sh` 里的 RC sed 删掉 ⇒ 一个文件只让一个写入者碰。CI windows 腿加独立步骤 `Brand the desktop version resource`。
  - 看门狗判「有没有人在听」不再用上游 `check_process()`（Windows 走 `wmic.exe`，本机 wmic 已被拆 ⇒ 恒 false），改成自己扫进程表（`hostbase::sysinfo`：`name()` + `cmd()`）；每拍从**文件**重读开关（`Config::get_option_from_file()` 绕 `CONFIG2` 缓存）；`listener-start.lock` 起锁防堆叠；哨兵值（`none`/`-`）不落配置 + 老构建留下的哨兵会被清掉。
  - `client.rs` 的两条 docs 链接改走 `LINK_DOCS_*`（`SCRAP_X11_REF_URL`、登录屏那条）。
- **已验证（本机，证据都在 `build\logs\`）**：
  - 单测：`cargo test --locked --release --lib --features flutter,stealth stealth` = **13 passed / 0 failed**（`EXIT-TEST=0`，`guard-test-20261212.log`）。新增的几条各守一个坑：`a_listening_process_is_recognised_from_its_command_line`、`two_watchdogs_start_at_most_one_listener_per_beat`、`a_watchdog_notices_a_switch_flipped_while_it_was_running`、`an_option_written_by_another_process_is_readable_from_the_file`、`a_dead_watchdogs_slot_is_free_even_while_its_heartbeat_is_new`。
  - 全链重编 + 打包：`strip-assets` → `cargo build --lib`（身份 env 全开）→ `dylib_virtual_display` → `windows-brand`（6/6 字段改写）→ `flutter build windows` → stage → `smoke --stealth status` → `windows-brand-restore` / `restore-assets`；然后 `generate.py` + 重编 packer ⇒ 单文件 `build\out\stealth-soft-portable-windows-x86_64.exe` **23 393 280 B**（`brand-verify-20261212.log`、`verify2-20261212.log`）。
  - **两个 exe 的 PE 版本资源都对**：`ProductName` / `FileDescription` / `InternalName` = `DeskRelay`、`OriginalFilename` = `DeskRelay.exe`、`CompanyName` = `com.deskrelay`、`LegalCopyright` = 空（单文件 exe 与桌面 `rustdesk.exe` 各自 `VersionInfo` 直接读出来，`verify3-20261212.log` §1）。
  - **关键字复扫**（`build\strings-scan.ps1`）：单文件 exe 里 `RustDesk Remote Desktop` / `Purslane` / `rustdesk.com` / `org.rustdesk` / `rs-ny` / `api.rustdesk.com` / 上游公钥 / `carriez` **全 0**，`rustdesk` 只剩 **1** 处 = payload 条目名 `.\librustdesk.dll`；`librustdesk.dll`（34 MB）里 `rustdesk` 381（crate 路径 / panic 位置 / 导出符号）、`rustdesk.com` 1（就是 `admin.rustdesk.com` 那条）、`Purslane` / `RustDesk Remote Desktop` / `org.rustdesk` 0；桌面 `rustdesk.exe` 里 `org.rustdesk` 1（method channel `org.rustdesk.rustdesk/host`）。
  - **看门狗实机 `RESULT=ALL-PASS`（23/23）**，`build\test-guard.ps1` 对新的单文件跑：`authorize` 后两个看门狗 + 恰好一个 `--server`、`guard status` 认这个 listener 且两个 slot 都活；杀 `--server` ⇒ 被拉回且不堆叠；杀一个看门狗 ⇒ slot 被补回；两个都杀 ⇒ 没有残留看门狗、`guard status` 报 slot 死、listener 不受影响；`guard on` 重新武装；`guard off` ⇒ 在跑的两个看门狗一拍内自退（它自己读开关，不需要重启）；哨兵自愈；`status` 报钉死的 baked 中继、不再有 `baked="none"`、baked key 为空也对（`verify3-20261212.log` §3）。
  - **回环连接** `build\test-green-direct.ps1 -App DeskRelay -PortBase 22116` = `EXIT-DIRECT=0`：`authorize` 起后台 ⇒ `:::22118` 在听 ⇒ hard 单文件 `--connect 127.0.0.1:22118` 连上（服务端 `log\cm\` 有 `Got new connection`）。日志里 `scrap` 的 `DuplicateOutput1 hr=0x80070005` / `Failed to copy screen to Windows buffer` 是这台机器当前会话没有可复制的桌面（DXGI），与本轮改动无关。
- **未验证（下一轮补）**：CI（本月 Actions 额度不够，本轮没跑 ⇒ `targets=all` 新 sha 未复绿）；hard 分支没同步本轮改动（`libs/hbb_common` 仍是 submodule，见 §6.2 第 3 条）；hard 变体的单文件 / 看门狗没重编；iOS、linux、mac、android 腿都没在新 sha 上跑过。
- **交付 patch 已按本轮 head 重生成并复验**：口径见 §6.2（`git apply` 复现不了 vendoring 那条腿，必须 `git am --binary -3`），四枚文件 + `sha256sums.txt` 在 `E:\work\`。

2026-12-12 晚更新 2（本机重编 Windows + Android 并测试，soft；证据 `build\logs\win-android-20261212.log`、`build\logs\android2-20261212.log`、`build\logs\android3-20261212.log`）：

- **Windows 腿（`build\local-windows-build.ps1 -Only all` + `build\local-portable-pack.ps1`）全过**：`EXIT-WIN-BUILD=0`（增量 ⇒ cargo 只花 2 s，`windows-brand` 6/6 字段改写，flutter 增量 13 s）、`EXIT-WIN-PACK=0` ⇒ 单文件 `build\out\stealth-soft-portable-windows-x86_64.exe` **23 392 768 B @11:06:50**（上一轮 23 393 280 B，差 512 B = 本轮版本资源/看门狗改动）。对这个**新**单文件重跑行为测试：`build\test-guard.ps1` = **`RESULT=ALL-PASS`，pass 23 / 23，`EXIT-GUARD=0`**；`build\test-green-direct.ps1 -App DeskRelay -PortBase 22116` = **`EXIT-DIRECT=0`**（`:::22118` 在听、hard 单文件 `--connect` 连上、服务端 `Got new connection`）。两个 exe 的 `VersionInfo` 仍是 `DeskRelay` / `com.deskrelay` / `DeskRelay.exe` / 版权空。
- **Android 腿两个坑（都已入库）**：① `stealth\build-android.ps1` 钉死宿主 MSVC 链接器（Git bash 的 `/usr/bin/link.exe` 抢裸名 ⇒ 几十个 host build script 同时 `linking with 'link.exe' failed: exit code: 1`），见 §6.5 坑 11；② `flutter/android/app/src/main/AndroidManifest.xml` 注释里的 ` -- ` 让 manifest merger 报 `Error parsing ...`（apk 腿只给一行，不好查），见 §6.5 坑 12 —— **这条 CI 的 android 腿也会中**，下次 dispatch `targets=all` 前先确认它在新 sha 上已修。修完：rust 腿 9m11s、apk 腿 1m44s ⇒ `build\out\stealth-soft-android-arm64-v8a.apk` **29 635 977 B**、sha256 `52e19891…359bbf`，包名 / label / `libhostcore.so` / `SCHEDULE_EXACT_ALARM` / 空白品牌图全部复核通过（细节见 §6.5）。
- **android 只到「静态核验」**：本机没有 adb 设备也没有模拟器（`adb devices` 空），没装过、没运行过 ⇒ §5.1 的 android 行为（首启动授权、`AlarmManager` 复活、可访问性服务）仍未实测。
- **hard 变体这轮没重编**：`build\out\stealth-hard-portable-windows-x86_64.exe` 还是 12-10 22:01 的包 ⇒ **不含**本轮的 PE 版本资源中和与看门狗修复（`stealth-hard` 分支也没同步，见 §6.2 第 3 条）。上面 `EXIT-DIRECT=0` 里当客户端用的是这个老 hard 包，被测的服务端是新的 soft 单文件。
- 本机总控脚本坑（`build\` 不入库）：`Run-Stage` 用 `… | Out-File -Append $log` 会独占日志文件，scriptblock 内部再调 `L`（同样 append 同一文件）就报「文件正由另一进程使用」⇒ 表现成 `EXIT-RESTORE-ASSETS=90` 这种假失败。改法：master log 只用一个 `FileShare.ReadWrite` 的 `StreamWriter`，每个 stage 的输出先写各自 temp 再合并（`build\run-android-20261212b.ps1` / `c.ps1` 是这么写的）。另外 `strings-scan` 挑 apk 里的核心 `.so` 不能只排 `libc++_shared`（flutter 自己的 `libapp.so` 会被选中），按 `-NativeLib` 的名字挑。还有一个阴坑：单文件 exe 前面几十行都是解包噪声（`skip .\xxx.dll` / `executing ...`），用 `… | Select-Object -First 3` 会提前收尾 ⇒ **PowerShell 把原生进程中途杀掉**，`--stealth guard off` 这样「只跑一次就改变状态」的命令会没跑完（现象是开关没变）。要么全收（`Set-Content` 到文件），要么先过滤 `^skip |^executing`。

2026-12-12 晚更新 3（中继链重新审计 + 真 hbbs/hbbr 会话实测 + vcpkg 树修复，soft；证据 `build\logs\relay-20261212-163718.log`、`build\logs\relay-session-20261212-172144.log`、`build\logs\relay-baked-20261212-173712.log`、`build\logs\vcpkg-static-repair-20261212.log`）：

- **「连接中继」这条链重新按代码审计了一遍**（结论表在 §1.1）：烘的值在**解析参数之前**就写进配置（`src/core_main.rs:71`，服务 / `--server` / `--cm` / 托盘 / 便携 / CLI 全覆盖，android 走 `src/flutter_ffi.rs:3108/3115`）；端口全从**一个基座**推导（`libs/hostbase/src/config.rs:183`，`check_ws()` 也是按端口算术判定），换基座就整块离开上游的 21114-21119；`Config::get_rendezvous_server()`（`config.rs:1140-1156`）回退链末端就是烘的常量 ⇒ 不会偷偷回落 `*.rustdesk.com`；`@public` 取 `RENDEZVOUS_SERVERS[0]`（`src/client.rs:478-486`）；`/r` 后缀在 `handle_relay_id()`（`src/ui_interface.rs:1680`）里剥掉并置 `force_relay`。
- **三段实测（服务器是上游原版 rustdesk-server 1.1.16，被测对象就是交付用的 soft 单文件）**：① 单身份：注册 / 假 key 被 hbbs 拒（`Handshake failed: invalid public key from rendezvous server`）/ `pin Y` 能把手改的服务器顶回烘的值 / 看门狗 20 s 内复活 `--server` 并重新拨中继；② 两身份 + `/r`：hbbs 两条 `update_pk`（两个 id 两把 pk）、hbbr `got paired` + `Both are raw`、控制端 `Received first video frame`、被控端无头 cm `Got new connection` + `new video service: monitor0` + `encoder: AV1`，GUI 全程没出现；③ **控制端的中继只来自二进制**（第二身份 `RelayPeer`，`--stealth status` 里 `baked==current` 且 `pinned=true`，命令行没写服务器）也成环。细节与日志原文在 §1.1 三小节。
- **顺手查出并记档的五个环境坑 / 上游行为**（都在 §1.1，不改代码只记账）：hbbr 1.1.16 对**回环来源**的 relay 请求走「管理控制台」分支不配对（`if !ws && ip.is_loopback()` ⇒ 两端必须注册到 LAN 地址或走 ws 口）；桌面 id 是 **MAC 推导**（`config.rs:1276-1299`）⇒ 同机多身份同 id，要第二个 id 只能手写明文 `id` 且删掉 `enc_id`（文件必须无 BOM）；**hbbs 自己也用 `%APPDATA%\RustDesk\config`** 并在启动时重写那里的 id（实测：重启 hbbs 后 `RustDesk.toml` 的 sha256 变了、明文 id 变回 MAC 的 `enc_id`，`key_pair` 不动）⇒ 改 id 必须在 hbbs 启动之后；hbbs 的 `db_v2.sqlite3` 会留下**别的 key pair 的旧 pk** ⇒ 客户端 `pk mismatch, fall back to non-secure`（清库后这条消失，握手走验签分支）；`hostbase::get_uuid()` = `machine_uid::get()` ⇒ 同机多身份同一个 uuid，且这个机器级标识会发给中继（已进 §7 残留）。
- **新外发/品牌残留（进 §7，本轮未改）**：STUN 仍是上游默认（`stun.cloudflare.com` / `stun.nextcloud.com` / `stun.antisip.com` ⇒ 每次启动有外发 DNS/UDP，日志里 `Failed to get public IPv6 address: Failed to resolve STUN ipv6 server address`）、IPv6 回退用的 `nip.io`（`socket_client.rs:311`）、api 地址 = rendezvous 端口 −2（`common.rs:1310/1332`，没 api 时每几秒 WARN，连接审计还会重试 3 次拖 ~100 s）、机器级 uuid。
- **本轮唯一入库的代码改动是 `stealth\build-android.ps1` 两处**：① `deps` 步骤写死 `$env:VCPKG_MANIFEST_PRUNE='0'`（vcpkg 没有 `--no-prune` 开关）——因为**从仓库根跑 `vcpkg install --triplet <triplet>` 会进 manifest 模式并 prune 掉别的 triplet 已装的包**，本机就是这么把 `x64-windows-static` 的 22 个端口（opus / aom / ffmpeg / opencv3 / libvpx / alsa …）剪掉的，修复跑 `build\run-vcpkg-static-repair-20261212.ps1` ⇒ `EXIT-VCPKG-REPAIR=0`（无 binary cache 时全程约 20-40 min，ffmpeg 从源码约 15 min）；② gradle 补丁**不幂等**：`$t -notmatch '...'` 里 `$t` 是数组时返回「不匹配的元素」，非空数组恒真 ⇒ 同一份 `systemProp.*` 重试配置被追加了 3 遍，且 `signingConfigs.debug` 打完 apk 不还原 ⇒ 树里长期挂着脏改动（`git status` 有 `flutter/android/app/build.gradle`、`flutter/android/gradle.properties`）。改成按 `-Raw` 判定 + 出 apk 后 `git -C $Tree checkout --` 还原这两个文件（本机已还原干净）。
- **仍未做**：`stealth-hard` 分支没同步本轮改动、hard 变体没重编（下一优先项）；CI 本月额度用尽 ⇒ `targets=all` 没在新 sha 上复绿（`build-android.ps1` 这两处修法对 CI 也有意义）；android 仍是「编出来 + 包内静态核验」，没有真机。


2026-12-12 晚更新 4（`stealth-hard` 整条分支重同步 + 硬版第一次真编译，soft `94aa237` ⇒ hard `8ffa930`；证据 `E:\work\rustdesk-hard\build\logs\hard-20261212.log`、`hard-tests2-20261212.log`、`hard-assets-audit.log`）：

- **两条分支从此同源**。`stealth-hard` 以前 = 旧软版 squash（`b897f08`）+ 一条删除 commit（`afb4076`），所以 12-10 之后软版加的东西（编译期身份与端口基座、`libs/hbb_common` vendored、语言包只留 `en/cn/tw`、android 包名 `com.hostapp.core`、看门狗三处修复、PE 版本资源去品牌、单文件打包腿）在硬版上**一个都没有** —— 它连 `libs/hbb_common` 都还是子模块，等于身份 / 端口改动根本进不去。本轮把硬版重建成「软版 tip `94aa237` + 重放 `afb4076` 那一个 delta」⇒ 新 head `8ffa930`：与软版 tip 的差恰好是那条 delta 的 **108 个路径（M 65 / D 40 / A 3）**，`stealth/README.md`、`.github/workflows/stealth-build.yml`、`src/stealth.rs`、`libs/hbb_common` 四处在两条分支上字节一致。旧 hard head 存本地分支 `hard-pre-resync`（`a9920cd`）。做法与两个坑（`cherry-pick -3` 因 gitlink 报 `invalid path 'libs/hbb_common~3f009d1 (docs…)'`；`build.rs` 那个唯一 3-way 冲突的消解口径）写在 `stealth/README-HARD.md` §9。
- **硬版在本机第一次真编译 / 打包 / 行为测试**（此前只有静态自查）：`cargo build --locked --features flutter,stealth --lib` **4 m 26 s 成功**，只有 warning ⇒ `Cargo.lock` 与删掉的 18 个 crate 对得上（`--locked` 没报漂移）；bundle `build\out\stealth-hard-release-windows-x86_64` 68.6 MB（`librustdesk.dll` 32 012 288 B）；单文件 `build\out\stealth-hard-portable-windows-x86_64.exe` **22 557 696 B**、sha256 `2A497BFA482FAC7A1ACCE4F4D2507C45F37A451C88A313C7D48518C291DD2FC9`（比 12-10 的硬版包小 674 816 B）；`build\test-guard.ps1` **23/23**；两个 exe 的 `VersionInfo` = `DeskRelay` / `com.deskrelay` / `DeskRelay.exe` / 版权空；与第二身份 `RelayPeer` 控制端的 direct 回环 `EXIT-DIRECT=0`（被控端 `Direct server listening :::22118` → `Got new connection` → 起 `--cm` → `new video service: monitor0` → `new encoder: AOM(2560x1600)`；当时会话锁屏 ⇒ 没有首帧，见 §6.7 第 2 条）。
- **硬版资源审计**（`E:\work\rustdesk-hard\build\hard-assets-audit.ps1`）：软版 build-time strip 清单里的每个路径在硬版树里已是空白占位（766 B ico / 133 B png / 68 B png），`res/mac-tray-*.png`、`res/logo.svg`、`res/design.svg`、`res/rustdesk-banner.svg` 已物理删除；唯一 >4096 B 的是 iOS 营销图标 `Icon-App-1024x1024@1x.png`（6022 B），那是 §3 里**有意**填的不透明黑（App Store 不接受带 alpha 的 app 图标）⇒ 假阳性。
- **`stealth/build-hard-windows.ps1` 与软版对齐**：参数改成 `-App/-Org/-PortBase/-Docs` 并走 `stealth/identity-env.ps1`（原来是手写 `-ProductName` + regex 改 `Runner.rc`），版本资源与软版 / CI 同一个入口 `stealth/strip-assets.ps1 -NeutralizeVersionInfo` ⇒ 两个变体共用一份身份 env，`Runner.rc` 只有一个写入者。
- **本机已回到出厂形态**（`build\logs\restore-shipped-20261212.log`）：`stealth-hard` / `stealth-soft` / `rustdesk` 进程全停；配置回到 `custom-rendezvous-server='relay.example.com'` + `stealth-pin-server='Y'` + `stealth-guard='Y'`，中继实测残留的真 `key` 已从 `[options]` 删掉；跑的是交付用的 soft 单文件：两个看门狗 + 恰好一个 `--server`，日志只重试不解析的烘入主机 ⇒ 无外发。
- **仍未做**：CI 本月额度用尽 ⇒ `targets=all` 在两条分支的新 head 上都没复绿（hard 腿那条 `cargo check --locked --bins --features stealth` smoke 也没跑过）；hard 的 android / macos / linux 腿没重编；android 仍只有「编出来 + 包内静态核验」。
- **四枚交付 patch 已按新 head 重出并在基线 worktree 复验**（`build\gen-patches.ps1`，口径见 §6.2）：`git am --binary -3` 依次打完 0001 / 0002 ⇒ `tree == soft` / `tree == hard` 都 `True`，末尾 `PATCHES OK`。**0002 从 6 299 538 B 缩到 1 958 130 B 是预期结果**：硬版分支以前是「旧软版 squash + 删除」，patch 里除了删除还夹着一堆把软版新改动 revert 回去的噪声；现在它只剩那条删除 delta（108 个路径）。四枚的当前大小 / sha256 与两条 tree 的哈希写在交付说明 `E:\work\DELIVERY-<日期>.md`（数字不入仓库，否则每次改文档都会让它自己过期；机器读的清单是 `E:\work\sha256sums.txt`）。

2026-12-13 改名轮（三层改名 + 产物层 scrub）之后重出全部产物，soft / hard 两腿、windows 三个产物形态 + android apk 在 `build\av-gate.ps1 -Strict` 下**逐 pattern 0 命中**，本机引擎 `VERDICT: CLEAN`。证据：`build\logs\av-windows-20261212.log`、`build\logs\av-soft-repack-20261213.log`（soft 单文件重 pack）、`build\logs\av-rescan-20261212.log`、`build\logs\av-android-20261213b.log`、`E:\work\rustdesk-hard\build\logs\av-hard-windows-20261212.log`

- **soft（分支 `stealth`）三个形态**：bundle `build\out\stealth-soft-release-windows-x86_64`（91 文件 / 74 171 768 B）、payload `build\out\portable-src`（91 / 74 171 768 B）、单文件 `build\out\stealth-soft-portable-windows-x86_64.exe`（23 413 248 B，sha256 `b6f60f6bfb6093f9…`）⇒ 各 `TOTAL banned hits: 0` + `GATE: PASS`，且 `hostcore` / `HOSTCORE_` / `hostbase` / `hostcore_app` 在 bundle 与 payload 里 `present=True`（单文件外层只要求 `hostcore`，见 §7）。
- **hard（分支 `stealth-hard`）三个形态**：bundle 91 / 71 894 904 B、payload 91 / 71 894 904 B、单文件 `stealth-hard-portable-windows-x86_64.exe`（22 574 080 B = 21.5 MB，sha256 `6a7742415294b920…`）⇒ 同样三形态各 0 命中 + `GATE: PASS` + token `present=True`。hard 的 cargo 直编 dll：`target\release\hostcore.dll` 31 836 160 B（冷编 6 m 54 s，增量 1.15 s）。
- **产物层 scrub 的实测数**（两腿一致）：`stealth\av-scrub.py --apply --check` 改 **4 文件 / 7 处** —— `desktop_multi_window_plugin.dll` 的 `rustdesk:` 日志前缀、`flutter_custom_cursor_plugin.dll` 里上游插件作者的家目录（`C:\Users\kingtous\…`）、`flutter_gpu_texture_renderer_plugin.dll` 与 `data\app.so` 里的编译机 checkout 路径（`E:\work\rustdesk`→`/b\work\rustdesk`）、`app.so` 里的 `21118` 占位；每改一处都 `left: none`。对照：改名前 dll 里 381 处 `rustdesk` ⇒ 改名后 0；bundle 8 命中 ⇒ 补 `IddController.c` 长句规则 + scrub 之后 0。
- **scrub 过还跑得动**（等长重写没改坏 PE / dart AOT / packer）：两腿单文件 `--stealth status` 都输出 `stealth: build=true active=true authorized=true allow-ui=false allow-client=false` + `approve-mode=password verification-method=use-permanent-password allow-hide-cm=Y id=217581503` + `server: pinned=true baked="relay.example.com"`（解包目录 `%LOCALAPPDATA%\stealth-soft\`、`%LOCALAPPDATA%\stealth-hard\`）。
- **本机引擎**：`build\av-scan.ps1`（逐目标一次 `MpCmdRun -Scan -ScanType 3 -File <单个目标> -DisableRemediation`）三目标各 `exit=0 clean` ⇒ `VERDICT: CLEAN`（raw：`build\logs\av-scan-stealth-soft-repack-20261213-004819.raw`，签名 1.465.53.0）。
- **本轮踩到的四个「看着绿其实没测到东西」的坑，都修在可复现的地方**：
  1. **gitignored 的 dart 桥既不跟随改名也不跟随分支切换**：`flutter/lib/generated_bridge.dart` 是生成物（上游在 CI 生成，见 `bridge.yml`）⇒ 库里名改成 `hostcore` 后它还是旧类 ⇒ hard 腿 22 s 死在 ~190 行 `error G5FE39F1E: Type 'HostcoreImpl' not found`（前一轮 cargo 白编 6 min）。⇒ 新 `stealth/bridge-hygiene.ps1`：按编译期身份（`HOSTCORE_STEALTH_NATIVE_LIB` → `HostcoreImpl`）断言桥文件，必要时 `-From <另一棵树>` 拷一份；`stealth/build-windows.ps1`、`stealth/build-android.ps1`、`build\local-windows-build.ps1`（`-BridgeFrom`）都在 `flutter pub get` 前调（已入库 `157f354`）。
  2. **`av-scrub --check` 在第二棵树崩**（pattern 表在**不入库**的 `build/av-gate.ps1` 里）⇒ 崩在改写之后 ⇒ bundle 只 scrub 了一半、pack 照跑、闸报 7 命中，看着像 scrub 没用。现在 `find_gate()` 三级查找（本树 → 兄弟树 → 本脚本所在仓库），找不到就警告并跳过 `--check`，绝不打断改写（`5259bf4`）。
  3. **失败的腿不清 `build\out`**：闸和引擎都在扫**上一轮的旧包**（12-10 的旧包被报过 3640 命中，也被报过 `VERDICT: CLEAN`）⇒ runner 开跑先删三形态产物；`-Expect` 那道「必须出现」的闸正好拦住「0 命中但其实没内容」这种假绿（空 payload 会 0 命中而 token `present=False` ⇒ `GATE: FAIL (missing: ...)`）。
  4. **packer 自己是独立的 cargo 编**（`generate.py` 触发 `libs/portable`），所以它要**自己**拿到同一套编译期口径：缺 `--remap-path-prefix` ⇒ 单文件外层多 32 处 `C:\Users\hiim\.cargo\registry\src\index.crates.io-…\brotli-3.4.0\...`；缺身份 env ⇒ `libs/portable/build.rs` 回落 `"RustDesk"`，把 `RustDesk-verified-`、`RuntimeBroker_RustDesk.exe` 烘进单文件 exe（实测 3 命中，而同一次 build 的 bundle / payload 干净）。⇒ `build\local-portable-pack.ps1` 现在自己 dot-source `stealth\build-flags.ps1` + `stealth\identity-env.ps1`（调用方已设身份就继承）；CI 的 portable 步骤如果单开 job 同理，换 job 就要重注入。
- 两个 harness 坑（`build\` 不入库，但值得记）：重步骤（pack）塞进 `& $body *>&1 | Out-File` 的 in-process stage 会**挂死**（`data.bin` 与 packer 都已产出、runner 22 个线程全 `Wait`、产物不落地；同一条命令 cmd 级重定向 2 m 30 s 跑完）⇒ 改 `Run-Child`；`$LASTEXITCODE` 会留着**上一个** stage 的原生退出码（通过的 smoke 报 `EXIT-SMOKE-SINGLE-EXE=1`）⇒ `Run-Stage` 先清 0。另外 payload 目录拷贝会**静默丢文件**（上一 stage 的 smoke 进程还占着 bundle 里的 exe / dll，`Copy-Item -Recurse` 中途放弃）⇒ pack 脚本比对源目录 files/bytes、最多重试 5 次、失败就报「谁还占着」，runner 也在 pack 前等这些进程退出。
- **提交链（都还没 push：`origin/stealth` 仍 `afc73b0`、`origin/stealth-hard` 仍 `2bcace4`）**：soft `8ca4035`（三层改名）→ `45c62a8`（CMake 缓存卫生 + census 进 PROTECTED）→ `3264d35`（`stealth/av-scrub.py` + `IddController.c` 长句规则 + rules-check 到 29 例 + scrub 自查）→ `157f354`（`stealth/bridge-hygiene.ps1`）→ `5259bf4`（gate 表定位 + rules-check 不做空洞比较）。hard 侧 `01e51a9` / `5d05c1f` → `909daca` → `d2d939b` → `de5bc44` → `4ed6509`（每轮 merge soft head，冲突口径见 §2.3）。两树 `stealth/README.md` 逐字一致。
- **android 腿（本轮跑绿，证据 `build\logs\av-android-20261213b.log`）**：改名前的对照 = 12-12 21:02 那只 apk，闸报 **1782 命中**（`build-path-ws` 1405 = dart AOT 里的 `file:///E:/work/rustdesk/...` 源 URI 与 `.cargo` 路径、`brand-hbb` 308 = `package:flutter_hbb/…` 这类 dart 包名与 `hbb.` 前缀、`brand-rustdesk` 52 = `.rustdesk-import-*` / `rustdesk://config` 这类 dart 串、`upstream-relay` 12、`ipc-channel` 2、`proto-hbb` 1、`build-path-user` 1、`brand-in-file` 1；见 `build\logs\av-android-20261212.log` 的 pattern 行）。本轮 ⇒ `build\out\stealth-soft-android-arm64-v8a.apk`（**30 802 116 B**、sha256 `ca0ba768d2303723…`，486 条目）**逐 pattern 0 命中** + `hostcore` / `HOSTCORE_` / `libhostcore` / `hostbase` / `hostcore_app` 全 `present=True`，jniLibs 那两条 `.so`（`libhostcore.so` 33 430 584 B + `libc++_shared.so`）也 0 命中，`build\av-scan.ps1` ⇒ `VERDICT: CLEAN`。产物层要清的**两处**（都是源码改不到的）：① `libhostcore.so` 里 `cc` crate 烘进 DWARF 的 `\.cargo\git\checkouts\kcp-sys-…\kcp\ikcp.c`（`--remap-path-prefix` 只管 rust 侧）⇒ `av-scrub` 新增 `DOTDIRS` 规则（`.cargo\`→`/cargo\`），jniLibs 落地后跑一次 ⇒ 1 文件 / 3 处；② apk 里 flutter 自己编的 `lib/arm64-v8a/libapp.so`（dart AOT，**不在 jniLibs**）剩 `file:///E:/work/rustdesk/flutter/.dart_tool/...` 源 URI + `21118` 占位 ⇒ `av-scrub` 新增 `--zip`（按条目等长改写、只动 CRC），然后 `zipalign -p -f 4` + `apksigner sign` 重签（apk 条目有 CRC、整档被签名覆盖 ⇒ 打包后只能改写 + 重签，没法像桌面那样直接改文件）。代价：整档重压 +1.17 MB（29 635 977 → 30 802 116）。
- **android 的两个坑（都修在可复现处）**：① 改名规则漏了 kotlin 的悬空 import（`InputService.kt:37 import hbb.KeyEventConverter`；proto 包 `hbb`→`wire` 只改了 `package hbb;` 与 `hbb.MessageOuterClass`）⇒ `:app:compileReleaseKotlin` 报 `Unresolved reference 'hbb'` / `'KeyEventConverter'`，整腿挂在 gradle 1 m 53 s（前面 cargo 腿白编）。`stealth/av-rename.py` 规则改成通用的 `\bhbb\.([A-Za-z])` → `wire.\1`。② jniLibs 的 `.so` 改名后闸仍报 1 处 `build-path-ws`（就是上面 ① 那条），并且 `-Expect libhostcore` 对 **目录**是假失败（文件名不在内容里 ⇒ 改 runner 单独断言 `libhostcore.so` 存在，`-Expect` 只查内容）。`stealth/av-rules-check.py` 也扩了三段自查：av-strings 29 例 + `av-scrub` 规则长度/闸回扫（8 个样本，新增两条 android 形态）+ **`--zip` 往返**（条目改写后仍可解压、长度不变、无规则命中的条目不动、二次跑 no-op）+ **av-rename 4 例**（含那条 kotlin import）⇒ `cases = 29, failures = 0`、`av-scrub.py 182 pairs, 8 samples clean`、`--zip ok`、4 rename ok、`exit=0`。
- **CI 侧同轮接上产物层 scrub（只做了静态校验，没跑）**：见 §6.1 点 23。四处插入（windows 在 `Pack` 前、android 在 jniLibs 落地后与 `Build apk` 后 + 重签、linux 拆出 `--package` 重打 deb、macos 在 `Create unsigned dmg` 前），并修了两处会「编出来但带禁用串」的坑：linux 冒烟步的旧 exe 名（`bundle/rustdesk` ⇒ 改名后是 `bundle/hostcore`），以及 `flutter/linux/CMakeLists.txt` 的 `APPLICATION_ID` 兜底 `com.carriez.rustdesk`（CMake 里**空 env 也算 `DEFINED`**，所以 workflow 导出的空串本来会走 `set(APPLICATION_ID "")`；现在改成 `_APP_ID` → `_ORG` → `com.desklab.hostcore`，三种情况都不会把 `com.carriez` 烘进 runner exe 的 rodata）。新增 input `stealth-app-id`（默认 `com.deskrelay.deskrelay`）+ workflow 级 env `HOSTCORE_STEALTH_APP_ID`。自查：`python -c "import yaml; yaml.safe_load(...)"` 通过（六个 job、步骤数 windows 31 / linux 28 / macos 23 / android 31），`stealth/av-rules-check.py` `exit=0`，`av-rename.py`/`av-strings.py` `--dry-run` 仍 0 files。**本月 Actions 额度用尽 ⇒ 这五处插入没有在 runner 上跑过**，下轮配额恢复后先单平台 dispatch（建议 linux，因为它同时验 `--package` 重打 deb 与 exe 改名两处）。
- **仍未做**：CI `targets=all`（本月 Actions 额度用尽）、行为测试重跑（`build\test-green-direct.ps1` 的 peer 树还是改名前的 `rustdesk.exe` / `librustdesk.dll`，要先按改名重编 peer 树）、**android 真机首启 + `AlarmManager` 复活**（这台机器没有 adb 设备/模拟器，apk 只做到「编出来 + 条目级静态核验 + `apksigner verify`」）、android 真 keystore（现在条目改写后由 `apksigner` 用 debug key 重签，`-Keystore/-KsAlias/-KsPass` 已开参数）、hard 变体的 android 腿（kotlin 修复 merge 过去后要在 `E:\work\rustdesk-hard` 再跑一遍）、macOS `com.carriez` 模板 token、hwcodec 的 `RUSTDESK_HWCODEC_*` env 名（`stealth\av-gitdeps-census.py` 的清单）。

2026-12-13 深夜更新（空 STUN 崩溃修复 + 看门狗复绿 + 闸口径补两条；证据 `build\logs\av-soft-20261213.log`（最后一跑 04:38，产物以这一跑为准）、`build\logs\av-gates-20261213.log`（04:50 重跑）、`build\logs\guard-test-20261213d.log`、`build\logs\peer-build-20261213.log`、`build\logs\green-direct-20261213.log`、`build\logs\guard-test-20261213.log`、`build\logs\av-gates-20261213.log`、`build\logs\vcpkg-static-repair-20261213.log`）：

- **修掉一个自己挖的运行期崩溃**（§7 点 14）：`-IceServers ''` ⇒ `test_ipv6()` 把空 `Vec` 交给 `select_ok` ⇒ panic + `panic='abort'` ⇒ 进程直接没了。对照证据：修复前那轮看门狗行为测试 **18 通过 / 5 失败**，失败的五条全是「`--server` 在两拍之间自己死了」（监听被救活 / 无看门狗时监听还活着 / `guard on` 后 `status` 无输出），日志里 `iterator provided to select_ok was empty` 出现两处（`--stealth authorize`、`--stealth guard on` 各一次）。修复 = `3a7e47a`（soft）→ `7ede12e`（hard merge），之后同一套测试 **23/23**、日志里再无 `select_ok`/`panicked`。
- **soft windows 三形态在新 head 上重编重打**（`build\run-av-soft-20261213.ps1`，`av-soft-20261213.log`；**04:38 最后一跑 = 交付形态**，因为 peer 身份那跑把 stage 目录覆盖过，见下面的坑）：`cargo build --lib` 4 m 44 s → virtual-display 库 45.76 s → `flutter build windows` 出 `hostcore.exe` → `av-scrub` 4 文件 / 7 处 → pack 2 m 49 s ⇒ bundle 91 文件 / **74 116 984 B**、payload 91 / 74 116 984 B、单文件 `stealth-soft-portable-windows-x86_64.exe` **23 395 840 B**（sha256 `72751700000b2cf466c6cb528c3be260ee377de4b0bed63cdf0c4268d81edb07`）。早一跑（02:15，同一 head、同一身份）的 bundle 是 74 172 280 B、单文件 23 414 784 B（sha `3a8db7d0…`）—— **同样的源码重编产物字节数会变**（注册/元数据不确定定），所以报告里只能写最后一跑的数字和 sha。这一跑的冒烟 `--stealth status` 正常、无 abort；`build\av-scan.ps1`（单文件 + bundle）⇒ `VERDICT: CLEAN`。
- **闸自己补了三条**（`build\av-gate.ps1`，还是不入库；口径见 §7 点 12）：① `-PayloadBin` 按 blob 头尾定位并只跳过那一段（本轮实测 offset 393 634 / 22 545 728 B（04:50 那跑；02:15 那跑是 22 564 539 B —— blob 大小随 bundle 变，所以闸是**按 blob 自己的头尾去定位**而不是写死偏移）；跳过前那 1 处 `hBb_` 假命中就是它逼出来的）；② **产物名字也扫**（目录内相对路径 + 档案条目名，根路径不算）；③ `-Expect` 扫整档、banned 普查跳过 blob，两者口径分开写。四形态重跑（`build\run-gates-20261213.ps1`）⇒ bundle / payload / 单文件 / 上一轮 apk 各自 `TOTAL banned hits: 0` + `GATE: PASS` + token 全 `present=True`。另外记一条 harness 坑：runner 里调闸**必须 hashtable splat**，数组 splat 会把 `Expect` 列表的尾巴当位置参数（实测 `-Samples` 收到路径 ⇒ 参数绑定异常、闸什么都没扫却 `exit 0`，看着像全绿）。
- **vcpkg prune 第三次复发**（§6.3 点 14）：android 腿 prune 掉 `x64-windows-static` ⇒ soft 重编死在 `libs/scrap/build.rs:161`；这次热缓存修复只花 **8 s**（不是 20-40 min）。
- `stealth/av-rules-check.py` 在闸改完之后仍然 `exit=0`（`cases = 29, failures = 0`、`av-scrub.py 182 pairs, 8 samples clean`、`--zip ok`、4 rename ok）⇒ 它对闸 pattern 表的解析没被新参数打断。
- **看门狗行为测试也在改名后的 hard 单文件上跑过**：`build\test-guard.ps1 -ExE E:\work\rustdesk-hard\build\out\stealth-hard-portable-windows-x86_64.exe -ProcName stealth-hard` ⇒ **23 通过 / 0 失败**（`build\logs\guard-test-hard-20261213.log`）。软硬两个变体的日志里都没再出现 `select_ok`/`panicked`。
- **四形态闸在最后一跑的产物上重跑**（`build\run-gates-20261213.ps1` → `build\logs\av-gates-20261213.log` 04:50）：bundle 182 blobs、payload 182 blobs、单文件 3 blobs（`-PayloadBin` 跳过 blob）、apk 972 blobs（486 内容 + 486 名字）⇒ **四样都 `TOTAL banned hits: 0` + `GATE: PASS`**，`-Expect` 的改名 token 全 `present=True`。apk 仍是 30 802 116 B / sha `f4d1facc…`（这一轮没重编 android）。
- **看门狗行为测试在**最后一跑的 soft 单文件（sha `72751700…`）**上重跑**：`build\test-guard.ps1`（默认参数就是这个产物）⇒ **23 通过 / 0 失败**、`RESULT=ALL-PASS`（`build\logs\guard-test-20261213d.log`）。**前一跑（04:54，`guard-test-20261213c.log`）是 3 FAIL**，原因不在产物而在测试自己的起点：之前绿色版那跑收尾我手跑过 `--stealth guard off`，配置里留下 `stealth-guard = 'N'`，而这是**显式 opt-out**（`src/stealth.rs:565`：默认受监视，只有显式值才能关）⇒ `authorize` 不会重新装看门狗 ⇒ 步骤 2-4 全郠了（`guard-enabled=false`、监听死了没人救）。修正 = `build\test-guard.ps1` 的 clean-slate 现在连 `stealth-guard` 一起清掉（回到出厂默认）⇒ 重跑即绿。**这一条也是产品语义**：用户显式关掉监视后，再次 `authorize` 也不会把它打开。
- **hard 三形态在修复后的 head（`7ede12e`）上重编重打**（`build\run-av-hard-20261213.ps1`，`E:\work\rustdesk-hard\build\logs\av-hard-20261213.log`）：cargo 库 5 m 34 s → bundle 91 文件 / 71 895 416 B → `av-scrub` 4 文件 / 7 处 → pack 2 m 52 s → payload 91 / 71 895 416 B、单文件 `stealth-hard-portable-windows-x86_64.exe` **22 573 568 B**（sha256 `23ff7e03…`，payload blob 在 offset 393 634 / 21 847 033 B）。三形态三道闸各 `TOTAL banned hits: 0` + `GATE: PASS`（bundle 182 blobs、payload 182、单文件 3）；单文件冒烟 `--stealth status` 有输出且无 abort；`build\av-scan.ps1` 三个目标 ⇒ `VERDICT: CLEAN`。
- **android 腿也在修复后的 head 上重编完**（`build\run-av-android-20261213.ps1`，子过程输出留档 `build\logs\av-android-20261213-leg-out.log`）：`arm64-android` triplet 重装（热缓存 ~1.5 min）→ `av-archive.py` 28 个存档 / 19 748 处 → cargo-ndk 出 `libhostcore.so` **33 431 272 B**（含修复）→ jniLibs `av-scrub` 1 文件 / 3 处 → `gradle assembleRelease` 出 apk → `av-scrub --zip` 改 `libapp.so` 3 处 → `zipalign -p -f 4` + `apksigner sign` 重签 ⇒ **apk 30 802 116 B**（sha256 `f4d1facc…`）。闸：jniLibs 解包态 `TOTAL 0` + `GATE: PASS`，apk `scanned blobs: 972`（486 条目内容 + 486 条目名）`TOTAL banned hits: 0` 且五个 token 全 `present=True` ⇒ `GATE: PASS`；`apksigner verify` 退出码 0（签名者 `CN=Android Debug`，cert sha256 `c8daf209…`）；本机引擎对 apk `VERDICT: CLEAN`（`build\logs\av-gates-apk-20261213.log`）。
- **vcpkg 点 14 的机制是错的，本轮改掉并落成工具**：之前写「设 `VCPKG_MANIFEST_PRUNE='0'` 就安全」—— 实测 vcpkg 2026-07-27 设了仍执行卸载计划（为修 windows 腿卸了 8 个 `*:arm64-android`、`include` 全没）。新工具 `stealth/vcpkg-repair.ps1`（入库）走 classic 模式、装完断言头文件、再自动重跑 `av-archive.py`；实测缺失时修复 23 s、齐全时 1 s、其它 triplet 不动。`stealth/build-windows.ps1` 加了 1 秒预检（缺头直接 throw 并指向该脚本，不再等 bindgen 报错）。
- **两条 harness 坑（记下来省时间）**：① android 腿的 runner 又卡在 `Start-Process -Wait`（子过程 gradle/java 已全部退出、runner 的线程全在 `UserRequest`、产物已出来 4 分钟了）⇒ 只能 `taskkill` runner 再单独补闸/引擎（`build\run-gates-apk-20261213.ps1`）；② `apksigner.bat` 是 java 启动器，没 `JAVA_HOME` 时它打印错误并 `exit 1`（看起来像签名无效）⇒ 闸脚本里要先设 `JAVA_HOME`。
- **第二身份（`RelayPeer`）也按改名重编了**（`build\run-peer-build-20261213.ps1` → `build\logs\peer-build-20261213.log`，失败那一跑留档 `...-run1.log`）：同一棵 soft 树、同一条本机腿（`build\local-windows-build.ps1 -Only all`），只换身份 env（`Set-StealthIdentity -App RelayPeer -Org com.relaypeer -PortBase 22216`，中继烘 `192.168.1.126:22116` + key）⇒ cargo 库 4 m 36s、virtual-display 库 40.42 s、flutter 出 `hostcore.exe` → `av-scrub` 4 文件 / 7 处 → 冒烟 `stealth: build=true active=true authorized=false allow-client=true id=160000002`（**没有 abort**，同一个 STUN 修复）⇒ `EXIT-PEER-BUILD=0`，`build\out\peer-relaypeer` = 91 文件 / 74 117 496 B（`hostcore.exe` 376 320 B + `hostcore.dll` 34 212 864 B）。
- **坑：第二身份也必须是全中性身份**（第一跑 `...-run1.log` 死在腿内的 `av-scrub --apply --check` ⇒ exit 1，`build\local-windows-build.ps1:250` 抛 `av-scrub failed (exit 1)`）：那跑只清了 `_UpdateHost`/`_VerType`，保留上游默认值 ⇒ `hostcore.dll` 里还有 `stun:stun.cloudflare.com`、`nip.io`、上游 punch 域名，而这三个正是闸的 `upstream-stun` / `any-stun-url` / `upstream-punch` 三个 pattern（也就是 `stealth\av-scrub.py` 的自查）。正确做法：`-IceServers '' -PunchDomain '' -PublicDomain '' -UpdateHost '' -VerType ''`，再加 `-PortBase 22216` 把这个身份的端口块搬开（`DeskRelay` 用 22116-22119，否则两个身份在同一机互相占用）。改完重跑即绿。
- **坑：第二身份的构建会覆盖软变体的 bundle 目录**：`build\local-windows-build.ps1` 永远 stage 到 `build\out\stealth-soft-release-windows_x86_64`（它不知道身份存在）、也会覆盖 `target\release\hostcore.dll` ⇒ 跑完 peer 腿之后那个目录里是 `RelayPeer` 的产物。runner 随后把它拷成 `build\out\peer-relaypeer`保住，但交付说明里的 bundle 数字必须在**重新跑一遍 DeskRelay 身份的 windows 腿**之后才能取（否则写的是 peer 的数字）。
- **绿色版被连（单文件在被连 + 第二身份去连）这一轮跑通了**：`build\run-green-direct-20261213.ps1` → `build\test-green-direct.ps1`，服务端 = **soft 单文件**（身份 `DeskRelay`，端口基座 22116，解包到 `%LOCALAPPDATA%\stealth-soft`），客户端 = `build\out\peer-relaypeer\hostcore.exe`（身份 `RelayPeer`，端口基座 22216）。证据：① `authorize --password` 写入配置并拉起 `--server` + 两个 `--stealth guard N`；②打开 `direct-server=Y` 后 `Get-NetTCPConnection` 看到 `listening :::22118`（基座 + 2）；③ `--connect 127.0.0.1:22118 --password` ⇒ 服务端日志 `direct access from [::ffff:127.0.0.1]:50300` → `Connection opened from 127.0.0.1:50300` → 编解码协商(`usable: vp8=true, av1=true` / `encoder: AV1`) → `Enter monitor0 service inner loop`，对端日志 `server_monitor_ready called, conn_id 1`。即 **改名后的两个身份之间的直连会话建立成功**（固定密码认证、无 GUI、无服务）。**首帧图像仍没取到**：本机会话锁屏，采集必失败 (`HDR DuplicateOutput1 failed: hr=0x80070005` → `Error of monitor0 service: Failed to copy screen to ...`)，这一条仍是遗留项。
- **本轮收尾**：`origin/stealth` 与 `origin/stealth-hard` 都已 push（fast-forward：`4bf3a31→` 软版 head、`6c274ba→` 硬版 head；`stealth-build.yml` 只有 `workflow_dispatch` 触发器 ⇒ push 不会跑 CI）。四枚 patch 用 `build\gen-patches.ps1` 在**含本段落的这颗 head** 上重出，并在基线 worktree 上 `git am --binary -3` 复验（两枚都 exit 0、打完 0001 的 tree = 软版 head tree、再打 0002 的 tree = 硬版 head tree、脚本尾行 `PATCHES OK`），`E:\work\sha256sums.txt` 同时重写；patch 的大小与 sha 只写交付说明 `E:\work\DELIVERY-<日期>.md`，不进仓库。**若这之后又提交，patch + `sha256sums.txt` 要重出、分支要再 push**（patch 就是分支 head tree，跟着 commit 走）。**仍未做**：apk 只到「编出来 + `apksigner verify` + 条目级静态核验」，没有设备/emulator ⇒ 首启授权与 `AlarmManager` 复活没在真机验过；CI 本月 Actions 额度用尽 ⇒ 五条腿新插的 scrub 步骤还没在 runner 上跑过，`targets=all` 也没在新 head 上复绿；直连会话的**首帧图像**因会话锁屏没取到；hard 变体的 android / linux / macos 腿没重编。
2026-12-13 精简轮（stealth 层瘦身；同一 head 重编全部产物、全部证据重跑。soft `98ed8be` ⇒ hard `c971cc1`。证据：`build\logs\unit-20261213.log`（08:50）、`build\logs\av-soft-20261213.log`（最后一跑 10:12）、`E:\work\rustdesk-hard\build\logs\av-hard-20261213.log`（09:28）、`build\logs\av-android-20261213.log`（09:46）、`build\logs\peer-build-20261213.log`（09:15）、`build\logs\guard-soft-chain3.log`（10:13）、`build\logs\guard-hard-chain2.log`（09:57）、`build\logs\green-direct-20261213.log`（10:14）、`build\logs\chain3-20261213.log`）

- **代码瘦身（只删/并「有多余证据」的）**，普查工具 `build\av-trim-census.py`（不入库）：对**受 git 管理**的文件做引用计数，`src/stealth.rs` 声明的 77 个顶层项里 24 个在本模块之外没有 rust 引用。
  - 删 `is_stealth_build()`：除自身外全仓（soft、`stealth-hard`、测试、脚本）0 引用。
  - 合并 4 组「同一个动作写了两遍」：`env_ui_requested()`（`is_stealth()` 与 `guard_switches_from_file()` 各写一遍的 `HOSTCORE_STEALTH_UI` 解析）、`start_guard_slot(slot)`（`ensure_guard()` 与看门狗互守护各写一遍的 `run_me([--stealth, guard, <slot>])`）、`marker_in()` + `authorized_from_service(cached)`（`is_authorized()` 的缓存读与看门狗的实时读本来是同一段）、`push_options(&[(&str, &str)])`（`push_current_server_options()` 里重复的「读服务 option → merge → set」三段，日志文案统一 `pushing options to the service`）。
  - `cli()` 的 status 分支改成遍历 `server_options()` 打 `server:/key:/api:/relay:` 四行 ⇒ baked 项加一条不用改两处；**输出与旧版逐字符一致**（本轮两条腿的冒烟都对照过：`server: pinned=true baked="relay.example.com" current="relay.example.com"` 与 `key:    baked=…`/`api:    ` / `relay:  ` 的对齐、peer 的 `allow-client=true id=160000002` 都和上一轮日志逐字相同）。
  - 模块面收私 22 项（`STEALTH_BUILD`、5 个 option/env key、`GUARD_INTERVAL_SECS`/`GUARD_SLOTS`、`LOCKDOWN_OPTIONS`、4 个 `BAKED_*`、`SERVER_OPTIONS`/`server_options()`、`apply_lockdown`、`set_authorized`、`guard_enabled`、`is_authorized`、`run_guard`、`NoUiCm`）：口径 = 两条分支上模块外没有任何 `stealth::<name>` 引用（README 行文提到名字不算）。对外只剩真正被 `core_main.rs`/`common.rs`/`flutter_ffi.rs`/`windows.rs`/`tray.rs`/`connection.rs`/`manual_update.rs` 调用的 13 项。
  - **判掉「不必删」的**：`stealth/REVIEW.md` 差点删，实际被 `stealth/README-HARD.md` §7/§8 当审计依据引用 ⇒ 保留；`av-gitdeps-census.py`/`lang-brand-placeholder.py`/`android-rename-package.py`/`make-blank-assets.ps1` 也保留（改名链要能重放，`av-strings.py` 按文件名引用它们）。
  - `stealth/test-green-direct.ps1` 与 `build\test-green-direct.ps1` 以前是**两个不同版本**（7 487 B / 8 550 B）⇒ 入库的那份更新成 harness 版（加 `-ClientApp`/`-App`/`-PortBase`、direct 端口 = 端口基座 + 2、日志写脚本旁边 `logs\`），`stealth/.gitignore` 忽略 `logs/` ⇒ 两棵树从此一份脚本。
- **自查**：`rustfmt --edition 2021 --check src\stealth.rs` exit 0；`cargo test --locked --features flutter,stealth --lib --release stealth::` ⇒ **13 passed / 0 failed**（`EXIT-UNIT=0`），日志里没有指向 `src\stealth.rs` 的新 warning。
- **全部产物在同一 head 上重编重打、证据全重跑**（数字以最后一跑为准）：
  - soft windows（`build\run-av-soft-20261213.ps1`）：cargo 库 5 m 55 s、virtual-display 库 1 m 28 s、`av-scrub` 4 文件 / 7 处 ⇒ bundle 91 文件 / **74 115 960 B**、payload 91 / 74 115 960 B、单文件 `stealth-soft-portable-windows-x86_64.exe` **23 395 840 B**（sha256 `e23da5be7a870f3bf79d2107aa589315f926fb998ef456c9997ccdd9c8add49e`）；三形态闸各 `TOTAL banned hits: 0` + `GATE: PASS` + `hostcore`/`HOSTCORE_`/`hostbase`/`hostcore_app` 全 `present=True`；冒烟 `--stealth status` 正常；`build\av-scan.ps1` ⇒ `VERDICT: CLEAN`（10:12）。
  - hard windows（`build\run-av-hard-20261213.ps1`）：bundle 91 / **71 835 000 B**、payload 91 / 71 835 000 B、单文件 `stealth-hard-portable-windows-x86_64.exe` **22 547 456 B**（sha256 `6a6d1c77f0fa3bf2bb50d7a1c9528ab9eb37291755fbc8330390c68488279a9d`）；三形态闸各 0 命中 + `GATE: PASS`；单文件冒烟 `EXIT-SMOKE-SINGLE-EXE=0`；`VERDICT: CLEAN`（09:28）。
  - android soft（`build\run-av-android-20261213.ps1`）：jniLibs `av-scrub` 1 文件 / 3 处 → gradle apk → `av-scrub --zip` 改 `libapp.so` 3 处 → `zipalign -p -f 4` + `apksigner` 重签 ⇒ apk **30 802 116 B**（sha256 `cbb660cc25d5c7449e80a7d7e1cc3035e9f19c525b07f1038c6e20a41bad76cb`）；jniLibs 闸与 apk 闸（972 blobs = 486 条目内容 + 486 条目名）各 `TOTAL 0` + `GATE: PASS`，五个 token 全 `present=True`；`VERDICT: CLEAN`（09:46）。
  - peer 第二身份（`RelayPeer`，`build\run-peer-build-20261213.ps1`）：改名后的 soft 树重编 ⇒ `EXIT-PEER-BUILD=0`、`build\out\peer-relaypeer` 91 / 74 116 472 B（09:15）。
  - 看门狗行为测试：soft 单文件 **23 通过 / 23**（`RESULT=ALL-PASS`，10:13）；hard 单文件 **23 / 23**（09:57）。
  - 绿色版被连（`build\run-green-direct-20261213.ps1`）：服务端 = 终版 soft 单文件（`DeskRelay`，`listening :::22118`），客户端 = `build\out\peer-relaypeer\hostcore.exe`（`RelayPeer`）⇒ 固定密码 `--connect 127.0.0.1:22118` ⇒ 服务端 `direct access from [::ffff:127.0.0.1]:64693` + 无头 cm `Got new connection` ⇒ `EXIT=0`（10:14）。
- **同一个坑第四次踩到，这次把教训钉在流程里**：android 腿又会 prune 掉 `x64-windows-static` ⇒ 第一次「soft 重编」死在 `libs\scrap\src\bindings\vpx_ffi.h: 'vpx/vp8.h' file not found`（`cargo-lib exit=101`、`EXIT-WINDOWS=90`），**而 runner 照跑了 PACK** ⇒ 打进单文件的是 peer 腿留在 stage 目录里的 **RelayPeer** bundle（`dir bytes=74 116 472` 与 peer 包完全一致）；闸对它完全失明（token 在、0 命中），于是 `test-guard` 只有 14/23、green-direct 报「目标计算机积极拒绝」。修 = `stealth\vcpkg-repair.ps1`（热缓存 9 s）+ 重跑 soft 腿 ⇒ guard 23/23、green `EXIT=0`。**流程口径**：腿内 `EXIT-WINDOWS≠0` 就不能往下打；闸看不出「身份串包」，要防混只能断言产物里的身份值（本轮没做，进遗留）；`build\out` 的 stage 目录会被 peer 腿覆盖（§6.4 那条坑仍然有效）。
- **交付 patch 按本轮两条分支 head 重出**：`build\gen-patches.ps1` ⇒ 两枚 `git am --binary -3` exit 0、打完的 tree 分别等于软 / 硬分支 head tree、尾行 `PATCHES OK`；`E:\work\sha256sums.txt` 同步重写；大小 / sha 只写交付说明 `E:\work\DELIVERY-2026-12-13.md`。
- **仍未做**：CI `targets=all`（本月 Actions 额度用尽 ⇒ 五条腿的 scrub 步骤仍没在 runner 上跑过）；android 真机首启 + `AlarmManager` 复活（无设备 / emulator；apk 只到「编出来 + 条目级核验 + `apksigner verify`」）；hard 变体的 android / linux / macos 腿；直连会话的首帧图像（会话锁屏）；闸对「产物身份值」的断言（见上一条）。
