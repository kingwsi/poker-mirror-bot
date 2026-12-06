"""Build queryable decision records from the original evidence and print a profile."""
import json
import sqlite3
from collections import Counter
from pathlib import Path

OUTPUT = Path(__file__).resolve().parent / "poker-output"


def historic(db, path):
    if not path.exists():
        return
    for number, line in enumerate(path.read_text().splitlines(), 1):
        record = json.loads(line)
        if not record.get("hand"):
            continue
        hand = f"legacy-{number}"
        db.execute("INSERT INTO hands VALUES(?,?,?,?)",
                   (hand, "legacy", record.get("result"), line))
        for seq, action in enumerate(record.get("actions", []), 1):
            if not isinstance(action, dict):
                continue
            add_decision(db, hand, seq, action.get("street"), action.get("computer"),
                         action.get("player"), action.get("observedResponse"), action)


def add_decision(db, hand, seq, street, computer, player, response, detail):
    db.execute("INSERT INTO decisions VALUES(?,?,?,?,?,?,?)",
               (hand, seq, street, computer, player, response, json.dumps(detail, ensure_ascii=False)))


def live(db):
    if not db.execute("SELECT 1 FROM sqlite_master WHERE name='observations'").fetchone():
        return
    attempts = {}
    hand = None
    previous = {}
    seq = 0
    for row in db.execute("SELECT id,kind,state,move,chips,attempt FROM observations ORDER BY id"):
        number, kind, raw, move, chips, token = row
        state = json.loads(raw) if raw else {}
        if kind == "sent":
            prior_cards = previous.get("hand", [])
            cards = state.get("hand", [])
            changed_cards = any(a != b and "?" not in (a, b) for a, b in zip(prior_cards, cards))
            new_board = len(state.get("board", [])) < len(previous.get("board", []))
            if move == "deal" or hand is None or changed_cards or new_board:
                hand = f"live-{number}"
                seq = 0
                db.execute("INSERT INTO hands VALUES(?,?,?,?)", (hand, "live", None, raw))
            previous = {} if move == "deal" else state
            seq += 1
            attempts[token] = (hand, seq, state, move, chips, [])
        elif token in attempts:
            h, step, before, act, amount, frames = attempts[token]
            if kind == "frame":
                frames.append(state)
            if kind != "result" or not state or state == before:
                continue
            previous = state
            if state.get("street") == "结算":
                db.execute("UPDATE hands SET result=?, evidence=? WHERE hand_id=?",
                           ("结算", raw, h))
                hand = None
            if act == "deal":
                continue
            # Count the opponent label once per confirmed player decision.
            # Ignore a label carried over from before the click.
            response = None
            for frame in frames + [state]:
                label = frame.get("opponentAction")
                if (act in ("bet", "raise", "check") and frame.get("street") == before.get("street")
                        and frame.get("board") == before.get("board")
                        and label in (("过牌", "下注", "全下") if act == "check" else ("跟注", "弃牌", "加注", "全下"))
                        and (label, frame.get("opponentAmount")) !=
                            (before.get("opponentAction"), before.get("opponentAmount"))):
                    response = label
                    break
            add_decision(db, h, step, before.get("street"), before.get("opponentAction"),
                         act, response, dict(before=before, after=state, chips=amount, attempt=token))


def report(db):
    for source in ("legacy", "live"):
        print("\n" + {"legacy": "历史逐手记录", "live": "新采集的已确认操作"}[source])
        rows = list(db.execute("""
            SELECT street,computer,player,response FROM decisions JOIN hands USING(hand_id)
            WHERE source=? ORDER BY hand_id,seq
        """, (source,)))
        for street in ("翻前", "翻牌", "转牌", "河牌"):
            counts = Counter(c or "未记录" for s, c, _, _ in rows if s == street)
            if counts:
                print(street, "｜我方行动前的电脑标签：",
                      "，".join(f"{k} {v}" for k, v in counts.most_common()))
        sizes = Counter()
        for (raw,) in db.execute("""
            SELECT decisions.evidence FROM decisions JOIN hands USING(hand_id)
            WHERE source=? AND computer='下注'
        """, (source,)):
            detail = json.loads(raw)
            state = detail.get("before", detail)
            pot = state.get("pot")
            amount = state.get("opponentAmount", state.get("computerAmount"))
            if pot and amount and pot > amount > 0:
                sizes[f"{100 * amount / (pot - amount):.0f}%"] += 1
            else:
                sizes["未知"] += 1
        if sizes:
            print("电脑下注额 / 下注前底池：", "，".join(f"{k} {v}次" for k, v in sizes.most_common()))
        for prefix, label in (("bet", "下注"), ("raise", "加注")):
            responses = Counter(r or "未知" for _, _, p, r in rows
                                if (p or "").split(":")[0] in (prefix, label))
            if responses:
                print(f"面对我方{label}，共 {sum(responses.values())} 次：",
                      "，".join(f"{k} {v}" for k, v in responses.most_common()))
        # A prior opponent check closes the street when we check behind.
        # Only count replies actually observed after our postflop check.
        check_replies = Counter(r for street, _, player, r in rows
                                if street in ("翻牌", "转牌", "河牌")
                                and player in ("check", "过牌") and r)
        if check_replies:
            print("我方翻后过牌后，已观察到的电脑回应：",
                  "，".join(f"{k} {v}" for k, v in check_replies.most_common()))
        if not rows:
            print("暂无可统计的逐步记录。")


def main():
    OUTPUT.mkdir(exist_ok=True)
    with sqlite3.connect(OUTPUT / "history.sqlite", timeout=10) as db:
        db.execute("BEGIN IMMEDIATE")
        db.execute("""CREATE TABLE IF NOT EXISTS hands(
            hand_id TEXT PRIMARY KEY, source TEXT, result TEXT, evidence TEXT)""")
        db.execute("""CREATE TABLE IF NOT EXISTS decisions(
            hand_id TEXT, seq INTEGER, street TEXT, computer TEXT, player TEXT,
            response TEXT, evidence TEXT, PRIMARY KEY(hand_id,seq))""")
        db.execute("DELETE FROM decisions")
        db.execute("DELETE FROM hands")
        historic(db, OUTPUT / "strategy.jsonl")
        live(db)
        report(db)


if __name__ == "__main__":
    main()
