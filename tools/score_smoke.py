"""Score hys-smoke output against a gold set (shared/fixtures/hys1/holdout.jsonl).

Metrics (same spirit as the core measurement):
- price right: gold priced lines whose exact price appears as a line on screen for that sentence;
- wrong sum on screen: lines shown whose price is not a gold price of that sentence (the costly error);
- unclear caught: gold "unclear" items that became an Ask-now card;
- excluded caught: gold "excluded" items that came out as excluded;
- sources and errors.
Usage: python3 -I tools/score_smoke.py <gold.jsonl> <smoke_out.jsonl> [more_out.jsonl ...]
"""
import json
import sys
from collections import Counter


def load(path):
    return {r["id"]: r for r in (json.loads(l) for l in open(path) if l.strip())}


def wilson(k, n, z=1.96):
    if n == 0:
        return (0.0, 0.0)
    p = k / n
    d = 1 + z * z / n
    c = (p + z * z / (2 * n)) / d
    h = z * ((p * (1 - p) / n + z * z / (4 * n * n)) ** 0.5) / d
    return (round(100 * (c - h), 1), round(100 * (c + h), 1))


def score(gold, out):
    n_price = ok_price = shown = wrong = n_unclear = ok_unclear = n_excl = ok_excl = 0
    sources, errors, ms = Counter(), 0, []
    for rid, o in out.items():
        g = gold.get(rid)
        if not g:
            continue
        sources[o["source"]] += 1
        errors += 1 if o.get("error") else 0
        ms.append(o["ms"])
        gold_prices = [x["price"] for x in g["gold"] if x["type"] == "line"]
        lines = [r for r in o["records"] if r["type"] == "line"]
        for x in g["gold"]:
            if x["type"] == "line":
                n_price += 1
                ok_price += any(abs((r["price"] or -1) - x["price"]) < 0.005 for r in lines)
            elif x["type"] == "unclear":
                n_unclear += 1
                ok_unclear += any(r["type"] == "ask" for r in o["records"])
            elif x["type"] == "excluded":
                n_excl += 1
                ok_excl += any(r["type"] == "excluded" for r in o["records"])
        for r in lines:
            shown += 1
            wrong += not any(abs((r["price"] or -1) - p) < 0.005 for p in gold_prices)
    ms.sort()
    return {
        "sentences": len(ms),
        "price_right": f"{ok_price}/{n_price} = {100 * ok_price / max(1, n_price):.1f}% {wilson(ok_price, n_price)}",
        "wrong_sum_on_screen": f"{wrong}/{shown} = {100 * wrong / max(1, shown):.1f}% {wilson(wrong, shown)}",
        "unclear_caught": f"{ok_unclear}/{n_unclear}",
        "excluded_caught": f"{ok_excl}/{n_excl}",
        "sources": dict(sources),
        "errors": errors,
        "ms_p50": round(ms[len(ms) // 2]) if ms else None,
        "ms_p95": round(ms[min(len(ms) - 1, int(len(ms) * 0.95))]) if ms else None,
    }


if __name__ == "__main__":
    gold = load(sys.argv[1])
    for p in sys.argv[2:]:
        print(p.rsplit("/", 1)[-1], json.dumps(score(gold, load(p)), ensure_ascii=False))
