"""派工前从所选看板重新读取任务，校验通过后才可启动 Orca。"""
import argparse
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import urllib.parse
import urllib.request

HERE = Path(__file__).resolve().parent
ACTIVE = {"todo", "design_in_progress", "design_done", "in_progress", "pending_acceptance", "open"}


def require(ok, message):
    """统一失败出口，不输出连接配置或服务端返回正文。"""
    if not ok:
        raise ValueError(message)


def field(text, label):
    """读取任务正文单独一行的登记字段，禁止同名覆盖。"""
    values = re.findall(r"^[ \t]*" + label + r"[ \t]*[：:][ \t]*(.*)$", text, re.M)
    require(len(values) == 1, "请在任务正文中单独填写一行「" + label + "」")
    return values[0].strip()


class NoRedirect(urllib.request.HTTPRedirectHandler):
    """禁止认证请求跟随重定向。"""
    def redirect_request(self, *args, **kwargs):
        return None


def verify_workspace():
    """读取工作区，避免只凭环境变量中的编号接受任务。"""
    expected = os.getenv("CROSS_HARNESS_WORKSPACE_ID", "")
    require(expected.isdigit(), "需要有效工作区编号")
    for item in dashboard("workspaces", ""):
        if str(item["id"]) == expected:
            return item
    raise ValueError("指定工作区不可见")


def dashboard(kind, key):
    """只向已配置的 dashboard 发起 GET，桥接指令本身不能作为回执。"""
    settings = os.environ
    if settings.get("CROSS_HARNESS_DASHBOARD_SOURCE") == "claude":
        settings = json.loads((Path.home() / ".claude.json").read_text())["mcpServers"]["project-dashboard"]["env"]
    base = settings.get("PROJECT_DASHBOARD_MCP_BASE_URL", "").rstrip("/")
    token = settings.get("PROJECT_DASHBOARD_MCP_TOKEN")
    parsed = urllib.parse.urlsplit(base)
    require(not key or re.fullmatch("[1-9][0-9]*", key), "dashboard 需要正整数 ID")
    require(token and parsed.hostname and not parsed.username and not parsed.query and not parsed.fragment and
            (parsed.scheme == "https" or (parsed.scheme == "http" and parsed.hostname in {"localhost", "127.0.0.1", "::1"})),
            "请配置 dashboard 只读连接，远端须使用 HTTPS")
    request = urllib.request.Request(f"{base}/api/{kind}" + ("/" + key if key else ""), headers={"Authorization": "Bearer " + token})
    with urllib.request.build_opener(NoRedirect()).open(request, timeout=6) as response:
        data = json.load(response)
    if key:
        require(str(data["id"]) == key, "看板返回的编号不符")
    return data


def load(repo, key):
    """沿用仓库选定的 tracker，任务号与 Orca 派工号分离。"""
    require(isinstance(key, str) and re.fullmatch(r"[a-zA-Z0-9][a-zA-Z0-9_.-]{0,63}", key),
            "缺少有效的正式任务 ID")
    raw = subprocess.run(["/bin/bash",
                          str(HERE / "tracker.sh"), "--repo", repo, "--json", "get", "--task-id", key],
                         capture_output=True, text=True, timeout=15, check=True,
                         env={**os.environ, "CROSS_HARNESS_READ_CRITERIA": "1"})
    result = json.loads(raw.stdout)
    data, tracker = result["result"], result["tracker"]
    require(result["ok"] is True and result["action"] == "get", "任务读取失败")
    if tracker == "mcp-dashboard" and data.get("mode") == "mcp_bridge":
        require(data["tool"] == "get_task" and str(data["arguments"]["task_id"]) == key,
                "回读请求与任务 ID 不符")
        if data.get("workspace_id") is not None:
            require(str(data["workspace_id"]) == os.getenv("CROSS_HARNESS_WORKSPACE_ID"), "仓库工作区不符")
        data = dashboard("tasks", key)
    elif tracker == "github":
        data = dict(data, id=data["number"], status=data["state"].lower(), description=data["body"])
    elif tracker == "local":
        data = dict(data, id=data["task_id"])
    else:
        raise ValueError("未知看板")
    require(str(data["id"]) == key, "正式任务 ID 不符")
    return tracker, data


def check(repo, key):
    """核验一条任务的需求归属、状态、验收预期和直接依赖。"""
    env = os.environ
    expected = env.get("CROSS_HARNESS_REQUIREMENT_ID", "")
    key = key or env.get("CROSS_HARNESS_TASK_ID", "")
    require(re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._-]{0,63}", expected), "需要 CROSS_HARNESS_REQUIREMENT_ID")
    tracker, task = load(repo, key)
    body = task.get("description") or task.get("note") or ""
    requirement = field(body, "需求") if tracker == "github" else str(task.get("requirement_id") or "")
    require(requirement == expected, "任务所属需求与此次派工不符")
    if tracker == "mcp-dashboard":
        workspace = env.get("CROSS_HARNESS_WORKSPACE_ID", "")
        verify_workspace()
        parent = dashboard("requirements", requirement)
        require(workspace and str(task["workspace_id"]) == workspace == str(parent["workspace_id"]), "工作区不符")
        require(parent["status"] in ACTIVE, "需求状态不允许开工")
    require(task["status"] in ACTIVE and task["title"].strip(), "任务状态不允许开工或缺少标题")
    criteria = task["acceptance"] if "acceptance" in task else field(body, "验收标准")
    require(isinstance(criteria, str) and criteria.strip().lower() not in {"", "无", "待定", "todo", "tbd", "-"},
            "验收标准为空或占位符")
    if "dependencies" in task:
        deps = task["dependencies"]
        require(isinstance(deps, list), "依赖必须是数组")
    else:
        raw = field(body, "依赖")
        deps = [] if raw == "无" else re.split(r"[,，]", raw)
    for dep in deps:
        dep = str(dep).strip()
        require(dep and dep != key, "依赖为空或自引用")
        source, before = load(repo, dep)
        require(source == tracker and before.get("workspace_id") == task.get("workspace_id")
                and before["status"] == ("closed" if tracker == "github" else "done"), "依赖未完成或跨工作区")
    return dict(tracker=tracker, workspace=task.get("workspace_id"), requirement=requirement, task=key,
                title=task["title"], status=task["status"], dependencies=deps, acceptance=criteria)


def main():
    """独立核对或在同一进程内交接一次经校验的 Orca 启动。"""
    parser = argparse.ArgumentParser(allow_abbrev=False)
    parser.add_argument("--repo", default=".")
    parser.add_argument("--task-id")
    parser.add_argument("--worker-start", nargs=argparse.REMAINDER)
    args = parser.parse_args()
    try:
        receipt = check(args.repo, args.task_id)
        print("登记核验 " + json.dumps(receipt, ensure_ascii=False), file=sys.stderr, flush=True)
        if args.worker_start is not None:
            require(args.worker_start.count("--item") == 1, "Orca 需要关联一个事项 --item")
            binary = os.environ.get("ORCA_CLI_COMMAND") or "orca"
            os.execvp(binary, [binary, "orchestration", "worker-start", *args.worker_start])
    except (OSError, KeyError, ValueError, TypeError, AttributeError, json.JSONDecodeError, subprocess.SubprocessError) as error:
        if isinstance(error, subprocess.CalledProcessError) and error.stderr:
            print(str(error.stderr)[:1600], file=sys.stderr)
        reason = str(error) if type(error) is ValueError else "无法取得有效看板回执，请核对连接、编号和字段"
        sys.exit(deny(reason))


def deny(reason):
    """拒绝派工并返回统一退出码。"""
    print("登记检查失败：" + reason, file=sys.stderr)
    return 2


if __name__ == "__main__":
    main()
