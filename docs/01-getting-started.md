# 01 · 上手

> 最短路径：先无证书构建；装机前配置自己的签名；真机连接已安装桌面端时使用
> `../tools/qp-gate`，手机扫描默认端口 `61700`。安装版桌面端的 `8088` 不是固定端口。

## 1. 先选路线

| 目标 | 最少准备 | 下一步 |
| --- | --- | --- |
| 只验证源码能编译 | DevEco Studio、HarmonyOS API 20 SDK、`devecocli` | 执行下面的构建命令 |
| 装到真机 | 上面 + 华为开发者账号、签名材料、USB 调试 | [02 · 构建与签名](02-build-and-sign.md) |
| 连接已安装桌面端 | 电脑已运行 QwenPaw 桌面版；手机与电脑同一局域网 | 启动 qp-gate |
| 用模拟器调试 | 上面 + DevEco 模拟器 | [03 · 装到设备上跑](03-run-on-device.md) |

当前工程声明 `targetSdkVersion` 与 `compatibleSdkVersion` 均为 `6.0.0(20)`，
设备类型只声明 `phone` 和 `tablet`。

## 2. 最短路径

在**项目根目录**打开 Windows PowerShell。下文用 `$PWD` 表示该目录的绝对路径，
不写死个人目录；每条命令都可整行粘贴。`build`、`run`、`signature generate`
从当前目录定位工程，因此不要换到子目录再执行。

### 2.1 无证书构建

```powershell
devecocli check arkts --project "$PWD"
devecocli check lint "$PWD"
devecocli build
```

产物位于 `entry/build/default/outputs/default/`。没有
`external-signing-config.json` 时，本项目会构建
`entry-default-unsigned.hap`；它用于检查编译，不能代替设备安装所需的签名包。

### 2.2 配置签名并装机

签名前，先把 `AppScope/app.json5` 的 `bundleName` 换成自己有权使用的应用标识，
再生成签名材料。签名细节和安全注意事项见 [02](02-build-and-sign.md)。

```powershell
devecocli auth login
devecocli signature generate --product default
devecocli device list
devecocli run --device "<序列号>"
```

多台设备同时连接时，设备命令必须显式写 `--device`。安装成功不等于启动成功；
锁屏、签名和网络问题分别按 [03](03-run-on-device.md) 排查。

### 2.3 连接桌面端

先启动电脑上的 QwenPaw 桌面版。`start.bat` 位于桌面端源码树的
`tools/qp-gate/start.bat`，必须在该源码树根目录执行：

```powershell
& "tools/qp-gate/start.bat"
```

引用网关脚本时，App 仓库根目录只用于运行自检：

```powershell
python ../tools/qp-gate/selftest.py
```

首次运行会交互式引导设置 qp-gate 账号和口令。保持网关运行，手机与电脑接入同一
受信任局域网，在 App 登录页扫描或填写网关地址。App 默认扫描 `61700`，
手工填写不带端口的地址时也使用该端口。

| 服务 | 监听与端口 | 手机能否直连 |
| --- | --- | --- |
| 已安装桌面端 | 只监听 `127.0.0.1`；使用可复用的动态端口 | 不能，使用 qp-gate |
| qp-gate | 默认 `0.0.0.0:61700`，转发到回环桌面端 | 可以，推荐 |
| 桌面端 CLI | 回环地址，缺省端口 `8088` | 回环地址不能直连；显式暴露到局域网有安全风险 |
| mock / stub | 测试服务，常见默认端口 `8088` | 仅用于测试，不能算真实桌面端联调 |

CLI 的 `8088` 是回退端口，不是安装版桌面端的通用端口。mock 与 CLI 同时运行时，
必须给其中一方显式换用未占用端口，并在汇报中注明测的是真实桌面端还是 mock/stub。

## 3. App 的职责与边界

QwenPawMobile 是桌面端的遥控客户端，不是独立 agent 运行时。模型调用、工具执行和
会话历史仍由电脑端负责；手机负责连接、会话交互、附件和待审批项展示。

| 能力 | 边界 |
| --- | --- |
| 审批 | 同意与拒绝都必须由人点击；同意只发送 `scope=exact`，超时不自动批准 |
| 桌面端全局配置 | App 不写入；运行配置、技能、MCP、上传上限等界面只读 |
| 会话长按菜单 | 共有六类操作，按会话状态条件显示；删除会移除两端会话目录，App 无恢复入口，服务端转录可能保留 |
| 桌面端源码 | `src/qwenpaw/` 由桌面项目维护，不属于本移动项目范围 |

六类会话操作及双向同步规则见 [04 · 与桌面端协同](04-desktop-cooperation.md)。

## 4. 仓库导航与下一步

| 路径 | 内容 |
| --- | --- |
| `AppScope/` | 应用级配置与资源 |
| `entry/src/main/ets/` | ArkTS 源码 |
| `../tools/qp-gate/` | 上一级桌面端源码树中的局域网认证代理 |
| `docs/` | 公开文档 |

- 构建、签名与安装：[02-build-and-sign.md](02-build-and-sign.md)
- 真机、模拟器、界面与日志：[03-run-on-device.md](03-run-on-device.md)
- 桌面端口、网关和会话同步：[04-desktop-cooperation.md](04-desktop-cooperation.md)
- 安装后的功能说明：[10-deploy-and-use.md](10-deploy-and-use.md)
- 安全边界：[SECURITY.md](../SECURITY.md)
