# Poker Mirror (`poker-mirror`)

**English** | [简体中文](README.zh-CN.md)

A local macOS toolkit that reads and plays the iOS Texas Hold'em app (**《Poker!》**) through **iPhone Mirroring** using **ScreenCaptureKit**, **Vision OCR**, card template matching, and a Python **Monte Carlo equity + exploitative EV bot**.

All screen capture, OCR, hand evaluation, equity simulation, action execution, and SQLite hand-history logging run **100% locally** on your Mac.

> [!IMPORTANT]
> **Target App Language**: Currently supports the **Simplified Chinese UI** of iOS *Poker!* only. Card ranks/suits use language-independent template matching, while table headers, action buttons, and settlement banners match Chinese OCR labels (`德州扑克`, `发牌`, `弃牌`, `过牌`, `跟注`, `下注`, `加注`, `底池`, `你赢了`, etc.). Supporting the English UI only requires mapping those UI strings in `PokerMirror.swift`, `poker_bot.py`, and `strategy.py`.

---

## Features

- **Native macOS Table Reader & Actuator (`PokerMirror.swift`)**: Captures the iPhone Mirroring window via ScreenCaptureKit, recognizes hole cards, community cards, pot, 5-digit+ chip stacks, opponent actions/amounts, and turn state as structured JSON, and clicks `deal` / `fold` / `check` / `call` / `bet` / `raise`.
- **Automatic Interstitial Ad Recovery**: Detects full-screen ads or occluded tables, switches to the iOS App Switcher, relaunches *Poker!* via Spotlight, and resumes play (`--recover` / `--watch --skip-ads`).
- **Wager Verification & All-In Safety Guard**: Verifies bet/raise slider and preset amounts before confirming, aborts if a preset unexpectedly triggers all-in, and lets the bot automatically downgrade (`pot → half → min → call`).
- **Monte Carlo Equity & Exploitative EV Bot (`poker_bot.py`)**: Exact 7-card Texas Hold'em evaluator, opponent range-conditioned Monte Carlo equity simulator, and EV-maximizing decision engine with `probe` (data collection) and `exploit` (value-maximizing) modes.
- **SQLite Telemetry & Strategy Profiler (`History.swift`, `strategy.py`, `analyze_ai.py`)**: Persists every observation, action intent, and outcome into `poker-output/history.sqlite` and summarizes opponent frequencies, bet sizing tells, and showdown distributions by street.

---

## Repository Structure

| File | Description |
| --- | --- |
| `run.sh` | Compiles and invokes the Swift binary (`PokerMirror.swift` + `History.swift`), or runs `--strategy` |
| `PokerMirror.swift` | ScreenCaptureKit capture, card template matching, Vision OCR, UI clicking, wager verification, ad recovery |
| `History.swift` | Persists raw table observations and confirmed actions into SQLite |
| `poker_bot.py` | Automated Texas Hold'em bot with exact hand evaluator, range-based Monte Carlo equity, and EV solver |
| `strategy.py` | Rebuilds queryable `hands` and `decisions` tables in `history.sqlite` and prints street-by-street stats |
| `analyze_ai.py` | Analyzes opponent bet sizes, fold/call/raise responses, and showdown hand-strength distributions |
| `AI_STRATEGY_NOTES.md` | Empirical opponent profiling and exploitative strategy notes (Chinese) |

---

## Requirements & Permissions

- **macOS 15+** with Xcode Command Line Tools, **Python 3**, and **iPhone Mirroring** connected to an iPhone running Simplified Chinese *Poker!*.
- Grant these two permissions to your terminal/IDE in **System Settings → Privacy & Security**:
  1. **Screen & System Audio Recording** (restart the terminal/IDE after granting).
  2. **Accessibility** (required to send clicks and drags to iPhone Mirroring).

Verify setup:

```sh
./run.sh --probe
# Expected: screen=true input=true mirror=1
```

---

## Quick Start

### 1. Read Live Table State

```sh
# Single snapshot to JSON
./run.sh --once

# Continuous watcher (with optional ad recovery)
./run.sh --watch --skip-ads
```

### 2. Execute Actions via CLI

```sh
# Deal a new hand
./run.sh --act deal

# Read state and act (fold / check / call)
state=$(./run.sh --once)
./run.sh --act call "$state"

# Bet (postflop when facing no bet) or Raise (preflop / facing a bet)
# Supports presets: min, half, pot, or exact integer chips
./run.sh --act bet half "$state"
./run.sh --act raise pot "$state"
```

### 3. Run the Automated EV Bot

```sh
# Run evaluator self-test
python3 poker_bot.py --test

# Probe mode (collect opponent behavior data)
python3 poker_bot.py --hands 10 --mode probe

# Exploit mode (EV-maximizing play against profiled AI tendencies)
python3 poker_bot.py --hands 20 --mode exploit
```

### 4. Inspect Opponent Stats & SQLite History

```sh
# Rebuild SQLite summaries and print opponent profile
./run.sh --strategy

# Print showdown hand-strength breakdown by bet size
python3 analyze_ai.py
```

All runtime logs, screenshots, and SQLite databases are saved under `poker-output/` (excluded via `.gitignore`).

---

## Device Calibration

If your iPhone Mirroring window size or icon layout differs from the default `670×1478` calibration:

```sh
# Open Spotlight (⌘3) in iPhone Mirroring and calibrate the app icon
./run.sh --learn-icon 128 317 104 --spotlight

# Open App Switcher (⌘2) and calibrate the rightmost Poker! card icon
./run.sh --learn-switcher 561 239
```

---

## Disclaimer

This project is intended solely for local learning and research in macOS ScreenCaptureKit/Vision automation and Texas Hold'em probability/EV modeling against offline AI opponents.
