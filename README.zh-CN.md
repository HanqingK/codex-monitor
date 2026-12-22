# Codex Monitor · 本机原生面板

一个**只读、纯本机**的 macOS 小面板，一眼看清本机 Codex 活跃对话：每条任务正在做什么、已运行多久、按历史分布预计何时结束。独立浮窗 / 菜单栏入口，不依赖 Codex 窗口或浏览器。

![Codex Monitor 面板](docs/preview.png)

## 隐私优先

- 全部数据留在本机。辅助服务只监听 `127.0.0.1:8765`。
- 只读打开 `~/.codex/state_5.sqlite`、`~/.codex/thread_history_1.sqlite`、`~/.codex-global-state.sqlite`，增量尾读 `~/.codex/sessions/**/*.jsonl`。
- 只取事件类型、工具开始/返回、计时与简短可见进度；不显示、不上传推理正文或对话内容。
- 无遥测；除 localhost 外无任何网络请求。

## 功能

- 每任务一行：项目、标题、当前动作、阶段计时、已运行、预计结束区间。
- 状态语义：运行中 / 等待你 / 回复已生成 / 长时间无记录 / 空闲，各有配色与倒计时行为。
- 预计时间来自已完成历史轮次分布（中位数 + P25/P75 区间），样本足够时按项目统计。
- 点任务行把 `codex://threads/<id>` 交给官方 Codex 客户端。
- 可展开详情、按项目筛选、手动刷新；短暂数据抖动不立即报错。

## 构建与运行

需 macOS 14+ 与 Xcode Command Line Tools（Swift）。

```bash
./app/build.sh          # 编译、组装 CodexMonitorMenu.app、ad-hoc 签名
./scripts/run-menu.sh   # 必要时启动本机只读 feed，再打开应用
```

或双击 `Start.command`。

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
- `server.py`、`live.py`、`activity.py`、`project_map.py`、`notify.py` — 本机只读 feed 与辅助。
- `index.html` — 旧网页版，保留参考。

## 许可

MIT，见 [LICENSE](LICENSE)。
