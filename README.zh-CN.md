# Codex Monitor · 本机原生面板

一个**只读、纯本机**的 macOS 小面板，一眼看清本机 Codex 活跃对话和当前主账号的额度：每条任务正在做什么、已运行多久、按历史分布预计何时结束。独立浮窗 / 菜单栏入口，不依赖 Codex 窗口或浏览器。

![Codex Monitor 面板](docs/preview.png)

## 隐私优先

- 全部数据留在本机。辅助服务只监听 `127.0.0.1:8765`。
- 只读打开 `~/.codex/state_5.sqlite`、`~/.codex/thread_history_1.sqlite`、`~/.codex/.codex-global-state.sqlite`，增量尾读 `~/.codex/sessions/**/*.jsonl`。
- 只取事件类型、工具开始/返回、计时与简短可见进度；不显示、不上传推理正文或对话内容。
- 辅助服务不联网、无遥测。只有主账号额度功能会启动官方 Codex CLI 的 `app-server --stdio`，由 Codex 使用本机登录态向其服务端查询额度；Monitor 不读取登录令牌，也不读取 OpenCodex 等第三方工具的账号文件或缓存。

## 功能

- 打开面板后，按 `⌘F` 或点击项目筛选左侧的放大镜，可跨页搜索已加载的对话标题和项目名，忽略大小写。搜索沿用项目和「含已关闭」筛选，按 `Esc` 退出并恢复原页码。
- 每任务一行：项目、标题、当前动作、阶段计时、已运行、预计结束区间。
- 状态语义：运行中 / 等待你 / 回复已生成 / 长时间无记录 / 空闲，各有配色与倒计时行为。
- 预计时间来自已完成历史轮次分布（中位数 + P25/P75 区间），样本足够时按项目统计。
- 点任务行把 `codex://threads/<id>` 交给官方 Codex 客户端。
- 可展开详情、按项目筛选、手动刷新；短暂数据抖动不立即报错。
- 面板顶部显示官方 Codex 当前主账号的脱敏邮箱、套餐、5 小时和周额度的剩余比例及重置倒计时。额度每 60 秒在后台更新，点击账号旁的按钮可立即请求刷新；失败时保留上次成功的数据并标注「上次数据」。未登录、API Key 登录、接口不可用或未找到官方 CLI 时只提示原因，任务列表照常工作。

主账号额度依赖官方 Codex 的 `account/read` 与 `account/rateLimits/read` 接口。Monitor 自动查找已安装的官方 ChatGPT/Codex 客户端所带 CLI，再找官方 standalone CLI 和 `PATH` 中的 `codex`；请使用支持这两个接口的更新版本。账号只保存在本机服务内存中，不写入磁盘；Monitor 只展示额度，不切换账号、不消耗重置次数，也不根据百分比推断账号被封禁。

## 跟进已结束的对话

按项目筛选后，「最近完成」默认显示 5 条，点击「查看更多完成记录」每次追加 10 条。点击对话右侧的小旗子，可以把它留在「待处理」里，直到手动取消。「待处理」默认显示 3 条，手动标记的排在前面。同一对话只显示一次，重新运行时回到运行列表。

侧边标签关闭后，已结束的对话会从默认列表和自动未读待办中隐藏。点击「查看更多完成记录」可以找到带「已关闭」标记的记录。运行中的任务、手动插旗的待办和标签状态未知的对话仍按原规则显示。侧边对话按主对话的项目筛选。悬停可选择「打开主对话」或「打开此对话」，后者会单独打开原侧边对话，不会恢复分屏。

首次使用时自动纳入近 7 天的未读结果，之后起始日期固定，新的未读结果不会随时间过期。自动识别依赖 Codex 本机的已读记录。无法匹配时仍可从历史中找到对话并手动标记。旗标对应的对话 ID 和首次使用时确定的起始日期保存在应用本地偏好设置中，不会写入 Codex 数据库。

## 构建与运行

需 macOS 14+ 与 Xcode Command Line Tools（Swift）。

```bash
./app/build.sh          # 编译、组装 CodexMonitorMenu.app、ad-hoc 签名
./scripts/run-menu.sh   # 打开应用，由应用自动启动或恢复本机只读 feed
```

也可以双击 `Start.command` 或已安装的应用。应用内置后台服务，连接本机服务失败时使用已安装的 Python 3 启动服务，后台日志位于 `~/Library/Logs/Codex Monitor/server.log`。

## 测试

```bash
python3 -B -m unittest discover -s . -p 'test_*.py'
./app/test.sh
```

离屏渲染空态 / 单任务 / 多任务 / 展开 / 等待 / 离线：

```bash
app/.build/release/CodexMonitorMenu.app/Contents/MacOS/CodexMonitorMenu   --render out.png --fixture app/Tests/MonitorTests/fixtures/three-running.json
```

## 目录

- `app/Core` — 纯规则（解析、状态、ETA），无 UI。
- `app/MenuBar` — AppKit/SwiftUI 面板与菜单栏。
- `server.py`、`live.py`、`activity.py`、`project_map.py`、`notify.py`、`account_quota.py` — 本机只读 feed、主账号额度和辅助。
- `index.html` — 旧网页版，保留参考。

## 许可

MIT，见 [LICENSE](LICENSE)。
