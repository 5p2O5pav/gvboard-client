# GVBoard Client

这是一个基于 Flutter 和 mihomo（Clash.Meta）核心的客户端项目。本仓库已经包含 GVBoard 专属客户端、远程 OSS 配置、Android/Windows GitHub Actions 打包流程、Linux 构建支持以及随仓库附带的 `core/Clash.Meta` 内核源码。

本文面向 Fork 本项目后自行制作客户端的用户，说明从配置、OSS 加密到 GitHub Actions 打包的完整流程。品牌、包名、版本、官网/客服/OSS 地址和图标都集中在 `branding.yaml` 与 `branding/` 两个入口中。

## 目录

- [Fork 后的准备工作](#fork-后的准备工作)
- [内核维护说明](#内核维护说明)
- [GitHub Actions 打包](#github-actions-打包)
- [GitHub Secrets](#github-secrets)
- [品牌和版本配置](#品牌和版本配置)
- [OSS 配置](#oss-配置)
- [创建和加密 OSS 文件](#创建和加密-oss-文件)
- [本地构建](#本地构建)
- [常见问题和注意事项](#常见问题和注意事项)

## Fork 后的准备工作

### 1. 确认内核源码已包含

本项目直接包含 `core/Clash.Meta` 内核源码，不再使用 Git submodule。直接克隆仓库即可：

```bash
git clone https://github.com/<你的用户名>/gvboard-client.git
cd gvboard-client
```

不需要递归拉取子模块，也不需要额外配置 GitHub Token 来读取内核仓库。

### 内核维护说明

`core/Clash.Meta` 是 GVBoard 直接维护的内核源码分支，后续内核改动直接提交到该目录，不再依赖外部内核仓库或 Git submodule。为兼容 `core/` 的 import、Dart 字段校验测试和资源路径，保留目录名 `core/Clash.Meta` 与 Go module path `github.com/metacubex/mihomo`，由 `core/go.mod` 的 `replace` 指向本地源码。

内核版本使用 GVBoard 自己的版本号，配置在根目录 `build_config.yaml` 的 `core_version`（当前为 `gvboard-1.0.0`），构建时会写入 `constant.Version`，Android 构建读取同一字段。来源基线、许可证信息和维护约定见 [`core/Clash.Meta/UPSTREAM.md`](core/Clash.Meta/UPSTREAM.md)；请保留 GPL-3.0 许可证及源文件中的版权声明。

修改内核后至少运行 `cd core && go test ./...`、对应平台构建，以及会扫描 `core/Clash.Meta` 源码的 Dart 测试（如 `test/providers/custom_state_test.dart`、`test/models/tun_test.dart`、`test/models/dns_override_test.dart`）。第三方 Go 依赖仍通过 `GOPROXY` 获取，不随仓库离线打包。

### AnyTLS 客户端隔离

`core/Clash.Meta/transport/anytls/` 已按有界队列模型改造：慢流只影响自身，所有帧由会话唯一写协程发送，SYNACK 超时、服务端拒绝和单流读取错误不会关闭整个会话。TCP 发送队列满时对写入方施加背压，避免正常大文件传输被截断；UoT 在队列满时按数据报丢弃。协议与旧版端点完全兼容。

AnyTLS 多路复用默认开启，每会话软上限默认 16，可在客户端 **工具 → 进阶配置 → 网络 → 多路复用** 中关闭或调整。生成配置会写入顶层 `anytls-multiplex` 和 `anytls-multiplex-max-streams`；单个 AnyTLS 代理也可用 `multiplex`、`multiplex-max-streams` 覆盖，`disable-reuse: true` 时同时禁用多路复用。

可在 AnyTLS 代理 YAML 中用以下字段覆盖默认上限（省略或写 0 使用默认值）：

| 字段 | 默认值 |
|---|---:|
| `max-streams-per-session` | 256 |
| `max-stream-queue-bytes` | 131072 |
| `max-session-buffered-bytes` | 4194304 |
| `max-outbound-queue-bytes` | 2097152 |
| `max-queue-items` | 256 |
| `global-buffer-bytes` | 134217728 |

相关测试位于 `core/Clash.Meta/transport/anytls/session/session_test.go` 和 `core/Clash.Meta/transport/anytls/uot_test.go`。

### 2. 确认 Actions 权限

进入 Fork 后的仓库：

`Settings → Actions → General`

确认允许 Actions 执行，并允许工作流创建和上传 Artifact。首次使用时，在：

`Actions → package clients`

点击启用工作流（如果 GitHub 显示该按钮）。

## GitHub Actions 打包

仓库中的 `.github/workflows/package.yml` 提供手动打包流程。使用步骤：

1. 打开 GitHub 仓库的 **Actions**。
2. 选择 **package clients**。
3. 点击 **Run workflow**。
4. 选择 `platforms` 后点击运行。
5. 等待任务完成，在任务页面底部的 **Artifacts** 下载产物。

工作流参数只有：

| 参数 | 作用 | 可选值 |
| --- | --- | --- |
| `platforms` | 本次打包的平台 | `all`、`both`（安卓 + Windows）、`android`、`windows`、`linux` |

名称、包名、版本、官网/客服地址、远程 OSS 地址和图标全部来自仓库中的 `branding.yaml` 与 `branding/`，运行工作流前先修改并提交它们即可。工作流会自动执行 `dart run tool/apply_branding.dart --github-env` 生成打包所需的资源。

Android 会生成以下 ABI 的 APK：

- `arm64-v8a`：绝大多数现代 Android 手机；
- `armeabi-v7a`：旧款 32 位 ARM 设备；
- `x86_64`：部分模拟器及 x86 设备。

Windows 会生成：

```text
<binary_name>-<version>-windows-x64.zip
```

压缩包内是 Windows Release 程序目录，解压后运行自定义名称的 `.exe`。

### 签名未配置时的行为

如果没有配置 Android 签名 Secrets，工作流仍然可以完成构建，但会使用 debug 签名，并给 Android 包名自动追加 `.dev` 后缀。这种 APK 仅适合测试，不能作为正式发布包，也不能覆盖安装到已经使用正式签名发布的同包名应用上。

## GitHub Secrets

进入：

`Settings → Secrets and variables → Actions → New repository secret`

### OSS 密钥

添加：

| Secret | 内容 |
| --- | --- |
| `GVBOARD_OSS_KEY` | OSS 加密所使用的 32 字节密钥，填写 Base64 或 64 位十六进制字符串 |

密钥必须与加密 OSS 文件时使用的密钥完全一致。不要把密钥写入 Git 仓库、`branding.yaml`、明文 OSS 文件或 Issue。

### Android 正式签名

添加以下四个 Secrets：

| Secret | 内容 |
| --- | --- |
| `KEYSTORE` | `keystore.jks` 文件的 Base64 编码内容 |
| `KEY_ALIAS` | keystore 中的 alias |
| `STORE_PASSWORD` | keystore 密码 |
| `KEY_PASSWORD` | alias 对应的 key 密码 |

PowerShell 将 keystore 转成 Base64 的示例：

```powershell
[Convert]::ToBase64String([IO.File]::ReadAllBytes("android/app/keystore.jks")) | Set-Clipboard
```

然后把剪贴板内容粘贴到 `KEYSTORE` Secret。不要把 Base64 内容提交到文件中。

## 品牌和版本配置

所有打包前可变内容集中在两个入口：

- `branding.yaml`：名称、包名、版本、官网/客服地址、远程 OSS 地址、兜底 API 地址，以及 Windows 可执行文件名；
- `branding/`：应用图标、Android TV 横幅和各平台托盘图标源文件。

不需要修改 Android Gradle、Windows CMake、Linux runner 或 Dart 常量中的品牌值。打包前脚本会把这两个入口生成到被 git 忽略的 `build/branding/` 目录，再交给 Flutter、Android、Windows 和 Linux 构建使用；生成文件不入库。

### `branding.yaml`

完整字段示例可参考根目录的 `branding.example.yaml`。

```yaml
name: GVBoard
short_name: GVBoard
binary_name: GVBoard
application_id: com.follow.gvboard
version: 0.0.1
build_number: 2026102401

website_url: https://gvboard.161486.xyz
customer_service_url: https://sever.326292.xyz/chat.html
oss_urls:
  - https://oss.161486.xyz/demo.json
fallback_api_urls:
  - https://gvboard.161486.xyz/api/ehldtufcvf
```

| 字段 | 说明 |
| --- | --- |
| `name` | 客户端显示名称；用于窗口标题、Android 应用名称、Linux 标题、关于页、默认品牌名和提示文案 |
| `short_name` | 短品牌名称，用于生成的兜底 OSS 配置 |
| `binary_name` | Windows 可执行文件名，不要填写 `.exe`，不要包含路径分隔符 |
| `application_id` | Android applicationId 和 Linux application id；必须是合法包名。Android 内部 namespace 保持原值，仅作为内部标识不变 |
| `version` | 版本名称，例如 `1.0.0` |
| `build_number` | Android versionCode，必须是正整数；上传新版本时通常需要递增 |
| `website_url` | 默认官网地址；远程 OSS 未提供有效官网时显示在登录页和“我的 → 访问官网” |
| `customer_service_url` | 默认客服地址；远程 OSS 未提供客服地址时用于登录页和“我的 → 联系客服” |
| `oss_urls` | 远程加密 OSS 文件的 HTTPS 地址列表，单个或多个都使用列表写法；按填写顺序逐条尝试 |
| `fallback_api_urls` | 兜底 OSS 配置使用的 API 地址列表，可写一个或多个 HTTPS 地址 |

所有地址必须是 HTTPS 地址。运行 `tool/build.dart` 或 `tool/apply_branding.dart` 时会校验字段格式和图片是否存在；配置不合法会直接报错并停止打包。`build_config.yaml` 中除了下面的兜底开关外，其他 core/helper 配置不受本方案影响。

### `branding/` 图片

`branding/` 使用固定文件名，替换文件即可，不需要手动准备所有尺寸：

| 路径 | 必填 | 用途 |
| --- | --- | --- |
| `branding/app_icon.png` | 是 | 主图标源文件，建议 1024x1024、正方形 PNG；自动生成 Android 各密度图标、Android 8+ 自适应图标、Android TV 图标、Windows `.ico`、Linux 图标、关于页图标和 Linux 窗口图标 |
| `branding/tv_banner.png` | 否 | Android TV 横幅；不提供时会用主图标自动生成 320x180 横幅 |
| `branding/tray/windows/status_1.ico` 到 `status_4.ico` | 是 | Windows 托盘各状态图标 |
| `branding/tray/unix/status_1.png` 到 `status_4.png` | 是 | Linux/Unix 托盘各状态图标；可额外放置 `2.0x/`、`3.0x/`、`4.0x/` 下的同名高分图 |
| `branding/tray/macos/status_1.png`、`status_4.png` | 是 | macOS 模板图标和通用状态图标；同样支持高分目录 |

托盘图标状态：`status_1` 启动中、`status_2` 已停止、`status_3` TUN 运行中、`status_4` 安全模式。替换图标后提交 `branding/` 即可；不要把 `build/branding/` 提交到仓库。

Linux/Windows 打包发布配置的品牌化副本会生成到 `build/branding/packaging/`（例如 `linux/deb/make_config.yaml`、`linux/rpm/make_config.yaml`、`linux/appimage/make_config.yaml`、`windows/exe/make_config.yaml`）；使用 `flutter_distributor` 等工具制作安装包时，可从该目录取用对应配置。

### 兜底 OSS 开关

`build_config.yaml` 中新增：

```yaml
bundle_fallback_oss: true
```

- `true`：远程 `oss_urls` 拉取失败时，使用由 `branding.yaml` 生成的本地明文兜底配置（品牌、官网、客服、`fallback_api_urls`、离线 7 天）。兜底配置的 `oss_id` 自动为 `<application_id>.fallback`，与远程配置缓存键隔离。
- `false`：只使用远程 `oss_urls`，不生成兜底配置；首次启动拉取失败且无本地缓存时，登录页会提示无配置/网络异常，可点击刷新重试。

无论开关如何设置，**远程 OSS 始终优先**；`branding.yaml` 中的官网和客服地址只是远程 OSS 缺字段时的兜底。

## OSS 配置

OSS 配置用于告诉客户端使用哪个网站、API、客服地址、离线策略和更新信息。远程加密 OSS 的明文格式/字段示例见：

`assets/oss/example.jsonc`

客户端打包时从 `branding.yaml` 的 `oss_urls` 读取远程入口，单个或多个 OSS 都使用列表形式，对应文件需要是加密后的 `.oss` 内容：

1. 按配置顺序逐条尝试通过 HTTPS 下载远程 OSS 地址，使用 `GVBOARD_OSS_KEY` 解密并校验；当前线路失败时继续尝试下一条线路；
2. 远程失败时，如果 `build_config.yaml` 的 `bundle_fallback_oss` 为 `true`，使用由 `branding.yaml` 生成的本地明文兜底配置；
3. 远程和兜底都不可用时，使用本地缓存（如有）；没有缓存则登录页提示无配置/网络异常。

兜底配置只包含 `branding.yaml` 中配置的品牌、官网、客服、API 和默认离线策略；远程 OSS 中提供的字段始终优先。不要把服务器密码、支付密钥或其他后端 Secret 写进 `branding.yaml`。

### OSS 字段说明

| 字段 | 必填 | 说明 |
| --- | --- | --- |
| `schema_version` | 是 | 当前填写 `1`。用于区分配置格式版本。 |
| `oss_id` | 是 | 配置唯一 ID，用于本地缓存。不同客户端建议使用不同值。 |
| `website_url` | 是 | 客户端网站或主站地址。 |
| `invite_url` | 否 | 邀请链接模板。客户端把邀请码拼到末尾（模板含 `{code}` 时替换占位符）；留空时使用面板站点（API 同源）的 `#/register?code=` 注册页。 |
| `invite_commission_loop` | 否 | 是否循环返佣，对应后台"佣金仅首次发放"开关的反义：`true` 显示"从好友的每一单消费中获得 xx% 佣金"，`false` 显示"从好友的首单消费中获得 xx% 佣金"；不写则显示默认文案"好友注册后，你获得 xx% 佣金"。 |
| `brand.name` | 是 | 完整品牌名称。 |
| `brand.short_name` | 是 | 短品牌名称，用于空间较小的界面。 |
| `brand.logo_url` | 否 | 在线 Logo 地址；没有时填写空字符串。 |
| `apis` | 是 | API 列表，至少要有一个可用 API。 |
| `apis[].id` | 是 | API 节点标识。 |
| `apis[].base_url` | 是 | API 根地址，不要写具体业务路径除非服务端要求。 |
| `apis[].priority` | 是 | 优先级，数值越小通常越优先。 |
| `customer_service` | 是 | 客服类型和地址。当前常用 `web`。 |
| `offline.enabled` | 是 | API 不可用时，是否允许已登录用户进入离线模式。 |
| `offline.max_days` | 是 | 离线允许使用的最长天数。 |
| `client_update` | 是 | 客户端更新提示信息；不启用时各值可为空。 |
| `network.api_timeout_seconds` | 是 | API 请求超时时间。 |
| `network.api_retry_count` | 是 | API 请求失败后的重试次数。 |

### 远程 OSS 地址的注意事项

- 远程地址必须使用 HTTPS，并且返回内容必须是纯文本 Base64，不要返回 JSON 包装对象、HTML 错误页或带 Markdown 的内容。
- `branding.yaml` 的 `oss_urls` 应当指向加密后的 `.oss` 文件，而不是明文 `.json`。
- 如果使用 GitHub Pages、对象存储或 CDN 托管文件，确认匿名请求可以读取文件，并确认 CDN 不会把内容改写成 HTML。
- 更新远程 OSS 文件后不需要重新打包客户端；客户端每次启动都会在后台尝试获取。若要切换密钥，则必须重新打包并更新 `GVBOARD_OSS_KEY`。
- 远程 OSS 的 `oss_id` 不要与兜底配置的 `<application_id>.fallback` 相同，否则本地缓存键会冲突。

## 创建和加密 OSS 文件

### 1. 创建明文配置

复制示例文件并删除其中的注释，保存为 JSON 文件，例如：

```text
client.json
```

JSON 不支持注释。`assets/oss/example.jsonc` 是给人阅读和复制的模板，不能直接作为程序配置使用，必须先去掉 `//` 注释并保存为 `.json`。

至少要提供一个有效的 API：

```json
"apis": [
  {
    "id": "primary",
    "base_url": "https://api.example.com",
    "priority": 1
  }
]
```

### 2. 生成 32 字节密钥

推荐使用 OpenSSL：

```bash
openssl rand -base64 32
```

保存输出结果。这个密钥既用于加密，也要填写到 GitHub Secret `GVBOARD_OSS_KEY`。不要把它提交到仓库。

也可以使用 64 位十六进制密钥，例如：

```text
0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef
```

### 3. 加密 OSS 文件

在项目根目录执行：

```bash
dart run tool/encrypt_oss.dart \
  --input client.json \
  --output client.oss \
  --key "<你的32字节Base64密钥>"
```

PowerShell 写法：

```powershell
dart run tool/encrypt_oss.dart `
  --input client.json `
  --output client.oss `
  --key "<你的32字节Base64密钥>"
```

该工具使用 AES-256-GCM 加密，并把 `nonce + 密文 + authentication tag` 组合后再进行 Base64 编码。不要自行手动修改 `.oss` 文件。

### 4. 托管并配置地址

把 `client.oss` 上传到自己的 HTTPS 静态文件地址，确认它返回的是纯 Base64 文本。然后把地址写入 `branding.yaml`：

```yaml
oss_urls:
  - https://example.com/client.oss
fallback_api_urls:
  - https://api.example.com
```

GitHub Actions 和本地 `dart run tool/build.dart ...` 都会在打包前自动读取这份配置。远程 OSS 拉取失败时是否使用本地生成的兜底配置由 `build_config.yaml` 的 `bundle_fallback_oss` 控制；远程配置始终优先。

### 客户端启动和离线缓存

对于已经成功登录过的用户，客户端会先读取本地保存的 OSS、账号、用户信息和订阅缓存，尽快恢复界面；随后在后台尝试刷新远程 OSS，并使用保存的 Token 检查 API。网络请求不会阻塞本地缓存界面。

- 本地 OSS 缓存没有过期时间：可用于启动，每次启动都会在后台尝试获取新 OSS；
- 远程 OSS 更新成功：校验通过后替换本地缓存；
- 远程 OSS 或 API 更新失败：保留旧配置和业务缓存；如果 `offline.enabled` 为 `true` 且最后一次成功联网时间未超过 `offline.max_days`，进入离线模式；
- 没有成功登录过、没有有效本地缓存，或离线期限已过：需要连接网络完成登录或恢复。

`offline.max_days` 是 API 无法连接时的离线使用期限；OSS 缓存不会因为时间过长而失效。旧版 OSS 文件中的 `cache_ttl_seconds` 字段会被忽略，可以删除。后台刷新在每次启动时执行，运行期间不会按固定间隔自动刷新。

## 本地构建

建议使用与工作流一致的工具版本：Flutter `3.47.6`、Go `1.27.1`、Android NDK `r28c`。Android 还需要 JDK 17 和 Android SDK；Windows 需要 Windows、Flutter Windows Desktop 支持以及 Go 环境；Linux 需要 GTK 3 等 Flutter Linux 桌面构建依赖。

首次准备：

```bash
flutter pub get
```

本地打包统一使用下面的命令（会先自动读取 `branding.yaml` 和 `branding/` 生成 `build/branding/`，再调用对应平台的 Flutter 构建）：

```bash
# Linux / macOS / Git Bash
export GVBOARD_OSS_KEY="<你的密钥>"
dart run tool/build.dart android
dart run tool/build.dart windows
dart run tool/build.dart linux
```

```powershell
# Windows PowerShell
$env:GVBOARD_OSS_KEY = "<你的密钥>"
dart run tool/build.dart android
dart run tool/build.dart windows
dart run tool/build.dart linux
```

- 命令会自动传入 `branding.yaml` 中的 `version`、`build_number` 和所有品牌参数；
- `android` 默认带 `--split-per-abi` 生成拆分 APK，额外参数会原样传给 `flutter build`，例如 `dart run tool/build.dart android --no-split-per-abi`；
- 如果要在 `flutter run` 等直接调用 Flutter 的场景中使用最新品牌，先执行 `dart run tool/apply_branding.dart`；或者只在本地打包时使用上面的统一命令；
- `GVBOARD_DEDICATED_CLIENT=true` 由统一命令自动传入，会启用 GVBoard 专属客户端界面。如果直接调用 Flutter 构建并需要关闭它，可自行传 `--dart-define=GVBOARD_DEDICATED_CLIENT=false`；这不会关闭 GVBoard 登录、商店、我的、自动订阅和离线缓存功能；
- 本地 Release Android 构建如果没有 `android/app/keystore.jks` 和 `android/local.properties` 中的签名信息，会使用 debug 签名并追加 `.dev` 包名后缀。正式发布前请使用自己的签名文件。

修改 `branding.yaml` 或 `branding/` 后重新执行统一命令即可，不需要手动清理之前的生成文件；脚本会重新生成到 `build/branding/`。

## 常见问题和注意事项

### 修改了 `branding.yaml`，为什么本地直接运行 `flutter build` 没变化？

`branding.yaml` 和 `branding/` 会先由脚本生成到 `build/branding/`，生成文件不入库。本地打包请使用 `dart run tool/build.dart <android|windows|linux>`，它会自动执行生成步骤；如果直接调用 `flutter build` 或 `flutter run`，需要先运行 `dart run tool/apply_branding.dart`。GitHub Actions 会自动执行生成步骤，不需要额外操作。

### OSS 修改后客户端没有立即变化

客户端每次启动会在后台尝试刷新 OSS。请确认远程文件已更新、地址可访问且加密密钥正确，然后重新启动客户端；后台请求失败时会保留旧配置。不同 OSS 应使用不同的 `oss_id`，不要依靠修改 ID 强制刷新缓存。

### 远程 OSS 加载失败

依次检查：`branding.yaml` 的 `oss_urls` 是否为 HTTPS、文件是否可匿名访问、返回值是否为纯 Base64、加密密钥是否一致、明文配置是否为合法 JSON，以及 `apis` 是否至少包含一个有效 API。远程失败后会尝试由 `branding.yaml` 生成的兜底配置（如果 `build_config.yaml` 的 `bundle_fallback_oss: true` 且 `fallback_api_urls` 非空），否则只能依赖本地缓存。也可以在登录页点击闪电按钮刷新重试。

### 包名或版本号不合法

Android `application_id` 必须符合 Android 包名格式，例如 `com.example.client`，不能包含空格、短横线或中文。`build_number` 必须是整数；上传新版本时通常需要递增。Windows `binary_name` 只填写文件名，不要包含 `.exe`、路径或特殊字符。

### 不要提交的文件

以下文件不应上传到 GitHub：

- `build/`（包括自动生成的 `build/branding/`）、`dist/`、`.dart_tool/`、`coverage/`、`libclash/`；
- `env.json`、`android/local.properties`；
- `android/app/keystore.jks`、其他签名文件；
- OSS 明文密钥、后端 Secret、个人缓存和本地构建产物。

提交前可以查看：

```bash
git status
git diff --cached --stat
```

## 许可证

本项目使用 [GPL-3.0](LICENSE) 许可证。Fork、修改和重新发布时请遵守许可证及上游项目的版权声明。
