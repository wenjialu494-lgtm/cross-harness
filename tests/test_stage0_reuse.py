#!/usr/bin/env python3
import re
import unittest
from pathlib import Path


SKILL = Path(__file__).resolve().parents[1] / "skills/cross-harness"


class Stage0ReuseTests(unittest.TestCase):
    def test_four_questions_and_entry_points(self):
        text = (SKILL / "SKILL.md").read_text(encoding="utf-8")
        heading = "## 第 0 关：既有规范与复用资产核对表\n"
        self.assertIn(heading, text)
        block = text.split(heading)[1].split("\n## ")[0]
        questions = re.findall(r"^> [1-4]\. (.+)$", block, re.M)
        self.assertEqual(len(questions), 4)
        for question, marker in zip(questions, ("AGENTS.md", "注册中心", "<select>", "双端贯通")):
            self.assertIn(marker, question)
        for path in ("templates/design.md", "templates/light-record.md",
                     "references/implementation-worker.md", "references/review-worker.md", "references/context-packet.md",
                     "references/standard-full-lifecycle.md", "references/bug-fix-lifecycle.md",
                     "references/acceptance-flow.md", "adapters/orca/references/supervisor-checklist.md"):
            with self.subTest(path=path):
                self.assertIn("#第-0-关既有规范与复用资产核对表", (SKILL / path).read_text(encoding="utf-8"))


if __name__ == "__main__":
    unittest.main()
