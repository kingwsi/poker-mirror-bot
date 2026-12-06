#!/usr/bin/env python3
"""
Script-driven Texas Hold'em player & EV engine for poker-mirror.
Calls ./run.sh directly (never reads screenshots directly) to play fast hands,
log detailed telemetry, and apply Monte Carlo equity + exploitative EV math.
"""

import argparse
import itertools
import json
import random
import subprocess
import sys
import time
from collections import Counter
from pathlib import Path

PROJECT = Path(__file__).resolve().parent
RUN_SH = str(PROJECT / "run.sh")
LOG_PATH = PROJECT / "poker-output" / "bot_session.jsonl"

RANKS = "23456789TJQKA"
SUITS = "♠♥♦♣"
RANK_TO_VAL = {r: i + 2 for i, r in enumerate(RANKS)}
VAL_TO_RANK = {v: r for r, v in RANK_TO_VAL.items()}


def parse_card(card_str: str):
    """Parse card string like '10♦', 'A♠', '9♥', 'K♣' -> (rank_val 2..14, suit)."""
    if not card_str or "?" in card_str:
        return None
    s = card_str.strip()
    suit = s[-1]
    if suit not in SUITS:
        return None
    rank_part = s[:-1].upper()
    if rank_part == "10":
        rank_part = "T"
    if rank_part not in RANK_TO_VAL:
        return None
    return (RANK_TO_VAL[rank_part], suit)


FULL_DECK = [(r, s) for r in range(2, 15) for s in SUITS]


def eval_5(cards):
    """Evaluate exact 5-card poker hand. Higher tuple = stronger hand."""
    ranks = sorted((c[0] for c in cards), reverse=True)
    suits = [c[1] for c in cards]
    is_flush = len(set(suits)) == 1

    # Straight check (including A-5-4-3-2 wheel)
    unique_ranks = sorted(set(ranks), reverse=True)
    is_straight = False
    straight_high = 0
    if len(unique_ranks) == 5:
        if unique_ranks[0] - unique_ranks[4] == 4:
            is_straight = True
            straight_high = unique_ranks[0]
        elif unique_ranks == [14, 5, 4, 3, 2]:
            is_straight = True
            straight_high = 5

    if is_straight and is_flush:
        return (8, straight_high)

    counts = Counter(ranks)
    # Sort by (count desc, rank desc)
    grouped = sorted(counts.items(), key=lambda x: (x[1], x[0]), reverse=True)
    freq = [g[1] for g in grouped]
    ordered_ranks = [g[0] for g in grouped]

    if freq == [4, 1]:
        return (7, ordered_ranks[0], ordered_ranks[1])
    if freq == [3, 2]:
        return (6, ordered_ranks[0], ordered_ranks[1])
    if is_flush:
        return (5, *ranks)
    if is_straight:
        return (4, straight_high)
    if freq == [3, 1, 1]:
        return (3, ordered_ranks[0], ordered_ranks[1], ordered_ranks[2])
    if freq == [2, 2, 1]:
        return (2, ordered_ranks[0], ordered_ranks[1], ordered_ranks[2])
    if freq == [2, 1, 1, 1]:
        return (1, ordered_ranks[0], ordered_ranks[1], ordered_ranks[2], ordered_ranks[3])
    return (0, *ranks)


def eval_best(cards):
    """Best 5-card hand from 5, 6, or 7 cards."""
    if len(cards) < 5:
        return None
    if len(cards) == 5:
        return eval_5(cards)
    best = None
    for comb in itertools.combinations(cards, 5):
        score = eval_5(comb)
        if best is None or score > best:
            best = score
    return best


HAND_NAMES = {
    0: "高牌",
    1: "一对",
    2: "两对",
    3: "三条",
    4: "顺子",
    5: "同花",
    6: "葫芦",
    7: "四条",
    8: "同花顺",
}


def preflop_strength(c1, c2):
    """
    Heads-up preflop hand strength score (0.0 to 1.0) using Chen-like + HU equity approximation.
    Returns approximate HU equity vs random hand.
    """
    r1, s1 = c1
    r2, s2 = c2
    hi, lo = max(r1, r2), min(r1, r2)
    suited = s1 == s2
    pair = hi == lo

    if pair:
        # 22 ~ 0.50, AA ~ 0.85
        return 0.49 + (hi - 2) * (0.36 / 12.0)

    # High card base
    score = 0.28 + (hi - 2) * 0.020 + (lo - 2) * 0.011
    if suited:
        score += 0.032
    gap = hi - lo
    if gap == 1:
        score += 0.022
    elif gap == 2:
        score += 0.012
    elif gap == 3:
        score += 0.004
    if hi == 14 and lo <= 5:  # wheel ace bonus
        score += 0.012
    return min(max(score, 0.30), 0.70)


def hand_vs_range_equity(hand, board, opp_range_profile="any", iters=600):
    """
    Estimate hero equity (win + 0.5*tie) against an empirically calibrated AI range profile:
      - 'any': uniform random remaining 2 cards
      - 'check': capped passive range (AI bets monsters 100% pot, checks weak/medium hands)
      - 'half_bet': wide value + draws + A/K high (middle/bottom pair, draws, high card)
      - 'pot_bet': heavily value-weighted range (~80% two-pair+ / strong top pair, ~20% weaker)
      - 'raise': tight preflop/postflop raising range (top ~20% preflop, strong made hands postflop)
    """
    known = set(hand) | set(board)
    deck = [c for c in FULL_DECK if c not in known]
    need_board = 5 - len(board)

    wins = 0.0
    valid = 0

    for _ in range(iters):
        if opp_range_profile == "pot_bet" and len(board) >= 3:
            opp = None
            board_ranks = sorted((c[0] for c in board), reverse=True)
            for _try in range(10):
                cand = random.sample(deck, 2)
                cand_score = eval_best(cand + board)
                # Empirically 80% of AI's 100% pot bets are 2-pair+, 10% top pair, 10% bluff
                is_monster = cand_score[0] >= 2
                is_top_pair = (
                    cand_score[0] == 1
                    and cand_score[1] >= board_ranks[0]
                    and (cand[0][0] == cand_score[1] or cand[1][0] == cand_score[1])
                )
                if is_monster or (is_top_pair and random.random() < 0.45) or random.random() < 0.08:
                    opp = cand
                    break
            if opp is None:
                opp = random.sample(deck, 2)
        elif opp_range_profile == "raise" and len(board) >= 3:
            opp = None
            board_ranks = sorted((c[0] for c in board), reverse=True)
            for _try in range(8):
                cand = random.sample(deck, 2)
                cand_score = eval_best(cand + board)
                is_strong = cand_score[0] >= 2 or (
                    cand_score[0] == 1
                    and cand_score[1] >= board_ranks[0]
                    and (cand[0][0] == cand_score[1] or cand[1][0] == cand_score[1])
                )
                if is_strong or random.random() < 0.12:
                    opp = cand
                    break
            if opp is None:
                opp = random.sample(deck, 2)
        elif opp_range_profile == "half_bet" and len(board) >= 3:
            opp = None
            for _try in range(4):
                cand = random.sample(deck, 2)
                cand_score = eval_best(cand + board)
                if cand_score[0] >= 1 or max(cand[0][0], cand[1][0]) >= 13 or random.random() < 0.35:
                    opp = cand
                    break
            if opp is None:
                opp = random.sample(deck, 2)
        elif opp_range_profile == "check" and len(board) >= 3:
            # AI bets two-pair+ most of the time, so its check range is capped (fewer monsters)
            opp = None
            for _try in range(3):
                cand = random.sample(deck, 2)
                cand_score = eval_best(cand + board)
                if cand_score[0] <= 1 or random.random() < 0.30:
                    opp = cand
                    break
            if opp is None:
                opp = random.sample(deck, 2)
        elif opp_range_profile == "raise" and len(board) == 0:
            # Empirically AI raises top ~20% preflop (pairs 66+, broadways, strong aces)
            opp = None
            for _try in range(8):
                cand = random.sample(deck, 2)
                if preflop_strength(cand[0], cand[1]) >= 0.56 or random.random() < 0.08:
                    opp = cand
                    break
            if opp is None:
                opp = random.sample(deck, 2)
        else:
            opp = random.sample(deck, 2)

        if need_board > 0:
            rem = [c for c in deck if c not in opp]
            runout = random.sample(rem, need_board)
            full_board = board + runout
        else:
            full_board = board

        hero_score = eval_best(hand + full_board)
        opp_score = eval_best(opp + full_board)
        if hero_score > opp_score:
            wins += 1.0
        elif hero_score == opp_score:
            wins += 0.5
        valid += 1

    return wins / max(valid, 1)


def has_strong_draw(hand, board):
    """Detect flush draw or open-ended straight draw on flop/turn."""
    if len(board) not in (3, 4):
        return False
    all_cards = hand + board
    suit_counts = Counter(c[1] for c in all_cards)
    if max(suit_counts.values()) == 4:
        # Ensure at least one hole card contributes to the flush draw
        flush_suit = max(suit_counts.items(), key=lambda x: x[1])[0]
        if any(c[1] == flush_suit for c in hand):
            return True
    # Open-ended straight draw check
    ranks = set(c[0] for c in all_cards)
    if 14 in ranks:
        ranks.add(1)
    for start in range(1, 11):
        window = set(range(start, start + 4))
        if window.issubset(ranks):
            # Check hole card contributes
            h_ranks = set(c[0] for c in hand)
            if 14 in h_ranks:
                h_ranks.add(1)
            if h_ranks & window:
                return True
    return False


def parse_json_from_output(stdout: str):
    """Extract the last JSON object line from run.sh output."""
    for line in reversed(stdout.strip().splitlines()):
        line = line.strip()
        if line.startswith("{") and line.endswith("}"):
            return json.loads(line)
    return None


def call_run(args, timeout=45):
    """Run ./run.sh with given args and return (returncode, state_dict_or_None, stdout, stderr)."""
    cmd = [RUN_SH] + args
    proc = subprocess.run(cmd, capture_output=True, text=True, timeout=timeout)
    state = parse_json_from_output(proc.stdout)
    return proc.returncode, state, proc.stdout, proc.stderr


def read_state_with_recovery(max_retries=3):
    """Read current table state via --once, automatically recovering from ads if needed."""
    for attempt in range(max_retries):
        rc, state, out, err = call_run(["--once"])
        if rc == 0 and state is not None:
            return state
        combined = (out + "\n" + err).strip()
        if "插屏" in combined or "稳定牌桌" in combined or "看不到" in combined:
            print(f"  [recover] {combined.splitlines()[-1] if combined else 'unknown'} -> running --recover", flush=True)
            call_run(["--recover"], timeout=60)
            time.sleep(1.5)
        else:
            time.sleep(1.0)
    return None


def act_on_state(action: str, size: str, state: dict):
    """Execute --act and return new state (or None on error). Auto-downgrades if preset triggers all-in guard."""
    state_json = json.dumps(state, ensure_ascii=False, separators=(",", ":"))
    fallbacks = []
    if action in ("bet", "raise"):
        order = ["pot", "half", "min"]
        start = order.index(size) if size in order else 0
        for sz in order[start:]:
            fallbacks.append((action, sz))
        fallbacks.append(("call" if state.get("toCall") else "check", ""))
    else:
        fallbacks.append((action, size))

    for act, sz in fallbacks:
        args = ["--act", act, sz, state_json] if act in ("bet", "raise") else ["--act", act, state_json]
        rc, new_state, out, err = call_run(args, timeout=45)
        if rc == 0 and new_state is not None:
            return new_state
        msg = (err or out).strip()
        print(f"  [act_warn] action={act} size={sz} rc={rc} err={msg[:160]}", flush=True)
        if "全下" in msg:
            print(f"  [downgrade] {act} {sz} 会触发全下保护，自动降档重试...", flush=True)
            # Re-read state in case cancel changed nothing
            refreshed = read_state_with_recovery(max_retries=2)
            if refreshed is not None:
                state = refreshed
                state_json = json.dumps(state, ensure_ascii=False, separators=(",", ":"))
            continue
        break
    return read_state_with_recovery(max_retries=2)


def decide_action(state: dict, mode: str = "probe", hand_ctx: dict = None):
    """
    Choose (action, size, reason) given current State JSON.
    action in {'fold', 'check', 'call', 'bet', 'raise'}
    size in {'', 'min', 'half', 'pot'}
    """
    street = state.get("street", "")
    hand_raw = state.get("hand", [])
    board_raw = state.get("board", [])
    pot = state.get("pot") or 30
    stack = state.get("stack") or 1000
    to_call = state.get("toCall") or 0
    opp_act = state.get("opponentAction") or ""
    opp_amt = state.get("opponentAmount") or 0

    hand = [parse_card(c) for c in hand_raw]
    board = [parse_card(c) for c in board_raw]

    if len(hand) != 2 or any(c is None for c in hand) or any(c is None for c in board):
        if to_call == 0:
            return ("check", "", "牌面未完整识别，免费过牌")
        return ("call" if to_call <= 20 else "fold", "", "牌面未完整识别，保守处理")

    # ---------------- PREFLOP ----------------
    if street == "翻前":
        pf_eq = preflop_strength(hand[0], hand[1])
        facing_raise = (to_call > 10) or (opp_act in ("加注", "全下"))

        if not facing_raise:
            # Either SB (to_call == 10, opp_act == '大盲注') or BB after SB limp (to_call == 0)
            if to_call == 0:
                # We are BB, opponent limped (AI limps ~80% of SB hands, calls raises ~85%)
                if mode == "exploit":
                    if pf_eq >= 0.57:
                        return ("raise", "pot", f"翻前BB强牌(eq≈{pf_eq:.2f})满池隔离榨取跟注站价值")
                    elif pf_eq >= 0.53:
                        return ("raise", "half", f"翻前BB中高牌(eq≈{pf_eq:.2f})半池隔离")
                    return ("check", "", f"翻前BB免费看翻牌(eq≈{pf_eq:.2f})")
                else:
                    if pf_eq >= 0.57:
                        return ("raise", "half", f"翻前BB强牌(eq≈{pf_eq:.2f})隔离加注")
                    return ("check", "", f"翻前BB过牌看翻牌(eq≈{pf_eq:.2f})")
            else:
                # We are SB (to_call == 10, getting 3:1 pot odds, AI rarely raises limps)
                if mode == "exploit":
                    if pf_eq >= 0.57:
                        return ("raise", "pot", f"翻前SB强牌(eq≈{pf_eq:.2f})满池加注造大底池")
                    elif pf_eq >= 0.53:
                        return ("raise", "half", f"翻前SB中高牌(eq≈{pf_eq:.2f})半池加注")
                    elif pf_eq >= 0.37:
                        return ("call", "", f"翻前SB低价补盲(eq≈{pf_eq:.2f})利用高隐含赔率")
                    else:
                        return ("fold", "", f"翻前SB极弱垃圾牌弃牌(eq≈{pf_eq:.2f})")
                else:
                    if pf_eq >= 0.56:
                        return ("raise", "half", f"翻前SB强牌(eq≈{pf_eq:.2f})加注")
                    elif pf_eq >= 0.42:
                        return ("call", "", f"翻前SB补盲(eq≈{pf_eq:.2f})")
                    else:
                        return ("fold", "", f"翻前SB弱牌弃牌(eq≈{pf_eq:.2f})")
        else:
            # Facing a preflop raise from opponent (AI's preflop raise range is top ~20%)
            pot_odds = to_call / (pot + to_call)
            eq = hand_vs_range_equity(hand, [], opp_range_profile="raise", iters=500)
            if mode == "exploit":
                if eq >= 0.62 and to_call < stack * 0.4:
                    return ("raise", "pot", f"翻前面对紧加注，顶强牌满池3-bet(eq={eq:.2f} vs 赔率{pot_odds:.2f})")
                elif eq >= pot_odds + 0.08:
                    return ("call", "", f"翻前+EV跟注(eq={eq:.2f} vs 赔率{pot_odds:.2f})")
                else:
                    return ("fold", "", f"翻前面对紧范围弃牌止损(eq={eq:.2f} vs 赔率{pot_odds:.2f})")
            else:
                if eq >= 0.64 and to_call < stack * 0.4:
                    return ("raise", "half", f"翻前面对加注，强牌3-bet(eq={eq:.2f} vs 赔率{pot_odds:.2f})")
                elif eq >= pot_odds + 0.04:
                    return ("call", "", f"翻前跟注加注(eq={eq:.2f} > 赔率{pot_odds:.2f})")
                else:
                    return ("fold", "", f"翻前面对加注弃牌(eq={eq:.2f} < 赔率{pot_odds:.2f})")

    # ---------------- POSTFLOP (翻牌 / 转牌 / 河牌) ----------------
    hero_score = eval_best(hand + board)
    hand_cat = HAND_NAMES[hero_score[0]]
    draw = has_strong_draw(hand, board)

    # Determine opponent range profile based on opponent's action & bet size
    bet_ratio = 0.0
    if to_call > 0 and pot > to_call:
        bet_ratio = to_call / max(pot - to_call, 1)

    # Track opponent aggression history within this hand:
    # 1) Did opponent donk-lead into us after calling our previous-street bet/raise?
    # 2) Did opponent already raise us postflop earlier in this hand? (Monsters stay monsters!)
    was_prev_aggressor = False
    opp_raised_postflop = False
    if hand_ctx:
        prev_street = "翻牌" if street == "转牌" else ("转牌" if street == "河牌" else None)
        for prev in hand_ctx.get("actions", []):
            if prev_street and prev.get("street") == prev_street and prev.get("action") in ("bet", "raise"):
                was_prev_aggressor = True
            if prev.get("street") in ("翻牌", "转牌", "河牌") and prev.get("oppAction") == "加注":
                opp_raised_postflop = True

    if to_call == 0:
        if opp_raised_postflop:
            opp_profile = "raise"
        else:
            opp_profile = "check" if opp_act == "过牌" else "any"
    elif opp_act == "加注" or opp_raised_postflop:
        opp_profile = "raise"
    elif bet_ratio >= 0.70 or opp_act == "全下" or (was_prev_aggressor and bet_ratio >= 0.45):
        opp_profile = "pot_bet"
    else:
        opp_profile = "half_bet"

    eq = hand_vs_range_equity(hand, board, opp_range_profile=opp_profile, iters=750)

    # Check if hero's hand is purely playing the board (or only holds a board-made pair with high-card kicker)
    board_score = eval_best(board) if len(board) >= 5 else None
    only_board_pair = (
        hero_score[0] == 1
        and all(c[0] != hero_score[1] for c in hand)
    )
    playing_board = (board_score is not None and hero_score == board_score) or only_board_pair

    if to_call == 0:
        # We can check or bet!
        if mode == "exploit":
            # Empirically calibrated EV model for this calling-station / passive AI:
            # - Fold equity vs half-pot ~12%, vs pot ~22%
            # - Calling range is slightly tighter than full range (~0.04 equity penalty on half, ~0.07 on pot)
            f_half, f_pot = 0.12, 0.22
            e_call_half = max(0.0, eq - 0.04)
            e_call_pot = max(0.0, eq - 0.07)
            b_half = min(0.5 * pot, stack)
            b_pot = min(1.0 * pot, stack)

            ev_check = eq * pot
            ev_half = f_half * pot + (1 - f_half) * (e_call_half * (pot + b_half) - (1 - e_call_half) * b_half)
            ev_pot = f_pot * pot + (1 - f_pot) * (e_call_pot * (pot + b_pot) - (1 - e_call_pot) * b_pot)

            # Never pure-bluff air into a calling station; only bet if EV beats check and hand has real value/draw
            # Also cap giant-pot risk with mere One Pair (pot >= 400 -> prefer half-pot or check, reserve pot-pot-pot for Two Pair+)
            allow_pot = (hero_score[0] >= 2) or (pot < 400 and not opp_raised_postflop)
            if not playing_board and allow_pot and ev_pot > ev_half + 1.0 and ev_pot > ev_check + 1.0 and eq >= 0.65:
                return ("bet", "pot", f"{street}{hand_cat}(eq={eq:.2f})满池价值 EV={ev_pot:+.0f}>半池{ev_half:+.0f}/过牌{ev_check:+.0f}")
            elif not playing_board and ev_half > ev_check + 1.0 and (eq >= 0.55 or (draw and street in ("翻牌", "转牌") and eq >= 0.45)):
                return ("bet", "half", f"{street}{hand_cat}(eq={eq:.2f})半池价值 EV={ev_half:+.0f}>过牌{ev_check:+.0f}")
            else:
                return ("check", "", f"{street}{hand_cat}(eq={eq:.2f})过牌免费摊牌/看牌 EV={ev_check:+.0f}")
        else:
            # Probe mode: solid TAG + occasional probing bets to measure AI's fold/call/raise rates
            if eq >= 0.70 and not playing_board:
                size = "pot" if street == "河牌" else "half"
                return ("bet", size, f"{street}{hand_cat}(eq={eq:.2f})价值下注")
            elif eq >= 0.56 and not playing_board:
                return ("bet", "half", f"{street}{hand_cat}(eq={eq:.2f})半池价值/探测")
            elif draw and street == "翻牌":
                return ("bet", "half", f"{street}听牌半池持续下注(eq={eq:.2f})")
            elif street == "翻牌" and opp_act == "过牌" and random.random() < 0.25:
                return ("bet", "half", f"{street}探测性半池下注测试电脑弃牌率(eq={eq:.2f})")
            else:
                return ("check", "", f"{street}{hand_cat}(eq={eq:.2f})过牌")
    else:
        # Facing a bet (to_call > 0)
        pot_odds = to_call / (pot + to_call)
        if mode == "exploit":
            # Exact EV comparison: Fold (0) vs Call vs Value-Raise
            # Note: `pot` already includes opponent's bet, so net gain on win is `pot` and net loss on lose is `to_call`.
            implied_bonus = 0.08 if (draw and street in ("翻牌", "转牌") and bet_ratio <= 0.65) else 0.0
            eff_eq = min(0.98, eq + implied_bonus)
            ev_call = eff_eq * pot - (1 - eff_eq) * to_call

            # Against AI's 100% pot bet / raise, require Two Pair+ before raising on turn/river (never stack off raising One Pair)
            raise_threshold = 0.72 if opp_profile == "half_bet" else 0.80
            can_value_raise = (hero_score[0] >= 2) or (street == "翻牌" and not opp_raised_postflop)
            if not playing_board and can_value_raise and eq >= raise_threshold and to_call < stack * 0.45:
                r_size = "pot" if eq >= 0.80 else "half"
                return ("raise", r_size, f"{street}{hand_cat}(eq={eq:.2f} vs {opp_profile})强牌反加榨取价值 EV跟={ev_call:+.0f}")
            elif ev_call > 1.0:
                return ("call", "", f"{street}{hand_cat}(eq={eq:.2f} vs 赔率{pot_odds:.2f}, {opp_profile}) +EV跟注 EV={ev_call:+.0f}")
            else:
                return ("fold", "", f"{street}{hand_cat}(eq={eq:.2f} < 赔率{pot_odds:.2f}, {opp_profile}) -EV弃牌 EV跟={ev_call:+.0f}")
        else:
            margin = 0.03
            if opp_profile == "pot_bet" and street == "河牌":
                margin = 0.05
            if eq >= 0.78 and not playing_board and to_call < stack * 0.5:
                return ("raise", "half" if street != "河牌" else "pot",
                        f"{street}{hand_cat}(eq={eq:.2f} vs 赔率{pot_odds:.2f})强牌加注取价值")
            implied_bonus = 0.06 if (draw and street in ("翻牌", "转牌") and bet_ratio <= 0.65) else 0.0
            if eq + implied_bonus >= pot_odds + margin:
                return ("call", "", f"{street}{hand_cat}(eq={eq:.2f} vs 赔率{pot_odds:.2f})跟注")
            else:
                return ("fold", "", f"{street}{hand_cat}(eq={eq:.2f} < 赔率{pot_odds:.2f})弃牌")


def is_hand_over(state: dict) -> bool:
    """Detect settlement even when opponent folded and street label wasn't updated to '结算'."""
    if state.get("street") == "结算":
        return True
    if state.get("opponentAction") == "弃牌" and state.get("pot") is None:
        return True
    return False


def play_session(num_hands: int, mode: str):
    print(f"=== 启动自动对局模式: {mode} | 目标手数: {num_hands} ===", flush=True)
    state = read_state_with_recovery()
    if state is None:
        print("错误：无法读取牌桌状态。", flush=True)
        sys.exit(1)

    initial_stack = state.get("stack")
    hands_completed = 0
    session_records = []

    while hands_completed < num_hands:
        # If at settlement, deal next hand and wait until a fresh non-settlement hand is visible
        if is_hand_over(state):
            rc, new_state, out, err = call_run(["--act", "deal"], timeout=60)
            if rc != 0 or new_state is None:
                print(f"  [deal_warn] rc={rc} {(err or out).strip()[:120]}", flush=True)
                state = read_state_with_recovery()
                if state is None:
                    break
                continue
            state = new_state
            if is_hand_over(state):
                time.sleep(0.8)
                state = read_state_with_recovery() or state
                continue

        hand_start_stack = state.get("stack")
        # Account for blinds already posted in preflop start
        hand_cards = list(state.get("hand", []))
        hand_log = {
            "hand_num": hands_completed + 1,
            "mode": mode,
            "start_stack": hand_start_stack,
            "hand": hand_cards,
            "actions": [],
            "end_board": [],
            "opponent_cards": None,
            "end_stack": None,
        }

        step_guard = 0
        consecutive_fails = 0
        while not is_hand_over(state) and step_guard < 25:
            step_guard += 1
            if not state.get("myTurn"):
                time.sleep(0.8)
                st = read_state_with_recovery(max_retries=2)
                if st is None:
                    break
                state = st
                continue

            # Update hand cards if earlier read had '?'
            if state.get("hand") and all("?" not in c for c in state["hand"]):
                hand_log["hand"] = list(state["hand"])

            action, size, reason = decide_action(state, mode=mode, hand_ctx=hand_log)
            hand_log["actions"].append({
                "street": state.get("street"),
                "board": list(state.get("board", [])),
                "pot": state.get("pot"),
                "toCall": state.get("toCall"),
                "oppAction": state.get("opponentAction"),
                "oppAmount": state.get("opponentAmount"),
                "action": action,
                "size": size,
                "reason": reason,
            })
            print(
                f"  [H{hands_completed+1} {state.get('street')}] 手牌={hand_log['hand']} 公共={state.get('board')} "
                f"池={state.get('pot')} 跟={state.get('toCall')} 电脑={state.get('opponentAction')}({state.get('opponentAmount')}) "
                f"-> {action}{' ' + size if size else ''} ({reason})",
                flush=True,
            )

            next_state = act_on_state(action, size, state)
            if next_state is None:
                print("  [error] 动作后无法恢复牌桌，中止本轮。", flush=True)
                return
            if next_state == state:
                consecutive_fails += 1
                if consecutive_fails >= 2:
                    print("  [fallback] 连续状态未变，尝试 --act deal 检查是否已在结算界面", flush=True)
                    rc_d, dealt, _, _ = call_run(["--act", "deal"], timeout=45)
                    if rc_d == 0 and dealt is not None:
                        state = dealt
                        break
                    consecutive_fails = 0
            else:
                consecutive_fails = 0
            state = next_state

        # Hand ended (street == 结算)
        hand_log["end_board"] = list(state.get("board", []))
        hand_log["opponent_cards"] = state.get("opponentCards")
        hand_log["end_stack"] = state.get("stack")
        hands_completed += 1
        session_records.append(hand_log)

        with open(LOG_PATH, "a", encoding="utf-8") as f:
            f.write(json.dumps(hand_log, ensure_ascii=False) + "\n")

        print(
            f">>> 第 {hands_completed}/{num_hands} 手结算 | 我方={hand_log['hand']} 电脑={hand_log['opponent_cards']} "
            f"公共={hand_log['end_board']} | 筹码={hand_log['end_stack']}",
            flush=True,
        )

    final_stack = state.get("stack")
    delta = (final_stack - initial_stack) if (final_stack is not None and initial_stack is not None) else None
    print(
        f"=== 对局结束 ({mode}) | 完成 {hands_completed} 手 | 起始筹码: {initial_stack} -> 结束筹码: {final_stack} | 净变化: {delta} ===",
        flush=True,
    )


def self_test():
    """Verify hand evaluator accuracy on tricky cases (wheel straight, flush, board plays, trips)."""
    # Wheel straight vs trips
    wheel = [parse_card(x) for x in ["A♠", "2♦", "3♣", "4♥", "5♠"]]
    trips = [parse_card(x) for x in ["J♠", "J♦", "J♣", "9♥", "2♠"]]
    assert eval_5(wheel) == (4, 5), f"Wheel failed: {eval_5(wheel)}"
    assert eval_5(trips)[0] == 3
    assert eval_5(wheel) > eval_5(trips)
    # 7-card flush beats straight
    seven = [parse_card(x) for x in ["A♠", "K♠", "Q♠", "J♠", "9♠", "T♦", "2♣"]]
    assert eval_best(seven)[0] == 5
    # Straight flush
    sf = [parse_card(x) for x in ["9♥", "T♥", "J♥", "Q♥", "K♥", "2♣", "3♦"]]
    assert eval_best(sf) == (8, 13)
    print("self_test passed!", flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--hands", type=int, default=12)
    parser.add_argument("--mode", choices=["probe", "exploit"], default="probe")
    parser.add_argument("--test", action="store_true")
    args = parser.parse_args()

    if args.test:
        self_test()
    else:
        play_session(args.hands, args.mode)
