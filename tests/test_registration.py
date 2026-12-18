"""真实入口与模拟 Orca 的派工前置验证，不启动代理。"""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

SKILL = Path(__file__).resolve().parents[1] / "skills/cross-harness"
GATE = SKILL / "scripts/task_gate.py"
ORCA = SKILL / "adapters/orca/scripts"


class RegistrationTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.repo = Path(tmp.name)
        self.tasks = self.repo / ".cross-harness/tasks"
        self.tasks.mkdir(parents=True)
        (self.repo / ".cross-harness.json").write_text('{"schema_version":1,"tracker":{"type":"local"}}')
        (self.repo / "spec").write_text("核实单目标查询是否实际发出。")
        stub = self.repo / "orca"
        stub.write_text('#!/bin/sh\necho "$@" >> calls\n')
        stub.chmod(0o700)
        self.env = dict(HOME=tmp.name, PATH=tmp.name + os.pathsep + os.environ["PATH"],
                        CROSS_HARNESS_REQUIREMENT_ID="R1", ORCA_CLI_COMMAND=str(stub))
        self.start = ["python3", GATE, "--task-id", "T1", "--worker-start", "--item", "5", "--spec-file", "spec"]

    def record(self, task="T1", **changes):
        data = dict(task_id=task, status="in_progress", title="查询", requirement_id="R1",
                    acceptance="查询确实出站，单项不显示内部编号", dependencies=[])
        (self.tasks / (task + ".json")).write_text(json.dumps({**data, **changes}))

    def invoke(self, command, allow=False):
        result = subprocess.run(command, cwd=self.repo, env=self.env, capture_output=True, text=True)
        self.assertEqual(result.returncode, 0 if allow else 2, result.stderr)
        if not allow:
            self.assertIn("登记", result.stderr)
            self.assertFalse((self.repo / "calls").exists())
        return result

    def test_unregistered_dispatch(self):
        self.invoke([SKILL / "scripts/runner.sh", "--runner", "subagent", "dispatch",
                     "--role", "implementer", "--spec-file", "spec"])
        self.invoke([ORCA / "dispatch-task.sh", "--task", "task_abc", "--terminal", "terminal"])
        self.invoke(self.start)

    def test_bad_records_never_launch(self):
        for bad in [dict(status="done"), dict(status="on_hold"), dict(status="blocked"),
                    dict(status="unknown"), dict(requirement_id="R2"), dict(task_id="T2"),
                    dict(acceptance=""), dict(dependencies=None), dict(dependencies=["T1"])]:
            self.record(**bad)
            self.invoke(self.start)

    def test_dependency_and_sibling(self):
        self.record(dependencies=["T2"])
        self.invoke(self.start)
        self.record("T2")
        self.invoke(self.start)
        self.record("T2", status="done")
        self.invoke(self.start, True)
        self.assertEqual((self.repo / "calls").read_text().splitlines(),
                         ["orchestration worker-start --item 5 --spec-file spec"])

    def test_missing_item_and_wrong_workspace(self):
        self.record()
        self.invoke(self.start[:5])
        (self.repo / ".cross-harness.json").write_text(
            '{"schema_version":1,"tracker":{"type":"mcp-dashboard","workspace_id":3}}')
        self.env.update(CROSS_HARNESS_WORKSPACE_ID="4", CROSS_HARNESS_REQUIREMENT_ID="1")
        self.start[3] = "131"
        self.assertIn("工作区不符", self.invoke(self.start).stderr)

    def test_config_error_is_explained(self):
        (self.repo / ".cross-harness.json").write_text("{bad")
        environment = dict(self.env)
        result = subprocess.run(self.start, cwd=self.repo, env=environment,
                                capture_output=True, text=True)
        self.assertEqual(result.returncode, 2, result.stderr)
        self.assertIn("invalid JSON config", result.stderr)
        self.assertFalse((self.repo / "calls").exists())

    def test_no_bridge_receipt(self):
        (self.repo / ".cross-harness.json").unlink()
        self.env.update(CROSS_HARNESS_WORKSPACE_ID="3", CROSS_HARNESS_REQUIREMENT_ID="21")
        self.start[3] = "131"
        self.invoke(self.start)
        self.env.update(PROJECT_DASHBOARD_MCP_BASE_URL="http://127.0.0.1:1", PROJECT_DASHBOARD_MCP_TOKEN="TEST_ONLY")
        self.assertNotIn("TEST_ONLY", self.invoke(self.start).stderr)


if __name__ == "__main__":
    unittest.main()
