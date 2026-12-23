"""Word alignments that agree with tune.word_errors, for error lists and oracles."""
from common import tune


def align(hyp, ref):
    """[(op, reference word or None, heard word or None)], op in = S D I. Same cost as tune.word_errors."""
    h, r = tune.score_words(hyp), tune.score_words(ref)
    def same(i, j):
        return h[j] == r[i] or ((i == 0 or j == 0) and h[j].lower() == r[i].lower())
    n, m = len(r), len(h)
    cost = [[0] * (m + 1) for _ in range(n + 1)]
    for i in range(n + 1): cost[i][0] = i
    for j in range(m + 1): cost[0][j] = j
    for i in range(n):
        for j in range(m):
            cost[i + 1][j + 1] = min(cost[i][j] + (not same(i, j)), cost[i][j + 1] + 1, cost[i + 1][j] + 1)
    out, i, j = [], n, m
    while i or j:
        if i and j and cost[i][j] == cost[i - 1][j - 1] + (not same(i - 1, j - 1)):
            out.append(("=" if same(i - 1, j - 1) else "S", r[i - 1], h[j - 1])); i -= 1; j -= 1
        elif i and cost[i][j] == cost[i - 1][j] + 1:
            out.append(("D", r[i - 1], None)); i -= 1
        else:
            out.append(("I", None, h[j - 1])); j -= 1
    return out[::-1]


def spans(hyp, ref):
    """Runs of errors: [(reference words, heard words)] with a word of context."""
    out, cur = [], None
    ops = align(hyp, ref)
    for k, (op, r, h) in enumerate(ops):
        if op == "=":
            cur = None
            continue
        if cur is None:
            cur = {"before": ops[k - 1][1] if k else "", "ref": [], "hyp": [], "ops": ""}
            out.append(cur)
        cur["ops"] += op
        if r: cur["ref"].append(r)
        if h: cur["hyp"].append(h)
    return out
