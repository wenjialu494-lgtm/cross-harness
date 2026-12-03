import json, subprocess, sys, time

repo, model, effort, sandbox, stage_name, out_prefix, prompt_file = sys.argv[1:8]
prompt = open(prompt_file, encoding="utf-8").read()

cmd = [
    "codex", "exec",
    "-C", repo,
    "--add-dir", "<path-to-cross-harness>/skills",
    "-m", model,
    "-c", f'model_reasoning_effort="{effort}"',
    "-s", sandbox,
    "--skip-git-repo-check",
    "--json",
    "-",
]
t0 = time.time()
jsonl_f = open(f"{out_prefix}.jsonl", "w", encoding="utf-8")
stderr_f = open(f"{out_prefix}.stderr.txt", "w", encoding="utf-8")

proc = subprocess.Popen(cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=stderr_f, text=True)
proc.stdin.write(prompt)
proc.stdin.close()

input_tok = cached_tok = output_tok = turns = 0
last_msg = ""
thread_id = ""

for raw in proc.stdout:
    jsonl_f.write(raw)
    jsonl_f.flush()
    line = raw.strip()
    if not line.startswith("{"):
        continue
    try:
        ev = json.loads(line)
    except Exception:
        continue
    if ev.get("type") == "thread.started":
        thread_id = ev.get("thread_id", "")
    elif ev.get("type") == "turn.completed":
        turns += 1
        u = ev.get("usage") or {}
        input_tok += int(u.get("input_tokens") or 0)
        cached_tok += int(u.get("cached_input_tokens") or 0)
        output_tok += int(u.get("output_tokens") or 0)
    elif ev.get("type") == "item.completed":
        item = ev.get("item") or {}
        if item.get("type") == "agent_message" and item.get("text"):
            last_msg = item["text"]

proc.wait()
t1 = time.time()
jsonl_f.close()
stderr_f.close()

meta = {
    "stage": stage_name,
    "thread_id": thread_id,
    "model": model,
    "effort": effort,
    "sandbox": sandbox,
    "exit_code": proc.returncode,
    "duration_sec": round(t1 - t0, 2),
    "turns": turns,
    "input_tokens": input_tok,
    "cached_input_tokens": cached_tok,
    "uncached_input_tokens": max(0, input_tok - cached_tok),
    "output_tokens": output_tok,
    "total_tokens": input_tok + output_tok,
    "last_message_preview": last_msg[:1500],
}
open(f"{out_prefix}.meta.json", "w", encoding="utf-8").write(json.dumps(meta, ensure_ascii=False, indent=2))
print(json.dumps(meta, ensure_ascii=False, indent=2))
sys.exit(proc.returncode)
