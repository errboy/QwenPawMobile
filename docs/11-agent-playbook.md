# Agent 工作手册

给在 App 仓库工作的 AI agent。先判档，再操作；先静态核对，再运行；失败停在当前档，不跳步。

| 状态标签 | 含义 | 不能推出 |
|---|---|---|
| 静态已核对 | 读过源码、配置或脚本 | 运行正确 |
| Local Test 待跑 / 通过 / 失败 | Hypium 主机测试，按报告判定 | 设备或真机通过 |
| mock + 模拟器通过 | 假服务与模拟器流程通过 | 真实端或真机通过 |
| 真实端 + 模拟器通过 | 真实 qp-gate/QwenPaw 协议通过 | 真机通过 |
| 真机 + 真实端待安排 / 通过 / 失败 | 目标设备逐项观察 | 未覆盖机型通过 |

本轮真机 + 真实端仍待安排。最终用例数等待本轮闸门报告，不写死。

## 1. 先确认任务边界

| 人的操作 | Agent 可以做什么 | 红线 |
|---|---|---|
| 准备华为账号、开发者认证与签名材料 | 核对字段、检查配置、构建 | 不索要密码，不代签，不把材料提交 |
| 安装依赖、创建模拟器、连接真机 | 列目标、检查 SDK 和签名 | 不自行安装系统组件，不启动未授权设备 |
| 登录账号、输入网关密码 | 准备地址和检查入口 | 不读取、复述或保存口令 |
| 批准本机文件、命令或媒体操作 | 观察请求与结果 | 不代批准，不绕过系统弹窗 |
| 确认破坏性操作 | 给出影响与恢复边界 | 不自行删除会话、清数据、卸载或清理全部空间 |

开始前确认三件事：

1. 目标是 mock、真实端，还是两者都要。
2. 目标是模拟器还是真机。
3. 用户是否授权运行构建、测试、装机、网关或设备。

只要求改文档时，不顺手改代码，不改其他文档，不提交或推送。

未归档会话的完整菜单为六项：设为主要会话、重命名、置顶/取消置顶、归档、复制会话 ID、删除会话。主会话没有“设为主要会话”；进行中会话没有归档和删除；已归档会话显示取消归档、复制 ID、删除会话，进行中仍不显示删除。设为主要会话只改本机；重命名、置顶、归档和删除写服务端。删除确认后，会话目录从两端删除；App 无恢复入口，服务端转录可能保留。

## 2. 开工前检查

| 项目 | 要核对的内容 |
|---|---|
| 仓库 | App 仓库与桌面端源码树分开；`tools` 和 mock 不一定在 App 仓库 |
| DevEco | SDK、API 20、hvigor、TypeScript 与 Node 版本可用 |
| 构建 | 入口为 `entry`，Ability 为 `EntryAbility`，包名为 `com.liaocaosix.qwenpawmobile` |
| 设备 | `hdc list targets` 能看到目标；模拟器与真机分开记录 |
| 签名 | 调试 Profile 与 HAP 签名匹配；不在日志中输出口令 |
| 网关 | 真实任务先跑 `python ../tools/qp-gate/selftest.py`，自检不碰真实配置 |
| 公开内容 | 不写真实内网地址、真实部署端口、个人路径、账号、口令或 token |

未满足前置条件就停下，说明缺什么。不要用 mock 冒充真实端，也不要用自动签名失败推断代码有错。

## 3. 构建、安装与联调流程

### 3.1 静态与构建闸门

在 App 仓库根目录运行：

```bash
devecocli check arkts
devecocli check lint
devecocli build
```

每一步成功后再继续。调试产物为：

```text
<App仓库>/entry/build/default/outputs/default/entry-default-debug.hap
```

构建成功只证明产物生成，不证明测试、设备或真机通过。

### 3.2 签名

优先使用 DevEco 自动签名。手动签名只核对 `.cer`、`.p7b`、证书别名、口令输入和 Profile 路径。

- 不把证书、Profile 或含口令的配置加入版本库。
- 不在终端回显口令，不把口令贴进报告。
- 换签名先卸载旧包；卸载会清本机草稿、偏好和主会话指针，需先确认。

### 3.3 安装与启动

```bash
hdc list targets
hdc install <HAP路径>
hdc shell aa force-stop com.liaocaosix.qwenpawmobile
hdc shell aa start -a EntryAbility -b com.liaocaosix.qwenpawmobile
```

安装失败先查设备类型、签名和权限。重装或卸载前确认本机数据可以丢弃。服务端会话不因卸载自动删除。

### 3.4 qp-gate

只有任务需要真实端时才启动，并确认用户已授权。`start.bat` 位于桌面端源码树的
`tools/qp-gate/start.bat`。启动、改配置和检查必须在该源码树根目录执行：

```bash
tools/qp-gate/start.bat password
tools/qp-gate/start.bat config
tools/qp-gate/start.bat
tools/qp-gate/start.bat check
tools/qp-gate/start.bat discover
```

引用网关脚本时，App 仓库根目录只用于运行自检：

```bash
python ../tools/qp-gate/selftest.py
```

- `password`、`config` 都是交互操作；口令不回显。
- `discover` 用于取得本机局域网地址，不把地址发进公开文档。
- `check` 检查配置、占用和防火墙。
- 自检通过只说明基础路径可用，不说明真实上游已连通。
- 不直接编辑或提交含密码的 `gate.json`。

### 3.5 App 登录

1. 确认手机与电脑在同一可信 Wi-Fi。
2. 先尝试局域网发现；只覆盖当前 `/24` 网段。
3. 发现不到时手动填真实地址与端口。
4. 模拟器访问主机通常用 `10.0.2.2`；真机用电脑实际局域网地址。
5. 有密码模式由人输入；无密码模式可直接进入。
6. 登录后刷新会话与审批列表，再开始功能观察。

`127.0.0.1` 在手机上指手机自己。mock 凭据只用于测试，不写进报告。

### 3.6 最小联调

按顺序走：登录 → 会话列表 → 发送与停止 → 工具或审批 → 媒体 → 清理 → 后台恢复。

每步都看目标状态、失败状态和恢复状态。只看到页面不算通过。mock + 模拟器结果必须带这个标签；真实端 + 模拟器也不能写成真机通过。

## 4. 服务状态管理

以下命令在桌面端源码树执行：

| 操作 | 命令 | 注意 |
|---|---|---|
| 启动 | `tools/qp-gate/start.bat` | 仅在授权后运行 |
| 停止 | `tools/qp-gate/start.bat stop` | 先断手机，再停服务 |
| 看配置 | `tools/qp-gate/start.bat show` | 不显示密码明文 |
| 查端口 | `tools/qp-gate/start.bat check` | 先区分占用与防火墙 |
| 找电脑地址 | `tools/qp-gate/start.bat discover` | 只在本机或脱敏报告中使用 |
| 放行端口 | 管理员运行 `tools/qp-gate/start.bat firewall` | 只放行实际网关端口 |
| 移除规则 | `tools/qp-gate/start.bat firewall-remove` | 临时联调结束就执行 |

Windows 端口占用用 `netstat -ano | findstr :61700` 查 PID，再到任务管理器确认。不要直接结束不认识的进程。公司网络按单位规则处理，不自行开公网。

## 5. 故障处理

| 现象 | 先做 | 再做 |
|---|---|---|
| ArkTS 失败 | 跑 `devecocli check arkts` | 修当前文件，再跑 lint |
| lint / build 失败 | 停在当前命令 | 修根因，不用 suppress 或跳过检查掩盖 |
| hvigor 成功但测试失败 | 读 `test_result.txt` | 按第 10 节判据处理 |
| 装机签名不一致 | 核对 Profile 与 HAP | 确认数据可丢后卸载重装 |
| 扫不到电脑 | 查同网、监听与 `check` | 再查防火墙；跨网段用手动地址 |
| 登录后不更新 | 下拉刷新、切后台再回前台 | 看 401、服务状态和轮询失败计数 |
| 工具卡像卡住 | 展开卡片，看运行或等待审批 | 不重复发送，不直接判失败 |
| 媒体打不开 | 查系统选择器、资产和系统查看器 | 保留错误信息，不静默重试 |
| 清理无效 | 看分类、占用和实际释放值 | 不强删系统文件，不据此删服务端历史 |
| 页面遮挡 | 记设备、系统、宽度、键盘状态 | 转 [故障排查](09-troubleshooting.md)，真机单独复验 |

## 6. UI 取证

Local Test 不覆盖 UI。需要截图或布局树时，先确认目标是模拟器还是真机，并说明证据档位。

```bash
hdc shell uitest dumpLayout -p <设备临时路径>
hdc pull <设备临时路径> <本地临时路径>
hdc shell snapshot_display -f <设备截图路径>
hdc pull <设备截图路径> <本地截图路径>
```

取证清单：

| 节点 | 必须看到 |
|---|---|
| 登录 | 地址、模式、错误与恢复入口 |
| 首页 | 服务状态、会话列表、审批徽标 |
| 会话菜单 | 普通会话六项；主会话和进行中会话的差异 |
| 删除确认 | 写明会话目录从两端删除；App 无恢复入口，服务端转录可能保留 |
| 聊天 | 流式内容、停止、失败、引用与工具状态 |
| Markdown | 宽表、表头-only、列表、任务框、三级标题 |
| 媒体与长文 | 打开、错误、清理后重新取回 |
| 审批 | 列表与允许/拒绝后的最终状态 |

截图只留在本地临时目录。分享前裁掉账号、token、真实地址、个人路径和聊天内容。模拟器截图不能标成真机证据。本轮真机 + 真实端待安排，未跑就写“待安排”。

## 7. 安全与操作红线

- 不读取、复述或保存用户密码、token、上游密钥。
- 不把 qp-gate 直接暴露公网。远程优先 VPN 或带 TLS 的反向代理。
- 不在公开文档写真实内网地址、真实部署端口、个人路径或账号。
- 不链接内部维护资料，不提交证书、Profile、备份或敏感日志。
- 不自行批准文件、命令或媒体操作，不绕过系统权限。
- 不把删除会话当隐藏；会话目录从两端删除，App 无恢复入口，服务端转录可能保留。
- 不清全部数据、不卸载、不清理全部空间，除非用户明确授权。
- 不删除不认识的系统文件，不直接 kill 不认识的进程。
- 不把 mock + 模拟器写成真实端或真机通过。
- 不把 `BUILD SUCCESSFUL` 或 `Smoke: PASS` 写成完整验收通过。
- 不跳过 hooks，不绕过签名，不自行提交、推送或创建 PR。
- 不启动未授权的设备、网关、浏览器或外部服务。

## 8. 汇报口径

每次汇报分开写，不用“实测通过”一个词覆盖全部：

| 档位 | 写法 |
|---|---|
| 静态 | `静态已核对：<文件/行为>；未运行` |
| Local Test | `Local Test 待跑 / 通过 / 失败；依据 <test_result.txt 汇总>` |
| mock | `mock + 模拟器：<结果>；不代表真实端或真机` |
| 真实端模拟器 | `真实端 + 模拟器：<结果>；真机未验` |
| 真机 | `真机 + 真实端：待安排 / 通过 / 失败；附设备与系统版本` |

报告至少包含：

1. 改了什么，没改什么。
2. 跑了哪些命令，停在哪个档位。
3. 测试报告路径和汇总；Ignore 单独说明。
4. 设备、系统、网络、App 与桌面端版本。
5. 实际结果、失败证据、未核实点。

不要写死最终用例数，等本轮闸门报告。不要只复制终端成功行；hvigor 退出码为 0 仍可能报告失败。

## 9. App 渲染器自行适配，不要求桌面端配合

手机端已经处理这些排版，不要要求用户修改桌面端输出规则。解析有 Local Test 覆盖，真机 UI 仍未验证。

| 项目 | App 行为 | 代码入口 |
|---|---|---|
| 宽表堆叠 | 非 XS 桶超过 4 列、XS 桶超过 3 列且已有数据行时，第一列作卡片标题，其余列显示“表头 + 值” | `Markdown.ets`、`MarkdownView.ets` |
| XS 网格阈值 | XS 桶最多 3 列；其他桶最多 4 列 | `MarkdownView.ets` |
| 表头-only | 只有表头时仍画网格表头，不画空堆叠框 | `Markdown.ets`、`MarkdownView.ets` |
| 列表缩进 | 最多两级缩进；更深层级保持文本 | `Markdown.ets`、`MarkdownView.ets` |
| 任务方框 | 使用绘制的方框，不依赖 checkbox 字形 | `MarkdownView.ets`、`Theme.ets` |
| 三级标题 | 一级最大；二、三级使用副标题档；四级及以下保持正文加粗 | `MarkdownView.ets` |

含表格的消息使用最大气泡宽度，当前为 `82%`，见 `Theme.ets:130`。

2026-10-23 模拟器实测基线：气泡正文约 `258vp`，`15fp` 正文约 `17` 个汉字一行，代码约 `29` 个半角字符一行。只用于对照旧版，不是当前真机结论。

边界：

- 解析器对超过 12 列的表保留原文。
- 链接只显示标签，图片语法不渲染。
- Local Test 覆盖解析和状态，不覆盖 UI 渲染。
- 宽表、表头-only、列表、任务框和标题仍需目标真机观察。

## 10. 代码改动后的交付闸门

完整闸门按固定顺序执行，失败就停：

| 顺序 | 命令 | 通过判据 |
|---|---|---|
| 1 | `devecocli check arkts` | 无未处理错误 |
| 2 | `devecocli check lint entry/src/main/ets` | 无 lint 错误 |
| 3 | `devecocli build` | HAP 生成成功 |
| 4 | 仅颜色变更：`python ../tools/contrast_check.py` | token 对全部满足阈值 |
| 5 | `python ../tools/doc_line_check.py` | 退出码 0，无引用问题 |

`contrast_check.py` 和 `doc_line_check.py` 实际在 App 仓库上一级；先确认布局，不把 `tools` 复制进 App 仓库。

### Local Test 另跑

仓库没有本地构建包装脚本。Local Test 使用 DevEco Studio 内置 hvigor。
在 App 仓库根目录执行下面的通用命令，不写个人绝对路径：

```bash
hvigor test -p module=entry -p coverage=false --no-daemon
```

**hvigor 退出码为 0 不代表报告全绿。** 必须读取：

```text
<App仓库>/entry/.test/default/intermediates/test/coverage_data/test_result.txt
```

汇总行 Failure、Error 必须为 0，Pass 大于 0；逐条 `result=` 只接受 `Success`。Ignore 单独说明原因。报告缺失或任何失败都判失败。最终用例数以本轮报告为准。

### qp-gate 改动另跑

在 App 仓库根目录运行；若已在桌面端源码树，则使用 `python tools/qp-gate/selftest.py`：

```bash
python ../tools/qp-gate/selftest.py
```

自检使用临时配置和桩上游。它不替代真实端联调，也不能证明真机通过。

交付前确认 diff 只含授权文件，确认没有敏感信息，然后汇报。是否提交、推送或创建 PR 只按用户明确指令处理。
