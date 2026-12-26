import json, os, re, secrets, socket, ssl, statistics, time
import requests
sys_path_note = "self-contained US runner benchmark"
CJK_RE = re.compile(r"[\u4e00-\u9fff]")
EN_CHAR_RE = re.compile(r"[A-Za-z]")
SYS_PROMPT = 'You help an international student answer a seminar question out loud. Give EXACTLY 2 different spoken English answers. Each English answer MUST be at most 15 words, using simple conversational English. Under each English answer put its Chinese meaning on the next line. Output EXACTLY 4 lines and nothing else (no markdown, no numbering, no thinking):\nEN: <english answer 1>\nZH: <中文意思1>\nEN: <english answer 2>\nZH: <中文意思2>'
TRANS_PROMPT = 'Translate the following English seminar sentence into natural simplified Chinese. Output ONLY the Chinese translation, nothing else.'
URL = "https://www.workbuddy.ai/v2/chat/completions"
QS = ['It was a T_V_', "Isn't there a name for them", 'will rubber actually protect the remote control itself', 'why was your cat uh red', 'Is that gonna push us over our production costs', 'But what kind of remote controls did you look at', 'Do we really need t to provide more information on what R_S_I_ is', 'Yeah but is going to be always turned on the light', 'but why would we use it', 'Um but yeah the the age is uh under forty', 'but you need another sensor for that right', 'Is it possible to open pen drawings in this uh on this screen', 'Was the goal in your in your prototype design that it be as low profile as possible', 'Like a video tape goes forward backwards uh fast and stuff yeah', 'So the only time problem is the sp voice recognition', 'But where did you get uh that information', 'But in the traditional controller how do how can you control the scale', 'Was that an option', 'Uh what can a T_V_ do', "S But I di I didn't see where the t f the turn off t turn on turn off button so much activates", "How about with embossing the logo isn't that going to cost us some money", 'or uh did you just make it up yourself', 'Can you erase ears', 'So do we have to include the company colour within that', 'are we also discussing kind of our initial ideas at all here', 'Okay I can go', "So it's like a separate channel from like what you're watching", 'By the way where did you guys get that newsflash from', "Doesn't seem like it's going does it", 'is it really necessary', "Didn't put five centimetres", 'Does it have ears', "But I mean if you're fro from two", 'or is it on sky', 'So what exactly we are looking at is this like the front of the remote', 'So we will just use a a standard battery', 'Did you receive the email about the voice recognition', 'What exactly is a smart chip', 'Did you send it', 'It would cost more than plastic', 'And you can get that information', 'How did it work', 'Uh and what did the Marketing Expert do', 'How does the apparatus work', 'What do you have in short cut', 'You have some uh', "You don't have to change the colour and the pen width during uh the drawing", 'where was it In settings', 'You have to draw uh push hard on the pen', 'What do you mean by profile', 'so y you must save it at the end', 'But this this has to stay on the table right', 'What kind of task was it', 'Is there any fruit that is spongy', 'how much is it', 'Uh I_D_ you want', 'And that meaning what', 'Or do I need to use more colours', 'and that disables what was it again', 'Uh what do you mean by case', 'Is these are these the colours that of production or is this just what we had available', 'Um what is the purpose of the light', "no it's too expensive", 'He does have body uh Huh', 'Which one is it', 'Do you have a lot of new information', 'what was it about', 'and what is this here', "I'm just a bit wondering what we're gonna do the next uh session", 'Where did you put it', 'Where you from in San Diego', 'Have you been uh counting the time', 'Alright how do I uh skip pages', 'Um this exercise um did the company board tell you to do it', 'Well how much extra would the additional chip be', 'uh do you know where Clare de Lune coffee shop is', "logo we've got it in there haven't we", 'what are they called those face plate things', 'What do you mean by linear access then', 'Like running along the bottom', 'Any more points to discuss', 'um anything more you want to add to the discussion', 'but are we focussing on the uh younger people or the elder people', 'or are you gonna tell us', "I didn't know if you received the same mail", "It's one to seven right", 'Of the remote control itself', 'uh what else did I bring with me', 'Are there some buttons Okay', "One's high-ish isn't it", 'Are you getting it online', 'Newsflash D did I miss something', 'Can you use one blank sheet per drawing Or', 'About nine in total', 'Do you have a turtle pet', "is it like the Weather Channel where it's got like the ticker running on the bottom or something", 'Different pen widths how do you do that', 'And why did you choose this animal', "I assume that we're building a stand alone uh remote control", 'How much would that save us', "So where's the battery battery", 'can we sell a remote control phone for twenty five pounds or less', 'Now who are recording this meeting', "what's the scale one to seven right", "But don't we have any w uh information about scroll-wheel Scroll-wheel If people would like that", "I don't need the PowerPoint", 'Uh where has my screen gone', "Hey what's wrong with my computer", 'Um but have you any idea so far as what uh the user requirements are', 'How d how do you know this angle is th is the correct one', 'Hundred million uh remotes or something', 'Is this part of our a acquai or introduction to each other', 'could we have used an entirely rubber frame to it', 'So you you count one degree two degrees no', 'so whe where is the remote control', 'This has to stay on the table', 'How do you mean', 'Okay Where do I find this', 'You need to start it up first']
TRANS = ['No no no We w it seems that we no want to have a T_V_ remote control From the management board I receive an email Cos it would be costly', 'Uh the big lines were like nine', "Now that we've discussed Okay Do you want me to run it or you wanna Okay", 'So will will will this with uh including all possible things so buttons wheel and the chip be uh lower than twelve Euros to produce', 'Mm Yeah I think that if you put the cover it will be even more difficult for the user', 'From the other end of the room or something Yeah', 'I w I should uh put uh the the yeah the extra advanced options on the onto the onscreen display', "Um some of the considerations is just um for example the what it needs to include it's the numbers you know zero to nine so you can move to a channel the power button on slash off", 'Uh I think in each ball you have three three uh yeah three yeah Three three solar cells', "No no you don't have to y no it's uh when you when you stop t uh when you stop the", 'It was last time I saw it', 'I dunno Does it have legs Yeah', 'Oh only in Word okay', "Yeah you can press the next button which is uh yeah I'll show you Yeah In file menu", 'One one being true and seven being false Okay Ouch', 'Yeah but you need another sensor for that right', 'So the most important aspect for remote controls is to be fancy look and feel and not current functional look and feel And um the second aspect is uh that the remote control should be uh technological innovative', "That'd be good in fact a pen is about ten centimetres usually so that would be that sounds like a really good size if you see it there", 'No just uh ask if if he could manage', "Uh each stage is uh uh is broken up in two uh two stages individual work and a meeting So it's uh it's very straightforward", "So we'll get back to that", 'Uh so we could just basically use one just wheel and uh user could use just the wheel to do everything with the channels in that case', "How about with embossing the logo isn't that going to cost us some money", 'I like the idea of the uh multi plate In in', 'What do you mean by linear access then', "That's what a PowerPoint presentation is for It's they're designed specifically to ignore I it's th brilliant", 'U_C_ is the central unit', "It's better like that isn't it", 'Okay things like um brightness contrast um maybe tuning the channels', 'Yeah So the only time problem is the sp voice recognition Yeah Yeah', 'Uh the use of the Industrial Designer can work on the working design etcetera etcetera And it seems you get more information by email', "Okay we'll see after We will have first to so mister money what's your opinion according to this remote control", 'Do we think w s in the in the wrong folder maybe', "Which basically has the same functionality but lacks the L_C_D_ screen Okay We'll pick a we'll pick from uh we'll just combine everything later", 'And you have a mute button and then the numbers and the eject and the power button So that gives you two different kinds a more complex and more simple version', 'Yeah yeah So you can capture voice yeah you c', "Okay well that that's definitely true", "Yeah I think it's it makes it both easy and both innos innovative So I think it's a good aspect and it should be kept", "Yeah that's the music I grew up listening to", "Yeah I think it's okay", 'I only have uh uh relative information', "For the case itself one colour It's one special colour", "Mm I it's not true I think", "Okay so we're going to go anywhere from kids to adult in the age range Um what about", 'Um smart chip that perverts uh that permits sorry universal application again', 'And I think that the plastic cover is not very good uh idea because', 'No the button would be In fact it it should be something odd shaped with a spongy cover', "Yeah It's the five by five I can't read that much", 'They like I guess use the buttons a lot Yeah', 'So this is basically the deluxe edition', 'Uh what can a T_V_ do', 'So we want double-curved Okay', "We'll discuss that later Okay we have so I think we can rule out um I'm not sure we can rule anything out We'll do that when y when you get your design", "If we don't need it why put it in your why put it in your in your if it's if it's not something people are looking for or is useful", 'Yes this was uh the last M_S_ I have a clear picture', 'Okay Uh little uh little kinda exercise to uh know each other', "No it's it was uh not enough", "Usually a smart chip is just a chip that's been programmed and designed so that it can complete a fair range of functions", 'Yeah my computer is not functioning properly', 'You see I envision it as being um quite deep sort of deep enough to be comfy to hold in your hands rather than being wide and flat']

def base_headers():
    h = {
        "Authorization": "Bearer " + os.environ["WB_TOKEN"],
        "Content-Type": "application/json", "Accept": "application/json",
        "User-Agent": "WorkBuddy/5.12.5 workbuddy-ai/5.12.5 CLI/2.181.0",
        "X-Product": "SaaS", "X-IDE-Type": "WorkBuddy", "X-IDE-Name": "WorkBuddy", "X-IDE-Version": "5.12.5",
        "X-Requested-With": "XMLHttpRequest", "X-Agent-Intent": "craft", "X-Agent-Purpose": "conversation",
        "X-Agent-Type": "main", "X-Domain": "www.workbuddy.ai", "X-Agent-Runtime": "local-agent",
        "X-Conversation-Message-ID": secrets.token_hex(16), "X-Request-ID": secrets.token_hex(16),
    }
    uid = os.environ.get("WB_UID", "")
    if uid: h["X-User-Id"] = uid
    return h

def headers_for():
    h = base_headers()
    h["User-Agent"] = "WorkBuddy/5.12.5 workbuddy-ai/5.12.5 CLI/2.181.0"
    h["X-IDE-Version"] = "5.12.5"
    h.update({
        "X-Stainless-Retry-Count": "0", "X-Stainless-Timeout": "1200", "X-Stainless-Lang": "js",
        "X-Stainless-Package-Version": "7.39.0", "X-Stainless-OS": "Linux", "X-Stainless-Arch": "x64",
        "X-Stainless-Runtime": "node", "X-Stainless-Runtime-Version": "v22.21.1",
        "X-Conversation-ID": secrets.token_hex(16), "X-Conversation-Request-ID": secrets.token_hex(16),
    })
    return h


def one(sess, user_text, system_text, max_tokens=400):
    for attempt in range(2):
        t0 = time.perf_counter()
        try:
            with sess.post(URL, json={
                "model": "hy4.1-flash",
                "messages": [{"role": "system", "content": system_text}, {"role": "user", "content": user_text}],
                "stream": True, "max_tokens": max_tokens, "temperature": 0.3, "reasoning_effort": "none",
            }, headers=headers_for(), stream=True, timeout=(10, 25)) as r:
                if r.status_code != 200:
                    print(f"HTTP {r.status_code}: {r.text[:100]}", flush=True)
                    if attempt < 1:
                        time.sleep(1.0)
                        continue
                    return {"ok": False, "status": r.status_code, "err": r.text[:150], "total": time.perf_counter() - t0}
                r.encoding = "utf-8"
                t_first = None
                t_en = None
                rlen = 0
                parts = []
                model = None
                finish = None
                for raw in r.iter_lines(decode_unicode=False):
                    if not raw or not raw.startswith(b"data:"):
                        continue
                    b = raw[5:].strip()
                    if b == b"[DONE]":
                        break
                    try:
                        j = json.loads(b.decode("utf-8"))
                    except Exception:
                        continue
                    model = j.get("model", model)
                    for ch in j.get("choices", []):
                        finish = ch.get("finish_reason") or finish
                        d = ch.get("delta") or {}
                        now = time.perf_counter() - t0
                        if d.get("reasoning_content"):
                            rlen += len(d["reasoning_content"])
                        c = d.get("content")
                        if c:
                            if t_first is None:
                                t_first = now
                            parts.append(c)
                            if t_en is None and EN_CHAR_RE.search(c):
                                t_en = now
                txt = "".join(parts).strip()
                return {"ok": True, "model": model, "t_first_en": t_en, "t_first_content": t_first,
                        "total": time.perf_counter() - t0, "reason_chars": rlen, "finish": finish, "text": txt}
        except Exception as e:
            print(f"EXC {repr(e)[:100]}", flush=True)
            if attempt < 1:
                time.sleep(1.0)
                continue
            return {"ok": False, "err": repr(e)[:150], "total": time.perf_counter() - t0}
    return {"ok": False, "err": "no attempt", "total": 0}


def pct(arr, p):
    if not arr: return None
    a = sorted(arr)
    return round(a[min(len(a)-1, int(round(p/100*(len(a)-1))))], 3)

def net_rtt(host, n=20):
    out = []
    for _ in range(n):
        t0 = time.perf_counter()
        try:
            sock = socket.create_connection((host, 443), timeout=10)
            ctx = ssl.create_default_context()
            ss = ctx.wrap_socket(sock, server_hostname=host)
            out.append(time.perf_counter() - t0); ss.close()
        except Exception:
            pass
        time.sleep(0.1)
    return {"n": len(out), "p50": pct(out, 50), "p90": pct(out, 90), "mean": round(statistics.mean(out), 4) if out else None}

def run_all():
    sess = requests.Session()
    ipinfo = sess.get("https://ipinfo.io/json", timeout=15).json()
    rtts = {"copilot_tencent_cn": net_rtt("copilot.tencent.com"), "workbuddy_ai_intl": net_rtt("www.workbuddy.ai")}
    print("IPINFO", json.dumps(ipinfo), "RTTS", json.dumps(rtts), flush=True)
    rows = []
    for i, q in enumerate(QS[:60]):
        r = one(sess, f"Question: {q}", SYS_PROMPT, max_tokens=400)
        row = {"i": i, "question": q, **r}
        if r.get("ok") and r.get("text"):
            lines = [x.strip() for x in r["text"].splitlines() if x.strip()]
            en = [x for x in lines if x.upper().startswith("EN:")]
            zh = [x for x in lines if x.upper().startswith("ZH:")]
            wc = [len(x[3:].split()) for x in en]
            row["fmt_pass"] = len(en) == 2 and len(zh) == 2 and all(0 < w <= 15 for w in wc) and all(CJK_RE.search(z) for z in zh)
        rows.append(row)
        if (i+1) % 10 == 0:
            tmp_out = {"partial": True, "done": i+1, "rows_so_far": rows[-10:]}
            open("us_overseas_partial.json", "w").write(json.dumps(rows, ensure_ascii=False, indent=2))
            te = [x["t_first_en"] for x in rows if x.get("t_first_en")]
            print(f"{i+1}/{len(QS)} ok={sum(1 for x in rows if x['ok'])} P50={pct(te,50)} P90={pct(te,90)}", flush=True)
    te = [r["t_first_en"] for r in rows if r.get("t_first_en")]
    a_stats = {"n": len(rows), "n_ok": sum(1 for r in rows if r["ok"]), "n_got_en": len(te), "t_first_en_p50": pct(te, 50), "t_first_en_p90": pct(te, 90), "t_first_en_p95": pct(te, 95), "t_first_en_max": round(max(te), 3) if te else None, "n_with_reasoning": sum(1 for r in rows if r.get("reason_chars", 0) > 0), "models": sorted(set(str(r.get("model")) for r in rows)), "fmt_pass_rate": round(sum(1 for r in rows if r.get("fmt_pass"))/max(1, len(rows)), 4)}
    trows = []
    for u in TRANS[:20]:
        r = one(sess, u, TRANS_PROMPT, max_tokens=300)
        trows.append({"src": u, **r, "has_cjk": bool(CJK_RE.search(r.get("text", "")))})
    tf = [r["t_first_content"] for r in trows if r.get("t_first_content")]
    tt = [r["total"] for r in trows if r.get("ok")]
    t_stats = {"n": len(trows), "n_ok": sum(1 for r in trows if r["ok"]), "has_cjk_rate": round(sum(1 for r in trows if r["has_cjk"])/max(1, len(trows)), 4), "t_first_char_p50": pct(tf, 50), "t_first_char_p90": pct(tf, 90), "t_total_p50": pct(tt, 50), "t_total_p90": pct(tt, 90), "n_with_reasoning": sum(1 for r in trows if r.get("reason_chars", 0) > 0), "models": sorted(set(str(r.get("model")) for r in trows))}
    out = {"ipinfo": ipinfo, "rtts": rtts, "answers": a_stats, "translations": t_stats}
    open("us_overseas_results.json", "w").write(json.dumps(out, ensure_ascii=False, indent=2))
    print("FINAL", json.dumps(out, ensure_ascii=False), flush=True)

if __name__ == "__main__":
    run_all()
