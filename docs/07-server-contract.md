# 07 · 服务端契约

> 结论：手机按 QwenPaw `v2.2.2-beta.4` 的移动端契约实现。所有路径相对 `{server}/api`。服务端保存共享会话、历史和全局配置；手机按当前 Agent 发请求，不把 token 放进 URL。

版本号来自当前 `Wire` / `StreamReducer` 基线。本次只核对代码，没有连接真实服务端确认版本。

## 1. 传输与鉴权

| 项目 | 契约 |
|---|---|
| JSON | UTF-8；请求和响应按 DTO 解析 |
| 鉴权头 | `Authorization: Bearer {token}` |
| Agent 头 | `X-Agent-Id: {agentId}` |
| token | 只放请求头，不放 URL、日志或错误正文 |
| GET 重试 | 仅 offline / timeout 最多重试一次；HTTP 4xx 不自动重试 |
| SSE | 单独的长连接通道，不套用普通 GET 重试 |
| 401 | 会话失效，回到登录；不自动重试旧口令 |
| 403 / 404 / 409 / 423 / 429 | 分别归一化为无权限、不存在、冲突、锁定、限流 |

`POST /auth/login` 发送 `username`、`password`、`expires_in: 0`，申请长期 token。服务端关闭鉴权时，手机保存空 token，不伪造登录态。

## 2. REST 端点

### 2.1 鉴权与会话目录

| 方法 | 路径 | 用途与约束 |
|---|---|---|
| GET | `/auth/status` | 读取鉴权状态和当前用户 |
| POST | `/auth/login` | 登录，申请长期 token |
| GET | `/agents` | 当前用户可用 Agent |
| GET | `/chats?include_app_owned=false` | 会话目录；包含归档项，排除 app-owned 项 |
| POST | `/chats` | 新建会话；发送 `name`、`session_id`，`id` 由服务端返回 |
| GET | `/chats/{id}` | 拉取完整历史 |
| PUT | `/chats/{id}` | 改标题或置顶；一次只发一个字段 |
| POST | `/chats/{id}/archive` | 归档；running 时服务端返回 409 |
| POST | `/chats/{id}/unarchive` | 取消归档 |
| DELETE | `/chats/{id}` | 删除服务端目录项；手机同时丢弃本地 store、草稿和主会话指针 |

删除接口是否保留服务端转录，本仓库无法验证。公开文档不承诺“可以找回”或“一定不可找回”。

会话 `PUT` 只接受可选 `name`、`pinned`。省略字段表示不修改，不能把省略写成 `null`；没有 `group_id` 契约。

目录接口的 `status` 是实时运行态。改名、置顶、归档响应里的状态可能滞后，手机合并时保留目录当前状态。运行中的会话不出归档、删除菜单。

### 2.2 消息、停止与附件

| 方法 | 路径 | 用途与约束 |
|---|---|---|
| POST | `/console/chat` | 发送 `AgentRequest`，返回 SSE |
| POST | `/console/chat/stop?chat_id={id}` | 停止运行中的轮次；无请求体 |
| POST | `/console/upload` | multipart 上传；返回 `url`、`file_name`、`size` |
| GET | `/files/preview/{path}` | 按服务端存储路径取字节；路径逐段编码 |

上传响应的 `url` 是服务端存储路径，不是手机可访问的 URL。手机后续用 `/files/preview` 取字节，并带当前鉴权头。

### 2.3 审批

| 方法 | 路径 | 用途与约束 |
|---|---|---|
| GET | `/approval/list` | 待审批列表 |
| POST | `/approval/approve` | 人点击批准；只发 exact scope |
| POST | `/approval/deny` | 人点击拒绝 |

审批请求必须带 `request_id` 和审批项自己的 `root_session_id` 作为 `session_id`。批准只发 `scope: "exact"`，不发送 similar target，也不自动批准。

### 2.4 只读配置

| 方法 | 路径 | 用途与约束 |
|---|---|---|
| GET | `/workspace/commands/available` | 快捷指令列表 |
| GET | `/workspace/running-config` | 只读当前审批级别；不 PUT 整份配置 |
| GET | `/loops` | loop 目录 |
| GET | `/loops/status?chat_id={id}` | 当前会话 loop 状态 |
| GET | `/models` | provider / model 列表 |
| GET | `/models/active?scope=effective` | 当前生效模型和上下文窗口 |
| GET | `/settings/upload-limit` | 服务端上传上限；`0` / `null` 表示未设置 |
| GET | `/skills` | 技能列表 |
| GET | `/mcp` | MCP 客户端目录 |
| GET | `/mcp/tools/{key}` | 指定客户端工具列表 |

技能只显示 `enabled` 且 channels 覆盖 `all` 或 `console` 的项；空 channels 也按可用处理。手机通过 `/name` 使用技能，不修改技能开关。

MCP 客户端只读取 `key`、`name`、`description`、`enabled`、`transport`。工具只读取 `name`、`description`、`enabled`。`url`、headers、command、args、env、cwd、input schema 不进 DTO，也不进日志。

## 3. AgentRequest

| 字段 | 发送规则 |
|---|---|
| `input` | 用户消息数组；重连时为空数组 |
| `session_id` | 必填，当前根会话 |
| `user_id` | 有值时发送 |
| `stream` | 默认 `true` |
| `reconnect` | attach 在途运行时为 `true` |
| `request_context` | 有明确覆盖时发送；省略表示跟随桌面 |
| `model_slot_override` | 有明确覆盖时发送；省略表示跟随桌面 |

内容分片按 MIME 前缀映射：

| 附件 | content part |
|---|---|
| 文本 | `type: "text"`，`text` |
| 图片 | `type: "image"`，`image_url` |
| 视频 | `type: "video"`，`video_url` |
| 音频 | `type: "audio"`，`data: {storedPath}` |
| 文档 | `type: "file"`，`file_url`、`file_name` |

纯文本轮次不加客户端 metadata。带附件的轮次才添加 `metadata.qwenpaw_client_message_id`，用于历史回显关联。

## 4. 长文本

| 情况 | 契约 |
|---|---|
| 有生效模型窗口 | 输入上限为 `floor(effective_max_input_length / 4)` 个字符 |
| 没有窗口或窗口为 0 | 按 `8000` 字符兜底 |
| 超过输入上限 | 前 600 字符按行截断作预览，全文作为 `text/plain` 附件 |
| 引用超过 600 字符 | 同样生成预览和全文附件 |
| 用户输入的超长文本 | 发送前在 `filesDir/longtext` 保留全文 |
| 引用全文 | 只在内存中保存到发送完成 |
| 上传 | 长文本从内存直传，不先写临时文件 |

预览可能短于 600 字符：截断后若末尾不是完整行，会退回最后一个换行。全文写入失败不阻止发送，只失去本机恢复副本。

## 5. SSE

流里没有 `data: [DONE]`。结束只能看终态帧或历史。

| object / type | 含义 | 手机处理 |
|---|---|---|
| `content` / `text` | 文本块增量或完整覆盖 | 按 `(msg_id,index)` 保存；`delta=true` 追加，`delta=false` 覆盖 |
| `content` / image、video、audio、file | 媒体分片 | 更新对应媒体 ref |
| `content` / `data` | 工具参数增量 | 不显示半截 JSON；等 completed message |
| `message` / reasoning、message | 消息开始或完成 | 完成时重建该消息气泡 |
| `message` / tool call、tool output | 工具调用和结果 | 完成时生成工具卡 |
| `response` / completed、failed、cancelled | 终态 | 结束本轮，必要时重拉历史 |
| `response` / created、in_progress | 非终态 | 继续等待 |
| `replay_end` | 补帧结束，实时帧仍会跟随 | 不是终态 |
| `heartbeat` | 保活 | 不显示 |
| `turn_usage`、`progress`、`result` | 统计或进度 | 不生成气泡 |
| `rate_limited` / `error` | 服务端裁决或限流 | 不把明确错误当作普通断线反复重连 |

新发送遇到 409 时，说明同一 session 已有其他客户端在生成。手机改为 attach，不重复发送同一条消息。

重连顺序固定：先拉历史；服务端仍显示 running，再用 `input: []`、`reconnect: true` 的 `AgentRequest` attach。断线按 2、4、8 秒退避，最多三次；耗尽后进入 stale，由全局轮询决定恢复还是释放界面。queued 消息在重连中保留。

## 6. 轮询与历史一致性

| 机制 | 契约 |
|---|---|
| 周期 | 10 秒 |
| 每次读取 | 先 `/chats`，再 `/approval/list` |
| 后台 | `stop()`；已发出的请求可以完成 |
| 前台 | `resume()` 后立即刷新；运行中的 tick 合并一次 `poke()` |
| 去重 | JSON 快照相同不通知 |
| 失败 | 保留最后好快照，同时记录失败和鉴权状态 |
| 隐藏页 | 解绑页面 view 回调；忙碌 store 仍可接收在途状态 |

历史读取使用单飞 Promise、`historyTicket` 和 `liveRevision`。同一 liveRevision 共享一次请求；发送、流式帧或终态变化会使旧请求失效。

只有 ticket 和 revision 都仍有效的回包可以发布。旧回包和旧错误晚到也不能覆盖流式新状态。历史替换保留 queued、通知和未送达消息。

## 7. 上传与附件

| 项目 | 当前边界 |
|---|---|
| 协议 | multipart/form-data，字段名 `file` |
| 选择数量 | 单次最多 4 个 |
| 手机内存保护 | 单文件超过 50 MiB 在手机侧拒绝 |
| 服务端上限 | 以 `/settings/upload-limit` 为准；未设置不等于手机取消保护 |
| 文件名 | 清理引号、CR、LF 和反斜杠，避免破坏 multipart 头 |
| 已有 ref | 引用历史媒体时直接复用，不下载后重新上传 |
| 上传顺序 | 保持选择顺序，和 content parts 一一对应 |

## 8. 历史回显与兼容边界

### 8.1 发出的媒体为什么需要本机回显

当前服务端只在用户轮次含 `file` + `file_url` 时保留附件历史。单独的图片、视频、音频可能被改写成模型可见的一句说明。历史 `id` 也会按请求重新生成，不能作为跨请求身份。

手机的兼容做法：

1. 带附件发送前生成 `qwenpaw_client_message_id`。
2. 在会话偏好中保存最近的本机媒体回显。
3. 历史行带相同 cid 且没有任何服务端媒体时，补回本机缩略图和 ref。
4. 服务端已有媒体时不覆盖；电脑端发出的轮次没有该 cid，不认领。

回显只补媒体，不改写服务端那句话。

历史文本统一剥掉 `<system-reminder>`。一条消息的多个 text 分片用换行连接，不把附件说明焊进用户原句。

### 8.2 工具输出里的文件

工具交付不是普通 `file` content part。文件块序列化在 `plugin_call_output` 的 `data.output` 字符串里。

| 块 | 字段 | 手机处理 |
|---|---|---|
| `type: "text"` | `text` | 拼成工具卡说明 |
| `type: "data"` | `source.type: "url"`、`source.url` | 取服务端路径 |
| `type: "data"` | `source.type: "base64"`、`source.data`、`media_type` | 本地 `data:` URI |
| 可选 | `name` | 有名字就用；没有则按来源取叶子名或“内嵌文件” |

`name` 是否存在和字节是路径还是 base64 是两件独立的事。不能靠缺名字判断来源。无效 JSON 或不是数组时，工具卡保留原始文本。

### 8.3 文件路径边界

| 引用 | 处理 |
|---|---|
| content part 的 `file:` / `file://` | 不作为手机可取文件 |
| 工具输出 `source.url` 的 `file://` | 剥掉 scheme，再走预览端点 |
| 裸服务端存储路径 | 保留；反斜杠转斜杠、去前导斜杠、丢 `.` / `..`、逐段编码 |
| 显示文件名 | 可以只显示叶子或最后两段 |
| 实际请求 URL | 不因显示截断而修改 |

内联 base64 不解码即可估算大小。它只用于当前消息展示，不进入服务端媒体缓存、引用列表或清理列表。

### 8.4 MPO 照片

历史真机 + 真实端记录显示：同一张 MPO 在手机回显气泡可解码，但模型侧 MIME 白名单未支持。手机不做转码；该兼容问题仍属于服务端管线。本次未复跑。

## 9. 验证口径

| 标记 | 含义 |
|---|---|
| 本次主机验证 | 已核对 `Wire`、DTO、API、SSE、上传、历史和轮询实现，并运行 Local Test；未连接服务端 |
| 真实端历史 | `docs/08-testing.md` 有真机 + 真实服务端记录；本次未复跑 |
| mock / 模拟器 | 只证明模拟环境和界面流程；不能证明当前服务端契约 |
| 未验证 | 当前真实服务端版本；凭据迁移和备份恢复；懒加载媒体 lease/epoch 真机压力；Markdown 真机排版；MPO 当前状态 |

本轮 host-side Local Test 已执行，结果以 `test_result.txt` 为准。它不证明当前真实服务端或真机通过。
