# 03 · 装到设备上跑

> 结论：先完成 [02 · 构建与签名](02-build-and-sign.md)，确认 CLI 能识别目标设备，
> 再执行 `devecocli run`。真机与模拟器的网络地址不同；模拟器访问宿主机用
> `10.0.2.2`，不能用宿主机局域网地址或 `127.0.0.1`。

## 1. 准备设备

| 设备 | 最少准备 | 连接桌面端 |
| --- | --- | --- |
| 真机 | 开发者模式、USB 调试、数据线、有效签名 | 与电脑同一受信任局域网，推荐 qp-gate |
| 模拟器 | DevEco 模拟器实例、有效签名 | 手工填写宿主机地址 |

在**项目根目录**打开 Windows PowerShell，逐行执行：

```powershell
devecocli device list
devecocli emulator list
devecocli emulator start "<实例名>"
```

`device list` 包含已连接真机和正在运行的模拟器。多台设备同时连接时，所有设备类命令
都必须显式写 `--device "<名称或序列号>"`。

## 2. 构建、安装与启动

```powershell
devecocli run --device "<序列号>"
```

该命令完成构建、安装、启动和冒烟检查。更换签名证书后安装失败时，再单独执行下面一条；
它会卸载现有应用，不是常规重装命令。

```powershell
devecocli run --device "<序列号>" --uninstall
```

冒烟结果：

| 输出 | 含义 |
| --- | --- |
| `Smoke: PASS` | 这轮启动检查通过；不代表桌面端联调通过 |
| `FAIL_CRASH` | 启动崩溃；按输出中的日志路径排查 |
| `FAIL_BLANK` | 未得到有效首屏；按输出中的截图路径排查 |

### 锁屏

真机锁屏时可能已经安装成功，但启动失败并报告：

```text
Error Code:10106102  device screen is locked
```

先手动解锁，再重新运行安装命令。需要唤醒屏幕时可执行：

```powershell
hdc -t "<序列号>" shell power-shell wakeup
```

锁屏密码必须由使用者输入；不要依赖固定坐标的滑动脚本，不同设备和系统的锁屏方式不同。

## 3. 登录页地址

| 路径 | 登录页填写 | 说明 |
| --- | --- | --- |
| 真机 → 同一局域网的 qp-gate | `http://<电脑局域网地址>:61700` | 推荐；也可直接扫描 |
| 模拟器 → 宿主机 qp-gate | `http://10.0.2.2:61700` | `10.0.2.2` 是模拟器中的宿主机地址 |
| 模拟器 → 显式绑定局域网地址的 CLI | `http://10.0.2.2:<端口>` | 仅在隔离、受信任网络中使用 |

安装版桌面端只监听电脑的 `127.0.0.1`，不能从手机或模拟器直连；应使用 qp-gate。
在模拟器里，`127.0.0.1` 指模拟器自身，不是宿主机。

App 默认扫描端口是 `61700`。模拟器的局域网扫描针对 `10.0.2.x`，不能发现宿主机真实
局域网服务，因此模拟器上请手工填地址。扫描不到服务不等于服务一定未启动。

连接成功后，用桌面端实际会话核对消息与附件。mock/stub 只能验证客户端流程，不能作为
真实桌面端联调通过的证据。

## 4. 界面检查

```powershell
devecocli ui screenshot --device "<序列号>" --path "$PWD\home.png"
devecocli ui layout --device "<序列号>" --mode simplified
devecocli ui click --device "<序列号>" --id "<节点 ID>"
devecocli ui dircfling up --device "<序列号>"
```

`ui layout` 只返回屏幕内节点；目标元素不在树里时，先滚动到可见位置。`ui click` 不使用
`--id` 时必须提供坐标，并会点击当前焦点或指定坐标，不能把它当作无副作用的检查命令。

折叠形态可在支持的模拟器上切换：

```powershell
devecocli emulator fold open --target "<实例名或序列号>"
devecocli emulator fold half-open --target "<实例名或序列号>"
devecocli emulator fold close --target "<实例名或序列号>"
```

真机横屏直接物理旋转设备，再截图核对宽度分桶；手机模拟器的 `rotate` 可能是空操作。
布局规则见 [06-responsive-devices.md](06-responsive-devices.md)。

## 5. 日志

把 `<bundleName>` 替换为 `AppScope/app.json5` 中当前的值；改过应用标识后，不要继续使用
仓库示例值。

```powershell
devecocli log --device "<序列号>" --bundle-name "<bundleName>" --tail 200
devecocli log --device "<序列号>" --bundle-name "<bundleName>" --crash
devecocli log --device "<序列号>" --bundle-name "<bundleName>" --level W --from 5m
```

部分真机 user 版系统会过滤 INFO 级日志。排查时先看 warning、error 和 crash；没有 INFO
输出不能直接判断进程未启动。

## 6. 边界与下一步

- 当前工程只声明 `phone`、`tablet`；不要据此推断其他设备或平台能力。
- 模拟器通过不等于真机通过；客户端冒烟通过不等于真实桌面端通过。
- 截图和日志结论要注明设备、系统与后端类型；未验证的机型与场景保持“未验证”。
- 网络与网关：[04-desktop-cooperation.md](04-desktop-cooperation.md)
- 故障排查：[09-troubleshooting.md](09-troubleshooting.md)
