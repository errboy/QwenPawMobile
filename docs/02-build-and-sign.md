# 02 · 从源码构建与签名

> 结论：源码检查和无签名构建不需要华为账号或证书；装到设备需要有效签名。
> 真实签名材料只保存在本机，不进入公开仓库。

## 1. 环境

| 项目 | 要求 |
| --- | --- |
| DevEco Studio | 能提供 HarmonyOS API 20 SDK 与 DevEco CLI 的版本 |
| HarmonyOS SDK | 当前工程的目标与兼容版本均为 `6.0.0(20)` |
| DevEco CLI | 可执行 `devecocli`；随 DevEco Studio 提供，按 IDE 文档启用 |
| 设备安装 | 华为开发者账号、签名材料、已连接并被 CLI 识别的设备 |

安装与 SDK 配置以华为官方文档为准。也可以只在 DevEco Studio 中打开工程、构建和安装；
下文的 CLI 命令不绑定某个未经核实的 IDE 小版本。

## 2. 检查与构建

在**项目根目录**打开 Windows PowerShell。`$PWD` 自动展开为项目根目录的绝对路径；
每条命令整行执行。`build`、`run`、`signature generate` 都从当前目录定位工程。

```powershell
devecocli check arkts --project "$PWD"
devecocli check lint "$PWD"
devecocli build
```

产物位于 `entry/build/default/outputs/default/`。首次构建会生成 `oh_modules/`、
`.hvigor/` 和 `entry/build/`，这些目录不提交。`oh-package.json5` 只声明测试期
devDependencies，没有第三方运行时依赖。

### 签名配置的三种状态

| 本机状态 | 构建行为 |
| --- | --- |
| 没有 `external-signing-config.json` | 清空签名配置，产出 `entry-default-unsigned.hap` |
| 文件存在且为有效严格 JSON | 用其中的 `signingConfigs` 覆盖构建配置，产出签名包 |
| 文件存在但不是有效 JSON | `JSON.parse` 失败，构建停止 |

未签名包用于验证编译，不能替代设备安装所需的签名包。

## 3. 配置自己的签名

### 3.1 先改应用标识

签名前修改 `AppScope/app.json5`：

- `bundleName` 必须换成自己有权使用的应用标识。
- 核对 `vendor`。
- 核对 `AppScope/resources/base/element/string.json` 中 `app_name` 对应的显示名。

仓库中的标识只是示例。自动签名材料与账号、应用标识和设备绑定，不要照用他人的标识。

### 3.2 生成并外置材料

```powershell
devecocli auth login
devecocli signature generate --product default
```

也可以在 DevEco Studio 的 Project Structure → Signing Configs 中配置自动签名。

`devecocli signature generate` 会把真实 `signingConfigs` **写回**
`build-profile.json5`。随后必须：

1. 把生成出来的整个 `signingConfigs` 复制到同目录的 `external-signing-config.json`。
2. 把 `build-profile.json5` 恢复为仓库中的空占位配置。
3. 确认签名文件已被 Git 忽略，且不会进入提交。

`external-signing-config.json` 必须是严格 JSON：不能有注释或尾逗号。
`external-signing-config.example.json` 只说明字段形状，不是可用配置；不要手写路径和口令，
也不要把真实材料提交到公开仓库。

## 4. 安装与运行

```powershell
devecocli device list
devecocli run --device "<序列号>"
```

`devecocli run` 会构建、安装、启动并做冒烟检查。多台设备同时连接时必须显式指定
`--device`。更换签名证书后若安装失败，再单独执行下面一条，移除旧应用后重装；
该操作会卸载现有应用，不要把它当常规重装命令。

```powershell
devecocli run --device "<序列号>" --uninstall
```

冒烟输出 `Smoke: PASS` 只表示这轮启动检查通过，不等于真实桌面端联调通过。
设备、模拟器和日志排查见 [03-run-on-device.md](03-run-on-device.md)。

## 5. 改动后的重试

| 改动 | 默认做法 |
| --- | --- |
| ArkTS 源码 | 先跑 ArkTS 检查，再执行 `devecocli run` |
| 资源、`module.json5` 或构建配置 | 全量构建并重装 |
| 需要快速迭代 | 可按 CLI 帮助使用受支持的 hot reload / quickfix；是否可用取决于改动类型与签名状态 |

`--skip-build` 会部署已有产物；源码或资源改动后使用它，看到的是旧包。

## 6. 边界与下一步

- 签名材料、本机口令和真实证书路径不写入公开文档或提交。
- 构建、安装和冒烟结果必须注明设备与环境；未执行验证时不要写成“已通过”。
- mock/stub 通过不代表真实桌面端通过。
- 装机后的网络与设备操作见 [03](03-run-on-device.md)，桌面端口与网关见
  [04](04-desktop-cooperation.md)。
