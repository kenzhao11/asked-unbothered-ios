"""Round-2 overseas click benchmark runner (self-contained, runs on GitHub Actions ubuntu-latest US).

Reads r2_prompts.jsonl.gz (prebuilt causal click prompts), calls Hy4.1 Flash with
reasoning_effort='none' sequentially, parses the 10-line answer, scores top-1/top-3 by
time overlap with the most recent AMI-annotated other-speaker question, and writes
r2_clicks_overseas.jsonl (resume-safe checkpoint every 5 records).
"""
import difflib
import gzip
import json
import os
import re
import secrets
import sys
import time

import requests

URL = "https://www.workbuddy.ai/v2/chat/completions"
CJK_RE = re.compile(r"[\u4e00-\u9fff]")
EN_CHAR_RE = re.compile(r"[A-Za-z]")
LABELS = ("Q1_EN", "Q1_ZH", "A1_EN", "A1_ZH", "A2_EN", "A2_ZH", "Q2_EN", "Q2_ZH", "Q3_EN", "Q3_ZH")
SHARD = int(os.environ.get("R2_SHARD", "-1") or -1)
SHARDS = int(os.environ.get("R2_SHARDS", "1") or 1)
OUT = "r2_clicks_overseas.jsonl"
if SHARD >= 0:
    OUT = f"r2_clicks_overseas_s{SHARD}.jsonl"
LIMIT = int(os.environ.get("R2_LIMIT", "0") or 0)


def headers_for():
    h = {
        "Authorization": "Bearer " + os.environ["WB_TOKEN"],
        "Content-Type": "application/json", "Accept": "application/json",
        "User-Agent": "WorkBuddy/5.12.5 workbuddy-ai/5.12.5 CLI/2.181.0",
        "X-Product": "SaaS", "X-IDE-Type": "WorkBuddy", "X-IDE-Name": "WorkBuddy", "X-IDE-Version": "5.12.5",
        "X-Requested-With": "XMLHttpRequest", "X-Agent-Intent": "craft", "X-Agent-Purpose": "conversation",
        "X-Agent-Type": "main", "X-Agent-Runtime": "local-agent", "X-Private-Data": "true",
        "X-Domain": "www.workbuddy.ai",
        "X-Conversation-Message-ID": secrets.token_hex(16),
        "X-Request-ID": secrets.token_hex(16),
        "X-Conversation-ID": secrets.token_hex(16),
        "X-Conversation-Request-ID": secrets.token_hex(16),
        "X-Stainless-Retry-Count": "0", "X-Stainless-Timeout": "1200", "X-Stainless-Lang": "js",
        "X-Stainless-Package-Version": "7.39.0", "X-Stainless-OS": "Linux", "X-Stainless-Arch": "x64",
        "X-Stainless-Runtime": "node", "X-Stainless-Runtime-Version": "v22.21.1",
    }
    uid = os.environ.get("WB_UID", "")
    if uid:
        h["X-User-Id"] = uid
    return h


def stream_pick(session, sys_prompt, user_prompt, max_tokens=700, retries=3):
    last = None
    for attempt in range(retries):
        t0 = time.perf_counter()
        t_q1_zh = t_a1_en = None
        parts = []
        usage = None
        finish = None
        status = 0
        err = None
        try:
            with session.post(URL, json={
                "model": "hy4.1-flash", "stream": True, "max_tokens": max_tokens,
                "temperature": 0.3, "reasoning_effort": "none",
                "messages": [{"role": "system", "content": sys_prompt},
                             {"role": "user", "content": user_prompt}],
            }, headers=headers_for(), stream=True, timeout=(15, 60)) as r:
                status = r.status_code
                if status != 200:
                    body = r.text[:160]
                    last = {"ok": False, "status": status, "err": f"HTTP {status}: {body}",
                            "t_total": time.perf_counter() - t0}
                    if status in (401, 429, 500, 502, 503, 504) and attempt < retries - 1:
                        time.sleep(1.2)
                        continue
                    return last
                r.encoding = "utf-8"
                for raw in r.iter_lines(decode_unicode=False):
                    if not raw or not raw.startswith(b"data:"):
                        continue
                    b = raw[5:].strip()
                    if b == b"[DONE]":
                        break
                    try:
                        j = json.loads(b.decode("utf-8", "replace"))
                    except Exception:
                        continue
                    if j.get("usage"):
                        usage = j["usage"]
                    for ch in (j.get("choices") or []):
                        finish = ch.get("finish_reason") or finish
                        d = ch.get("delta") or {}
                        cc = d.get("content")
                        if not cc:
                            continue
                        now = time.perf_counter() - t0
                        parts.append(cc)
                        acc = "".join(parts)
                        if t_q1_zh is None:
                            m = re.search(r"Q1_ZH\s*[:：]\s*", acc, re.IGNORECASE)
                            if m and CJK_RE.search(acc[m.end():]):
                                t_q1_zh = now
                        if t_a1_en is None:
                            m = re.search(r"A1_EN\s*[:：]\s*", acc, re.IGNORECASE)
                            if m and EN_CHAR_RE.search(acc[m.end():]):
                                t_a1_en = now
        except Exception as e:
            err = repr(e)
            last = {"ok": False, "status": status, "err": err, "t_total": time.perf_counter() - t0}
            if attempt < retries - 1:
                time.sleep(1.2)
                continue
            return last
        full = "".join(parts)
        rtoks = (usage or {}).get("completion_tokens_details", {}).get("reasoning_tokens")
        return {"ok": err is None and bool(full), "status": status, "err": err, "text": full,
                "t_first_content": None, "t_q1_zh": t_q1_zh, "t_a1_en": t_a1_en,
                "t_total": time.perf_counter() - t0, "reasoning_tokens": rtoks, "finish": finish}
    return last or {"ok": False, "status": 0, "err": "unknown", "t_total": 0}


def parse_pick(text):
    fields = {}
    order_seen = []
    for raw in text.splitlines():
        s = raw.strip()
        for lab in LABELS:
            if s.upper().startswith(lab + ":"):
                val = s[len(lab) + 1:].strip()
                if lab not in fields:
                    fields[lab] = val
                    order_seen.append(lab)
                break

    def idx_of(k):
        return order_seen.index(k) if k in order_seen else 999

    order_ok = (all(k in fields for k in ("Q1_EN", "A1_EN")) and
                idx_of("A1_EN") < idx_of("A2_EN") <= idx_of("Q2_EN") and
                idx_of("Q1_EN") < idx_of("A1_EN") and idx_of("Q2_EN") <= idx_of("Q3_EN"))
    return fields, order_ok


def norm_txt(s):
    return re.sub(r"\s+", " ", re.sub(r"[^a-z0-9\s']", " ", (s or "").lower())).strip()


def match_line(q_text, lines):
    if not q_text or q_text.strip() in ("无", "无。", "none", "None", "NONE"):
        return None, 0.0
    qn = norm_txt(q_text)
    best_i, best_r = None, 0.0
    for i, ln in enumerate(lines):
        ln_norm = norm_txt(ln["text"])
        if not qn or not ln_norm:
            continue
        if qn == ln_norm or qn in ln_norm or ln_norm in qn:
            r = 1.0 if qn == ln_norm else 0.97
        else:
            r = difflib.SequenceMatcher(None, qn, ln_norm).ratio()
        if r > best_r:
            best_i, best_r = i, r
    if best_r >= 0.6:
        return best_i, best_r
    return None, best_r


def score_click(fields, lines, target):
    q1 = fields.get("Q1_EN", "").strip()
    q2 = fields.get("Q2_EN", "").strip()
    q3 = fields.get("Q3_EN", "").strip()
    wu_all = q1 in ("无", "无。", "", "none", "None")
    m_idx = [match_line(q, lines) for q in (q1, q2, q3)]

    def hit(entry):
        i, _ = entry
        if i is None or target is None:
            return False
        ln = lines[i]
        return min(ln["end"], target["end"]) - max(ln["start"], target["start"]) > 0.0

    return {
        "top1_ok": bool((not wu_all) and hit(m_idx[0])),
        "top3_ok": bool((not wu_all) and any(hit(e) for e in m_idx)),
        "wu": bool(wu_all),
        "q1_en": q1, "q2_en": q2, "q3_en": q3,
        "q1_zh": fields.get("Q1_ZH", ""), "a1_en": fields.get("A1_EN", ""), "a2_en": fields.get("A2_EN", ""),
        "match_info": [[list(e) for e in m_idx],
                       [round(lines[i]["start"], 2) if i is not None else None for i, _ in m_idx],
                       [round(lines[i]["end"], 2) if i is not None else None for i, _ in m_idx]],
    }


def main():
    sys_prompt = open("r2_sys_prompt.txt", encoding="utf-8").read()
    tasks = []
    with gzip.open("r2_prompts.jsonl.gz", "rt", encoding="utf-8") as f:
        for idx, ln in enumerate(f):
            if SHARD >= 0 and idx % SHARDS != SHARD:
                continue
            tasks.append(json.loads(ln))
    done = set()
    if os.path.exists(OUT):
        for ln in open(OUT, encoding="utf-8"):
            if ln.strip():
                try:
                    done.add(json.loads(ln)["id"])
                except Exception:
                    pass
    todo = [t for t in tasks if t["id"] not in done]
    if LIMIT:
        todo = todo[:LIMIT]
    print(f"[overseas] total={len(tasks)} done={len(done)} todo={len(todo)}", flush=True)
    s = requests.Session()
    s.trust_env = False
    t0 = time.time()
    with open(OUT, "a", encoding="utf-8") as f:
        for k, t in enumerate(todo):
            lines = t["lines"]
            if not lines:
                rec = {"id": t["id"], "material": t["material"], "noise": t["noise"], "meeting": t["meeting"],
                       "offset": t["offset"], "t_click": t["t_click"], "gt_q_start": t["gt_q_start"],
                       "gt_q_end": t["gt_q_end"], "gt_q_text": t["gt_q_text"], "target_start": t["target_start"],
                       "target_end": t["target_end"], "target_text": t["target_text"], "n_lines": 0,
                       "ok": True, "wu": True, "top1_ok": False, "top3_ok": False,
                       "q1_en": "无", "q2_en": "无", "q3_en": "无", "q1_zh": "无", "a1_en": "无", "a2_en": "无",
                       "t_q1_zh": None, "t_a1_en": None, "t_total": 0.0, "reasoning_tokens": 0,
                       "finish": "empty_input", "order_ok": True, "empty_input": True, "raw_text": ""}
            else:
                r = stream_pick(s, sys_prompt, t["prompt"], max_tokens=700)
                fields, order_ok = parse_pick(r.get("text", ""))
                target = {"start": t["target_start"], "end": t["target_end"]} if t["target_start"] is not None else None
                sc = score_click(fields, lines, target) if target else {
                    "top1_ok": False, "top3_ok": False, "wu": True, "q1_en": "", "q2_en": "", "q3_en": "",
                    "q1_zh": "", "a1_en": "", "a2_en": "", "match_info": None}
                rec = {"id": t["id"], "material": t["material"], "noise": t["noise"], "meeting": t["meeting"],
                       "offset": t["offset"], "t_click": t["t_click"], "gt_q_start": t["gt_q_start"],
                       "gt_q_end": t["gt_q_end"], "gt_q_text": t["gt_q_text"], "target_start": t["target_start"],
                       "target_end": t["target_end"], "target_text": t["target_text"], "n_lines": len(lines),
                       "ok": bool(r.get("ok")), "status": r.get("status"), "err": r.get("err"),
                       "wu": sc["wu"], "top1_ok": sc["top1_ok"], "top3_ok": sc["top3_ok"],
                       "q1_en": sc["q1_en"], "q2_en": sc["q2_en"], "q3_en": sc["q3_en"],
                       "q1_zh": sc["q1_zh"], "a1_en": sc["a1_en"], "a2_en": sc["a2_en"],
                       "match_info": sc["match_info"],
                       "t_q1_zh": r.get("t_q1_zh"), "t_a1_en": r.get("t_a1_en"),
                       "t_total": round(r.get("t_total", 0.0), 3),
                       "reasoning_tokens": r.get("reasoning_tokens"), "finish": r.get("finish"),
                       "order_ok": order_ok, "empty_input": False,
                       "raw_text": r.get("text", "")[:1200]}
            f.write(json.dumps(rec, ensure_ascii=False) + "\n")
            f.flush()
            if (k + 1) % 25 == 0 or k + 1 == len(todo):
                el = time.time() - t0
                rate = (k + 1) / max(1e-6, el)
                print(f"[overseas] {k + 1}/{len(todo)} elapsed={el:.0f}s rate={rate:.2f}/s eta={(len(todo) - k - 1) / max(rate, 1e-6):.0f}s", flush=True)


if __name__ == "__main__":
    main()
