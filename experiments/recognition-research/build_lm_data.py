#!/usr/bin/env python3
"""Build leakage-free phrase-count and pronunciation files for Apple SFCustomLanguageModelData."""
import collections
import json
import os
import re
import scorer
from scorer import REPO, tune

def norm_words(s):
    return set(re.findall(r"[a-z0-9]+", s.lower()))

def is_leaked(sentence, heldout_sets):
    sw = norm_words(sentence)
    if len(sw) < 3:
        return False
    for hw in heldout_sets:
        if not hw:
            continue
        inter = len(sw & hw)
        # Reject if >50% of either sentence's words overlap with any heldout prompt
        if inter / len(hw) >= 0.50 or inter / len(sw) >= 0.65:
            return True
    return False

def clean_phrase(s):
    # Remove URLs, file paths, markdown brackets, weird control chars
    s = re.sub(r"https?://\S+", " ", s)
    s = re.sub(r"file://\S+", " ", s)
    s = re.sub(r"\[Assistant quote\]\([^)]+\)", " ", s)
    s = re.sub(r"`([^`]*)`", r"\1", s)
    s = re.sub(r"[\r\n\t]+", " ", s)
    s = re.sub(r"\s+", " ", s).strip()
    return s

def main():
    recs = scorer.load_recs()
    os.makedirs(scorer.WORK, mode=0o700, exist_ok=True)
    all_eval_sets = [norm_words(r) for _, _, _, r in recs]

    bundled = open(os.path.join(REPO, "Resources/Vocabulary.txt"), encoding="utf-8").read()
    user = tune.read_text(scorer.USER_VOCAB)
    terms = []
    seen = set()
    for t in tune.vocabulary_terms(user) + tune.vocabulary_terms(bundled):
        if t and t.lower() not in seen:
            terms.append(t)
            seen.add(t.lower())

    for name, hints in [("hints100.txt", tune.recognition_hints(bundled, user)), ("hints_all.txt", terms)]:
        tune.write_atomic(os.path.join(scorer.WORK, name), "".join(hint + "\n" for hint in hints))

    # 1. Vocab-only phrases + generic carrier phrases (ZERO eval data, ZERO history)
    vocab_counts = collections.Counter()
    carriers = [
        "{t}",
        "use {t}",
        "check {t}",
        "open {t}",
        "run {t}",
        "with {t}",
        "on {t}",
        "in {t}",
        "for {t}",
        "the {t}",
        "get {t} to review",
        "ask {t} to",
        "update {t}",
    ]
    for t in terms:
        # Clean slash commands / punctuation-only edge cases gently
        vocab_counts[t] += 10
        for c in carriers[1:]:
            vocab_counts[c.format(t=t)] += 2

    out_vocab = os.path.join(scorer.WORK, "lm_phrases_vocab.tsv")
    with open(out_vocab, "w", encoding="utf-8") as f:
        for ph, cnt in vocab_counts.most_common():
            f.write(f"{ph}\t{cnt}\n")
    print(f"Wrote {len(vocab_counts)} phrases to {out_vocab}")

    # 2. Real sent messages from Tuning/dictations.jsonl + expanded.txt (strictly filtered against held-out AND all eval!)
    raw_msgs = []
    dict_path = os.path.join(scorer.TUNING, "dictations.jsonl")
    if os.path.exists(dict_path):
        with open(dict_path, encoding="utf-8") as f:
            for line in f:
                d = json.loads(line)
                s = (d.get("sent") or "").strip()
                if s:
                    raw_msgs.append(s)
    extra = os.path.join(scorer.WORK, "expanded.txt")
    if os.path.isfile(extra):
        with open(extra, encoding="utf-8") as f:
            raw_msgs.extend(line[2:].strip() for line in f if line.startswith("R "))

    # Deduplicate exact messages
    raw_msgs = list(dict.fromkeys(raw_msgs))
    sent_counts = collections.Counter(vocab_counts)
    kept_sents = 0
    dropped_leak = 0
    for msg in raw_msgs:
        msg = clean_phrase(msg)
        # Split on sentence boundaries
        for sent in re.split(r"(?<=[.!?])\s+", msg):
            sent = sent.strip()
            words = sent.split()
            if len(words) < 2 or len(words) > 40:
                continue
            if is_leaked(sent, all_eval_sets):
                dropped_leak += 1
                continue
            sent_counts[sent] += 3
            kept_sents += 1

    out_sent = os.path.join(scorer.WORK, "lm_phrases_sent.tsv")
    with open(out_sent, "w", encoding="utf-8") as f:
        for ph, cnt in sent_counts.most_common():
            f.write(f"{ph}\t{cnt}\n")
    print(f"Wrote {len(sent_counts)} phrases to {out_sent} (from {len(raw_msgs)} unique sent msgs: kept {kept_sents} sents, dropped {dropped_leak} overlapping eval)")

    # 3. Also a pure sent-messages-only LM (without carrier phrases, just terms x5 + real sentences)
    pure_counts = collections.Counter()
    for t in terms:
        pure_counts[t] += 5
    for msg in raw_msgs:
        msg = clean_phrase(msg)
        for sent in re.split(r"(?<=[.!?])\s+", msg):
            sent = sent.strip()
            words = sent.split()
            if 2 <= len(words) <= 40 and not is_leaked(sent, all_eval_sets):
                pure_counts[sent] += 2
    out_pure = os.path.join(scorer.WORK, "lm_phrases_pure.tsv")
    with open(out_pure, "w", encoding="utf-8") as f:
        for ph, cnt in pure_counts.most_common():
            f.write(f"{ph}\t{cnt}\n")
    print(f"Wrote {len(pure_counts)} phrases to {out_pure}")

if __name__ == "__main__":
    main()
