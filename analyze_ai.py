#!/usr/bin/env python3
"""Comprehensive opponent strategy analyzer across legacy logs, SQLite, and live bot sessions."""

import json
import sqlite3
from collections import Counter, defaultdict
from pathlib import Path

from poker_bot import HAND_NAMES, eval_best, parse_card

PROJECT = Path(__file__).resolve().parent
OUTPUT = PROJECT / "poker-output"


def classify_hand_on_board(cards_raw, board_raw):
    cards = [parse_card(c) for c in (cards_raw or [])]
    board = [parse_card(c) for c in (board_raw or [])]
    if len(cards) != 2 or any(c is None for c in cards) or len(board) < 3 or any(c is None for c in board):
        return None
    score = eval_best(cards + board)
    cat = HAND_NAMES[score[0]]
    # Check if one pair is top pair / pocket overpair / lower pair / board pair
    if score[0] == 1:
        board_ranks = sorted((c[0] for c in board), reverse=True)
        pair_rank = score[1]
        in_hand = sum(1 for c in cards if c[0] == pair_rank)
        if in_hand == 0:
            return "公共牌一对(高牌)"
        if in_hand == 2 and pair_rank > board_ranks[0]:
            return "超对"
        if pair_rank == board_ranks[0]:
            return "顶对"
        if len(board_ranks) >= 2 and pair_rank == board_ranks[1]:
            return "中对"
        return "底对/小对"
    return cat


def analyze_legacy():
    path = OUTPUT / "strategy.jsonl"
    if not path.exists():
        return
    print("=== 1. 历史手牌 (strategy.jsonl) ===")
    total = 0
    showdowns = []
    bet_sizes_by_cat = defaultdict(Counter)
    for line in path.read_text().splitlines():
        if not line.strip():
            continue
        r = json.loads(line)
        if not r.get("hand"):
            continue
        total += 1
        opp = r.get("opponent") or r.get("opponentCards") or r.get("computerCards")
        board = r.get("board") or []
        actions = r.get("actions") or []
        # Look for showdown info
        if opp and len(opp) == 2 and all("?" not in str(c) for c in opp):
            cat = classify_hand_on_board(opp, board)
            # Find max bet ratio by computer in this hand
            max_ratio = None
            comp_bets = []
            for a in actions:
                if not isinstance(a, dict):
                    continue
                if a.get("computer") in ("下注", "加注", "全下"):
                    pot = a.get("pot")
                    amt = a.get("computerAmount") or a.get("opponentAmount")
                    if pot and amt and pot > amt:
                        ratio = round(100 * amt / (pot - amt))
                        comp_bets.append((a.get("street"), a.get("computer"), f"{ratio}%"))
                        max_ratio = max(max_ratio or 0, ratio)
                    else:
                        comp_bets.append((a.get("street"), a.get("computer"), "?"))
            showdowns.append((opp, board, cat, comp_bets, r.get("result")))
            if cat:
                bucket = "未下注/被动" if max_ratio is None else (">=90%满池" if max_ratio >= 90 else "约50%半池")
                bet_sizes_by_cat[bucket][cat] += 1

    print(f"总手数: {total} | 完整亮牌样本: {len(showdowns)}")
    for bucket, cnt in bet_sizes_by_cat.items():
        print(f"  电脑[{bucket}]亮牌分布: " + "，".join(f"{k} {v}" for k, v in cnt.most_common()))


def analyze_bot_session():
    path = OUTPUT / "bot_session.jsonl"
    if not path.exists():
        print("\n暂无 bot_session.jsonl")
        return
    print("\n=== 2. 本次自动对局实测 (bot_session.jsonl) ===")
    records = [json.loads(l) for l in path.read_text().splitlines() if l.strip()]
    by_mode = defaultdict(list)
    for r in records:
        by_mode[r.get("mode", "unknown")].append(r)

    for mode, hands in by_mode.items():
        print(f"\n--- 模式: {mode} (共 {len(hands)} 手) ---")
        pf_opp = Counter()
        post_opp_by_street = defaultdict(Counter)
        bet_ratios = Counter()
        vs_our_bet = Counter()
        vs_our_raise = Counter()
        showdown_by_line = defaultdict(Counter)

        for h in hands:
            acts = h.get("actions", [])
            opp_cards = h.get("opponent_cards")
            board = h.get("end_board", [])
            opp_bet_buckets = []

            for idx, a in enumerate(acts):
                st = a.get("street")
                oa = a.get("oppAction") or "无"
                oamt = a.get("oppAmount")
                pot = a.get("pot")
                to_call = a.get("toCall") or 0
                my_act = a.get("action")

                if st == "翻前":
                    pf_opp[oa] += 1
                else:
                    post_opp_by_street[st][oa] += 1
                    if oa in ("下注", "加注", "全下") and pot and to_call and pot > to_call:
                        ratio = round(100 * to_call / (pot - to_call))
                        if ratio >= 85:
                            b = "100%满池"
                        elif ratio >= 65:
                            b = "75%池"
                        elif ratio >= 35:
                            b = "50%半池"
                        else:
                            b = f"{ratio}%"
                        bet_ratios[b] += 1
                        opp_bet_buckets.append(b)

                # Infer opponent response to our bet/raise by looking at next action or settlement
                if my_act in ("bet", "raise"):
                    if idx + 1 < len(acts):
                        nxt = acts[idx + 1]
                        if nxt["street"] == st:
                            resp = nxt.get("oppAction") or "再加注"
                        else:
                            resp = "跟注(进入下街)"
                    else:
                        # Hand ended right after our bet/raise!
                        if opp_cards and len(opp_cards) == 2 and all("?" not in c for c in opp_cards):
                            resp = "跟注至摊牌"
                        else:
                            resp = "弃牌(结束)"
                    if my_act == "bet":
                        vs_our_bet[resp] += 1
                    else:
                        vs_our_raise[resp] += 1

            if opp_cards and len(opp_cards) == 2 and all("?" not in c for c in opp_cards):
                cat = classify_hand_on_board(opp_cards, board)
                line_label = "满池下注线" if "100%满池" in opp_bet_buckets else ("半池下注线" if opp_bet_buckets else "过牌/跟注线")
                if cat:
                    showdown_by_line[line_label][cat] += 1

        print("翻前电脑行为:", dict(pf_opp))
        for st in ("翻牌", "转牌", "河牌"):
            if post_opp_by_street[st]:
                print(f"  {st}电脑行为:", dict(post_opp_by_street[st]))
        print("电脑翻后下注尺度:", dict(bet_ratios))
        print("面对我方 bet 电脑回应:", dict(vs_our_bet))
        print("面对我方 raise 电脑回应:", dict(vs_our_raise))
        for line_label, cnt in showdown_by_line.items():
            print(f"  亮牌分布[{line_label}]:", dict(cnt))

        # Stack trajectory
        stacks = [h["end_stack"] for h in hands if h.get("end_stack") is not None]
        if stacks and hands[0].get("start_stack") is not None:
            start_s = hands[0]["start_stack"]
            end_s = stacks[-1]
            print(f"筹码变化: {start_s} -> {end_s} (净 {end_s - start_s:+d}, 约 {(end_s - start_s) / 20.0 / len(hands) * 100:+.1f} BB/100)")


if __name__ == "__main__":
    analyze_legacy()
    analyze_bot_session()
