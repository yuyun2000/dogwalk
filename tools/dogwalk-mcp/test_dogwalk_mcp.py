#!/usr/bin/env python3
"""dogwalk-mcp 协议、安全边界（防路径穿越/符号链接逃逸）与 Schema 校验单元测试。"""

import json
import os
import tempfile
import unittest
from datetime import datetime, timedelta
from pathlib import Path

from dogwalk_mcp import DogWalkRepository, ValidationError, handle_request


class DogWalkMCPTests(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name) / "agent"
        self.root.mkdir()
        self.repo = DogWalkRepository(self.root)

    def tearDown(self) -> None:
        self.tmp.cleanup()

    def test_ping_and_parse_and_invalid_request(self) -> None:
        resp = handle_request(self.repo, {"jsonrpc": "2.0", "id": 1, "method": "ping"})
        self.assertEqual(resp, {"jsonrpc": "2.0", "id": 1, "result": {}})

        bad = handle_request(self.repo, ["not", "an", "object"])
        self.assertEqual(bad["error"]["code"], -32600)

        bad_tool = handle_request(self.repo, {"jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": {"name": "no_such_tool"}})
        self.assertEqual(bad_tool["error"]["code"], -32602)

    def test_path_traversal_and_symlink_escape_blocked(self) -> None:
        secret = Path(self.tmp.name) / "outside_secret.txt"
        secret.write_text("TOP_SECRET", encoding="utf-8")

        (self.root / "walks").mkdir()
        (self.root / "walks" / "ok.json").write_text(json.dumps({"id": "w1"}), encoding="utf-8")
        (self.root / "index.json").write_text(json.dumps({
            "walks": [
                {
                    "walkID": "00000000-0000-0000-0000-000000000001",
                    "jsonPath": "walks/ok.json",
                    "markdownPath": "../outside_secret.txt",
                },
                {
                    "walkID": "00000000-0000-0000-0000-000000000002",
                    "jsonPath": "/etc/passwd",
                    "markdownPath": "/etc/passwd",
                },
            ]
        }), encoding="utf-8")

        res1 = self.repo.get_walk("00000000-0000-0000-0000-000000000001")
        self.assertNotIn("markdownSummary", res1)

        res2 = self.repo.get_walk("00000000-0000-0000-0000-000000000002")
        self.assertIn("error", res2)

        # trips/ 内越界符号链接必须被拒绝
        trips_dir = self.root / "trips"
        trips_dir.mkdir()
        escaped_json = Path(self.tmp.name) / "secret.json"
        escaped_json.write_text('{"title":"secret"}', encoding="utf-8")
        os.symlink(escaped_json, trips_dir / "escape.json")
        self.assertEqual(self.repo.list_trips(), [])

    def test_manifest_category_gating(self) -> None:
        (self.root / "manifest.json").write_text(json.dumps({
            "includedCategories": ["walks", "dogs"],
        }), encoding="utf-8")
        (self.root / "trips").mkdir()
        (self.root / "trips" / "t1.json").write_text('{"title":"trip"}', encoding="utf-8")
        (self.root / "socialization.json").write_text('{"items":[],"exposures":[]}', encoding="utf-8")

        self.assertEqual(self.repo.list_trips(), [])
        self.assertTrue(self.repo.get_social_progress().get("disabled"))

    def test_pending_reactions_do_not_complete_or_cross_profiles(self) -> None:
        dog = "00000000-0000-0000-0000-000000000001"
        other = "00000000-0000-0000-0000-000000000002"
        (self.root / "dogs.json").write_text(json.dumps([{"id": dog}]), encoding="utf-8")
        entries = [{"dogID": dog, "itemID": "bike", "reaction": "pending"} for _ in range(3)]
        entries.extend([{"dogID": other, "itemID": "bike", "reaction": "calm"} for _ in range(3)])
        data = {"items": [{"id": "bike", "title": "电动车"}], "exposures": entries}
        path = self.root / "socialization.json"
        path.write_text(json.dumps(data), encoding="utf-8")
        progress = self.repo.get_social_progress()
        self.assertEqual(progress["completedCount"], 0)
        self.assertEqual(progress["unconfirmedCount"], 3)
        self.assertEqual(len(progress["recentExposures"]), 3)
        for entry, reaction in zip(entries, ("curious", "calm", "afraid")):
            entry["reaction"] = reaction
        path.write_text(json.dumps(data), encoding="utf-8")
        self.assertEqual(self.repo.get_social_progress()["completedCount"], 0)
        entries[2]["reaction"] = "calm"
        path.write_text(json.dumps(data), encoding="utf-8")
        self.assertEqual(self.repo.get_social_progress(dog)["completedTitles"], ["电动车"])

    def test_calendar_day_stats_window(self) -> None:
        today = datetime.now().date()
        recent = (today - timedelta(days=2)).isoformat()
        stale = (today - timedelta(days=40)).isoformat()
        (self.root / "stats").mkdir()
        (self.root / "stats" / "daily.json").write_text(json.dumps([
            {"dayKey": recent, "walkCount": 2, "totalActiveSeconds": 1200, "totalDistanceMeters": 1000, "peeCount": 1, "poopCount": 1},
            {"dayKey": stale, "walkCount": 5, "totalActiveSeconds": 9999, "totalDistanceMeters": 9999, "peeCount": 5, "poopCount": 5},
        ]), encoding="utf-8")

        stats = self.repo.get_stats(days=14)
        self.assertEqual(stats["totals"]["walks"], 2)
        self.assertEqual(stats["activeDaysInWindow"], 1)

    def test_proposal_schema_validation(self) -> None:
        bad_theme = handle_request(self.repo, {
            "jsonrpc": "2.0", "id": 10, "method": "tools/call",
            "params": {"name": "propose_ui_layout", "arguments": {"theme": "hackedTheme"}},
        })
        self.assertTrue(bad_theme["result"].get("isError"))

        bad_stool = handle_request(self.repo, {
            "jsonrpc": "2.0", "id": 11, "method": "tools/call",
            "params": {"name": "propose_entry", "arguments": {"kind": "walkEvent", "event_type": "poop", "stool_score": 99}},
        })
        self.assertTrue(bad_stool["result"].get("isError"))

        bad_weight = handle_request(self.repo, {
            "jsonrpc": "2.0", "id": 12, "method": "tools/call",
            "params": {"name": "propose_entry", "arguments": {"kind": "weight", "weight_kg": -3}},
        })
        self.assertTrue(bad_weight["result"].get("isError"))

        ok = handle_request(self.repo, {
            "jsonrpc": "2.0", "id": 13, "method": "tools/call",
            "params": {
                "name": "propose_ui_layout",
                "arguments": {
                    "proposed_by": None,
                    "theme": "oatLatte",
                    "custom_accent_hex": "#8F6B50",
                    "watch_default_page": 1,
                    "watch_primary_metrics": ["duration", "distance", "heartRate"],
                },
            },
        })
        self.assertFalse(ok["result"].get("isError", False))
        inbox_files = list((self.root / "inbox").glob("*.json"))
        self.assertEqual(len(inbox_files), 1)
        written = json.loads(inbox_files[0].read_text(encoding="utf-8"))
        self.assertEqual(written["proposedBy"], "Agent")
        self.assertEqual(written["uiLayout"]["theme"], "oatLatte")

    def test_dashboard_geometry_and_hidden_pages(self) -> None:
        caps = self.repo.get_ui_layout()
        self.assertCountEqual(caps["supportedModuleShapes"], ["rounded", "square", "capsule", "chamfered"])
        for bad in ["oval", 1, {}]:
            with self.assertRaises(ValidationError):
                self.repo.propose_ui_layout(phone_home_modules=[{"kind": "quickActions", "enabled": True, "shape": bad}])
            with self.assertRaises(ValidationError):
                self.repo.propose_ui_layout(phone_chrome={"quickActionButtons": [{"action": "startWalk", "shape": bad}]})
        self.assertFalse(list((self.root / "inbox").glob("*.json")))
        self.repo.propose_ui_layout(
            navigation_tabs=[{"kind": tab, "enabled": False} for tab in ("walks", "settings", "dogs", "footprints")],
            phone_home_modules=[
                {"kind": "todayProgressHero", "enabled": True, "shape": "chamfered", "styleVariant": "hero"},
                {"kind": "quickActions", "enabled": False, "shape": "square"},
                {"kind": "dogProfileMini", "enabled": True, "columnSpan": 1, "shape": "rounded"},
                {"kind": "footprintsMini", "enabled": True, "columnSpan": 1},
            ],
            phone_chrome={"quickActionButtons": [{"action": "startWalk", "shape": "capsule", "prominent": True}]},
        )
        file, = (self.root / "inbox").glob("*.json")
        spec = json.loads(file.read_text(encoding="utf-8"))["uiLayout"]
        self.assertEqual([t["kind"] for t in spec["navigationTabs"] if t["enabled"]], ["walks", "settings"])
        self.assertEqual([m.get("shape") for m in spec["phoneHomeModules"]], ["chamfered", "square", "rounded", None])
        self.assertTrue(spec["phoneHomeModules"][1]["enabled"])
        self.assertEqual(spec["phoneHomeModules"][0]["styleVariant"], "hero")
        self.assertEqual(spec["phoneChrome"]["quickActionButtons"][0]["shape"], "capsule")

    def test_full_authority_ui_dsl_v2_proposal(self) -> None:
        caps = self.repo.get_ui_layout()
        self.assertEqual(caps["schemaVersion"], "2.0")
        self.assertIn("designCapabilities", caps)
        self.assertIn("liquidGlass", caps["supportedSurfaceStyles"])

        resp = handle_request(self.repo, {
            "jsonrpc": "2.0", "id": 20, "method": "tools/call",
            "params": {
                "name": "propose_ui_layout",
                "arguments": {
                    "proposed_by": "Claude Code",
                    "reason": "为 Zero 定制海盐薄荷双列仪表盘",
                    "theme_tokens": {
                        "customThemeName": "海盐薄荷",
                        "appearance": "light",
                        "surfaceStyle": "liquidGlass",
                        "typography": "rounded",
                        "density": "compact",
                        "cardCornerRadius": 22,
                        "lightPalette": {"canvasHex": "#eef7f5", "accentHex": "#1c8a72"},
                    },
                    "navigation_tabs": [
                        {"kind": "walks", "enabled": True, "customTitle": "出门"},
                        {"kind": "settings", "enabled": False},  # 必须被强保为 True
                    ],
                    "default_tab": "walks",
                    "phone_chrome": {
                        "homeTitle": "带 Zero 去",
                        "toolbarActions": ["openStats", "openManualWalk"],
                        "quickActionButtons": [{"action": "startWalk", "title": "出发！", "prominent": True}],
                    },
                    "custom_cards": [
                        {
                            "id": "zero-tips",
                            "template": "checklist",
                            "title": "出门三件套",
                            "items": [{"label": "拾便袋", "done": True}, {"label": "牵引绳", "done": False}],
                        }
                    ],
                    "phone_home_modules": [
                        {"kind": "todayProgressHero", "enabled": True, "hiddenElements": ["watchBadge"]},
                        {"kind": "customCard", "enabled": True, "columnSpan": 1, "customCardID": "zero-tips"},
                        {"kind": "footprintsMini", "enabled": True, "columnSpan": 1},
                    ],
                    "watch_accent_hex": "#1c8a72",
                    "watch_page_order": ["quickLog", "status"],  # 自动补回 controls 防锁死
                    "watch_button_labels": {"pee": "尿", "poop": "便"},
                    "watch_idle_headline": "Zero 出发",
                },
            },
        })
        self.assertFalse(resp["result"].get("isError", False))
        inbox_files = list((self.root / "inbox").glob("*.json"))
        self.assertEqual(len(inbox_files), 1)
        written = json.loads(inbox_files[0].read_text(encoding="utf-8"))
        layout = written["uiLayout"]
        self.assertEqual(layout["schemaVersion"], "2.0")
        self.assertEqual(layout["designedBy"], "Claude Code")
        self.assertEqual(layout["themeTokens"]["customThemeName"], "海盐薄荷")
        self.assertEqual(layout["themeTokens"]["lightPalette"]["accentHex"], "#1C8A72")
        settings_tab = [t for t in layout["navigationTabs"] if t["kind"] == "settings"][0]
        self.assertTrue(settings_tab["enabled"])
        self.assertIn("controls", layout["watchLayout"]["pageOrder"])
        self.assertEqual(layout["watchLayout"]["buttonLabels"]["pee"], "尿")


if __name__ == "__main__":
    unittest.main()
