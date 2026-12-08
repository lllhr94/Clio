#!/usr/bin/env python3
"""Unit tests for tools/lint.py mechanical enforcement rules."""
import json
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools"))
import lint  # noqa: E402


class LintRulesTests(unittest.TestCase):
    def setUp(self):
        self._orig_root = lint.ROOT
        self._tmp = tempfile.TemporaryDirectory()
        self.tmp_root = Path(self._tmp.name)
        lint.ROOT = self.tmp_root

    def tearDown(self):
        lint.ROOT = self._orig_root
        self._tmp.cleanup()

    def _write(self, rel_path: str, content: str) -> Path:
        full = self.tmp_root / rel_path
        full.parent.mkdir(parents=True, exist_ok=True)
        full.write_text(content, encoding="utf-8")
        return full

    def test_stepper_and_slider_banned_with_exemption(self):
        self._write(
            "App/Sources/Demo.swift",
            """
            import SwiftUI
            struct Demo: View {
                @State var n = 1
                var body: some View {
                    Stepper("Count", value: $n)
                    Slider(value: .constant(0.5))
                    Slider(value: .constant(0.5)) // lint:ui-ok
                }
            }
            """,
        )
        errors, _ = lint.ui_craft_checks()
        msgs = [m for _, _, m in errors]
        self.assertEqual(len(errors), 2)
        self.assertTrue(any("Stepper(" in m for m in msgs))
        self.assertTrue(any("Slider(" in m for m in msgs))

    def test_rounded_rectangle_continuous_handles_nested_parens(self):
        self._write(
            "App/Sources/Corner.swift",
            """
            import SwiftUI
            struct Corner: View {
                var body: some View {
                    let a = RoundedRectangle(cornerRadius: Kit.iconCorner(24 * UIScale.factor), style: .continuous)
                    let b = RoundedRectangle(cornerRadius: max(12, Ink.Radius.small))
                    let c = RoundedRectangle(cornerRadius: 8) // lint:ui-ok
                    EmptyView()
                }
            }
            """,
        )
        errors, _ = lint.ui_craft_checks()
        self.assertEqual(len(errors), 1)
        self.assertIn("style: .continuous", errors[0][2])

    def test_hard_scroll_edge_uiscreen_and_seal_color_rules(self):
        self._write(
            "App/Sources/BadUI.swift",
            """
            import SwiftUI
            struct BadUI: View {
                var body: some View {
                    Text("hi")
                        .scrollEdgeEffectStyle(.hard, for: .top)
                        .frame(width: UIScreen.main.bounds.width)
                        .foregroundStyle(Ink.seal)
                }
            }
            """,
        )
        errors, _ = lint.ui_craft_checks()
        msgs = [m for _, _, m in errors]
        self.assertEqual(len(errors), 3)
        self.assertTrue(any("scrollEdgeEffectStyle(.hard)" in m for m in msgs))
        self.assertTrue(any("UIScreen.main" in m for m in msgs))
        self.assertTrue(any("Ink.seal" in m for m in msgs))

    def test_tone_format_specifier_parity(self):
        self._write("App/Sources/Tone/zh-CN.daily.json", json.dumps({"msg": "共 %d 项：%@"}, ensure_ascii=False))
        self._write("App/Sources/Tone/zh-CN.literary.json", json.dumps({"msg": "共 %@ 项"}, ensure_ascii=False))
        errors = list(lint.dictionaries())
        self.assertEqual(len(errors), 1)
        self.assertIn("format specifiers", errors[0][2])

    def test_secret_pattern_guard(self):
        self._write("App/Sources/Leaky.swift", 'let key = "sk-1234567890abcdefghijklmnop"\n')
        self._write("App/Sources/Clean.swift", 'let label = "hello"\n')
        errors = lint.repo_integrity_checks()
        self.assertEqual(len(errors), 1)
        self.assertIn("secret/token", errors[0][2])

    def test_pet_pack_contract_and_font_ofl_checks(self):
        self._write(
            "App/Pets/demo/pack.json",
            json.dumps({
                "schema": 1,
                "author": "someone_else",
                "animations": {"idle": {"sheet": "missing.png"}},
            }),
        )
        self._write("App/Fonts/LXGW-Bad.ttf", "fake")
        self._write("App/Fonts/NoLicense-Regular.ttf", "fake")
        errors = lint.repo_integrity_checks()
        msgs = [m for _, _, m in errors]
        self.assertTrue(any("author must be 'lllhr94'" in m for m in msgs))
        self.assertTrue(any("missing sheet 'missing.png'" in m for m in msgs))
        self.assertTrue(any("reserved font name" in m for m in msgs))
        self.assertTrue(any("OFL-NoLicense.txt" in m for m in msgs))

    def test_project_yml_version_sync_and_claude_pointer(self):
        self._write(
            "App/project.yml",
            """
name: Clio
targets:
  Clio:
    info:
      properties:
        CFBundleShortVersionString: "0.38"
        CFBundleVersion: "38"
  ClioWidget:
    info:
      properties:
        CFBundleShortVersionString: "0.37"
        CFBundleVersion: "38"
  ClioShare:
    info:
      properties:
        CFBundleShortVersionString: "0.38"
        CFBundleVersion: "39"
""",
        )
        self._write("AGENTS.md", "# AGENTS\n")
        self._write("CLAUDE.md", "WRONG.md\n")
        errors = lint.repo_integrity_checks()
        msgs = [m for _, _, m in errors]
        self.assertTrue(any("CFBundleShortVersionString mismatch" in m for m in msgs))
        self.assertTrue(any("CFBundleVersion mismatch" in m for m in msgs))
        self.assertTrue(any("CLAUDE.md must point to AGENTS.md" in m for m in msgs))

    def test_ablation_failure_mode_guards_and_doc_links(self):
        self._write(
            "App/Sources/ApiMisuse.swift",
            """
            import SwiftUI
            struct ApiMisuse: View {
                var body: some View {
                    Text(L.f("a.b", 1))
                        .font(Ink.body)
                    Text(L.t("a.b", 2))
                        .font(Ink.caption)
                    Text(L.format("a.b", 3))
                        .font(Ink.body(Ink.Size.body))
                }
            }
            """,
        )
        self._write("AGENTS.md", "See [missing](docs/DOES-NOT-EXIST.md).\n")
        self._write("CLAUDE.md", "AGENTS.md\n")
        ui_errors, _ = lint.ui_craft_checks()
        ui_msgs = [m for _, _, m in ui_errors]
        self.assertEqual(len(ui_errors), 4)
        self.assertTrue(any("Ink.body/mark/serif/mono/uiMono" in m for m in ui_msgs))
        self.assertTrue(any("L.format" in m and "L.f" in m for m in ui_msgs))
        self.assertTrue(any("single key" in m for m in ui_msgs))
        self.assertTrue(any("Ink.caption" in m for m in ui_msgs))
        repo_errors = lint.repo_integrity_checks()
        self.assertTrue(any("broken local markdown link" in m for _, _, m in repo_errors))

    def test_real_repository_passes_cleanly(self):
        lint.ROOT = ROOT
        self.assertEqual(lint.main(), 0)


if __name__ == "__main__":
    unittest.main()
