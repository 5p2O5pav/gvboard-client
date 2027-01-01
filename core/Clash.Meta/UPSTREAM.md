# GVBoard 内核来源与维护说明

本目录（`core/Clash.Meta`）是 GVBoard 直接维护的 mihomo / Clash.Meta 内核源码分支，构建时由
`core/go.mod` 通过 `replace github.com/metacubex/mihomo => ./Clash.Meta` 作为本地库导入。

## 基线来源

- 上游项目：mihomo（Clash.Meta），遵循 GPL-3.0，许可证见本目录 `LICENSE`。
- 引入来源：`https://github.com/chen08209/Clash.Meta.git`，`FlClash` 分支。
- 最后一个 Git submodule 提交：`daa648ef62fe4c8d137189c8b4d8e91f3e82308b`。
- 引入方式：自 `de37c38` 起直接随主仓库附带源码，不再使用 Git submodule。

## 当前维护约定

- 后续内核修改直接提交到本目录，不再依赖上游仓库更新。
- 为兼容 `core/` 中的大量 import、Dart 字段校验测试和资源路径，保留目录名
  `core/Clash.Meta` 及 Go module path `github.com/metacubex/mihomo`。
  `build_config.yaml` 的 `core_dir: core`、`core_name: GVBoardCore` 与
  `plugins/setup/setup_hooks` 的构建流程保持不变。
- 内核版本由根目录 `build_config.yaml` 的 `core_version` 统一设置（目前为
  `gvboard-1.0.0`），构建时通过 `-X` 写入 `constant.Version`；Android 构建读取同一字段。
- 本目录中的上游 `.github`、`Dockerfile`、`Makefile`、上游 README 等内容仅作参考保留，
  GVBoard 构建不使用它们。保留 `LICENSE` 和源文件中的版权声明；对外分发时按 GPL-3.0
  履行相应源码与许可提供义务。
- 第三方 Go 依赖仍由 `go.mod` / `go.sum` 通过 `GOPROXY` 获取，不随仓库 vendoring。
  如需离线构建，另行使用 `go mod vendor` 或本地模块缓存方案，不影响内核源码归属。

## 维护检查

修改内核后建议至少执行：

```bash
cd core
go test ./...
```

并执行对应平台的客户端构建（Windows / Linux / Android）以及会读取
`core/Clash.Meta` 源码的 Dart 回归测试，例如 `test/providers/custom_state_test.dart`、
`test/models/tun_test.dart`、`test/models/dns_override_test.dart`。

## 本地修改记录

2026-12-30：随主仓库接管内核源码维护；建立本说明。后续重要内核修改请在此处简要记录日期与内容。

2027-01-01：重写 AnyTLS 客户端会话调度（`transport/anytls/session`）。共享读循环只做帧解析与非阻塞入队；每条流使用有界接收队列，所有上行帧和心跳/SYNACK/FIN 统一进入会话级有界发送队列，由唯一写协程负责输出和 padding 计数。新增单流/单会话/发送队列/全局缓冲预算限制与全局压力下慢流淘汰；SYNACK 超时只关闭当前流；修复空闲会话池在仍有活跃流时入池和重复入池；UoT 改为按数据报有界排队，满时只丢包不断流。帧格式、握手、padding 规则和心跳协议保持不变。

2027-01-01：客户端新增 AnyTLS 多路复用，顶层配置 `anytls-multiplex` 默认开启，`anytls-multiplex-max-streams` 默认 16。优先将新流复用到未达到软上限的活跃会话，达到软上限后新建会话；单代理可用 `multiplex`、`multiplex-max-streams` 覆盖，`disable-reuse: true` 时禁用多路复用。

2027-01-02：AnyTLS 客户端缓存服务端下发的填充方案。按 `server:port + sha256(password)` 生成 key，持久化到内核 HomeDir 下的 `anytls-padding-cache.json`；启动/创建客户端时优先使用上次缓存的方案，收到服务端 `cmdUpdatePaddingScheme` 并校验成功后同步写回缓存。缓存文件损坏、条目非法或缺失时回退默认方案；服务端方案变化时仍通过协议 md5 校验自动刷新缓存。

2027-01-02：AnyTLS 客户端在 `cmdSettings` 中声明 `server-padding=1`；多路复用会话内，每个新 stream 的首个客户端应用数据 Write 最多对前 2 个 PSH 做触发式填充，使用方案中的 `2=` 区间（缺失时回退内置默认方案），不再重置会话级 `pktCounter`/`sendPadding`，每个会话新增填充预算 64 KiB；UDP/UoT 不参与该触发填充。原有会话开头 padding 保持不变。
