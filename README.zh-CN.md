# Poker Mirror (`poker-mirror`)

[English](README.md) | **简体中文**

在 macOS 上通过 **iPhone 镜像（iPhone Mirroring）** 实时读取并自动操作 iOS 中文版《Poker!》德州扑克人机牌桌的工具集。

所有截图、OCR 识别、牌型评估、蒙特卡洛胜率计算与点击操作均在**本机离线完成**，并自动将逐帧状态与对局记录写入本地 SQLite 数据库，方便复盘与策略迭代。

> [!IMPORTANT]
> **语言支持说明**：当前版本**仅支持简体中文界面**的 iOS《Poker!》（暂不支持英文界面）。原因是底层 OCR 匹配了中文标题、按钮与状态文案（如 `德州扑克`、`发牌`、`弃牌`、`过牌`、`跟注`、`下注`、`加注`、`底池`、`你赢了` 等）。如需适配英文版，需要将 [PokerMirror.swift](PokerMirror.swift)、[poker_bot.py](poker_bot.py) 和 [strategy.py](strategy.py) 中的中文关键字替换为多语言映射。

---

## 核心功能

- **本机读牌与操作（Swift + Vision OCR）**：[PokerMirror.swift](PokerMirror.swift) 通过 ScreenCaptureKit 读取 iPhone 镜像窗口，识别手牌、公共牌、底池、双方筹码（支持 5 位数及以上）、对手动作与轮次，输出标准 JSON，并支持执行 `deal` / `fold` / `check` / `call` / `bet` / `raise`。
- **自动广告恢复**：识别到插屏广告或牌桌遮挡时，自动通过 App 切换器重启游戏并恢复牌桌（`--recover` / `--watch --skip-ads`）。
- **防误触与全下保护**：下注/加注前核对面板金额；触发全下时自动中止并保存诊断截图；自动对局脚本遇到全下保护时自动降档（`pot → half → min → call`）。
- **全自动 EV 剥削引擎（Python）**：[poker_bot.py](poker_bot.py) 内置 7 选 5 精确牌型评估器、按对手行动分范围的蒙特卡洛胜率计算器与剥削型 EV 决策模型，支持 `probe`（探测采集）和 `exploit`（剥削收割）两种模式。
- **全量数据采集与策略分析**：[History.swift](History.swift) 自动将所有原始观测写入 `poker-output/history.sqlite`；[strategy.py](strategy.py) 与 [analyze_ai.py](analyze_ai.py) 可一键统计对手各街行为倾向、下注尺度分布与亮牌结构。

---

## 项目结构

| 文件 | 说明 |
| --- | --- |
| `run.sh` | 编译并启动 Swift 核心工具，或调用 `--strategy` 输出统计 |
| `PokerMirror.swift` | 镜像截屏、牌面模板匹配、Vision OCR、点击与下注执行、广告恢复 |
| `History.swift` | 将原始观测、操作意图与结果持久化写入 SQLite |
| `poker_bot.py` | 自动对局驱动，含牌型评估、蒙特卡洛范围胜率计算与 EV 决策引擎 |
| `strategy.py` | 从 `history.sqlite` 重建 `hands` / `decisions` 表并打印按街统计 |
| `analyze_ai.py` | 综合历史日志与自动对局记录，分析电脑下注尺度与亮牌分布 |
| `AI_STRATEGY_NOTES.md` | 实盘总结的人机行为习惯与克制策略笔记 |

---

## 环境要求与权限配置

- **系统要求**：macOS 15 或更新版本、Xcode Command Line Tools、Python 3、已连接 **iPhone 镜像**并打开简体中文版《Poker!》。
- **权限配置**（在「系统设置 → 隐私与安全性」中为运行脚本的终端/IDE 开启）：
  1. **屏幕与系统录音**：用于读取 iPhone 镜像画面（授权后需完全退出并重开终端）。
  2. **无障碍**：用于向 iPhone 镜像窗口发送点击与拖动事件。

验证权限与镜像连接：

```sh
./run.sh --probe
# 正常输出应为：screen=true input=true mirror=1
```

---

## 快速开始

### 1. 读取实时牌桌状态

```sh
# 单次读取当前牌桌 JSON
./run.sh --once

# 连续监听牌桌变化（可选自动跳过插屏广告）
./run.sh --watch --skip-ads
```

### 2. 手动通过脚本执行动作

```sh
# 发牌
./run.sh --act deal

# 读取当前状态并执行操作（fold / check / call）
state=$(./run.sh --once)
./run.sh --act call "$state"

# 下注（无人下注时用 bet）或加注（翻前或面对下注时用 raise）
# 金额支持 min / half / pot 或正整数
./run.sh --act bet half "$state"
./run.sh --act raise pot "$state"
```

### 3. 启动自动对局引擎

```sh
# 自检牌型评估器
python3 poker_bot.py --test

# 探测模式（用于采集对手数据）
python3 poker_bot.py --hands 10 --mode probe

# 剥削模式（基于 EV 模型与对手习惯自动对局）
python3 poker_bot.py --hands 20 --mode exploit
```

### 4. 查看对手策略统计与 SQLite 数据

```sh
# 刷新 history.sqlite 汇总表并打印统计
./run.sh --strategy

# 分析下注尺度与亮牌分布
python3 analyze_ai.py
```

所有运行日志、截图与数据库默认输出在 `poker-output/` 目录下（已在 `.gitignore` 中排除，不会提交到仓库）。

---

## 设备校准（如换机器或窗口分辨率变化）

若插屏广告恢复功能需要重新校准图标位置（默认坐标基于 670×1478 镜像窗口）：

```sh
# 打开 iPhone 聚焦（⌘3）后校准聚焦图标
./run.sh --learn-icon 128 317 104 --spotlight

# 打开 App 切换器（⌘2）后校准最右侧扑克图标
./run.sh --learn-switcher 561 239
```

---

## 免责声明

本项目仅供本地学习 macOS 屏幕识别（ScreenCaptureKit / Vision）、自动化测试及德州扑克概率/EV 建模研究使用，请仅用于单机人机练习场景。
