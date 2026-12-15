#!/usr/bin/env python3
"""
dogwalk-mcp — 带狗去（DogWalk）伴随开源本地 MCP Server（纯 Python 标准库，零外部依赖）

用法：
  python3 dogwalk_mcp.py /path/to/DogWalk-Agent
  或通过环境变量：DOGWALK_AGENT_DIR=/path/to/DogWalk-Agent python3 dogwalk_mcp.py

安全边界：
  - 所有只读文件访问均严格限制在 root 目录以内，拒绝绝对路径、.. 与越界符号链接。
  - 按 manifest.json.includedCategories 门控敏感类别访问。
  - 写入工具 `propose_entry` 与 `propose_ui_layout` 严格校验 Schema 后仅向 `inbox/<uuid>.json` 原子写入草案，Agent 永远不能直接修改主库。
"""

import json
import math
import os
import re
import sys
import uuid
from datetime import datetime, timedelta, timezone
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple

MAX_READ_BYTES = 10 * 1024 * 1024  # 10 MB

SUPPORTED_THEMES = ("sunlitMeadow", "oatLatte", "ultraNight", "sunsetCoast")
SUPPORTED_CORNER_STYLES = ("compact", "cozy", "plush")
SUPPORTED_APPEARANCES = ("system", "light", "dark")
SUPPORTED_SURFACE_STYLES = ("warmPaper", "liquidGlass", "softElevated", "outlinedMinimal", "tintedGradient")
SUPPORTED_TYPOGRAPHIES = ("rounded", "editorialSerif", "modernSans", "technicalMono")
SUPPORTED_DENSITIES = ("compact", "comfortable", "spacious")
SUPPORTED_MODULE_SHAPES = ("rounded", "square", "capsule", "chamfered")
SUPPORTED_MODULE_STYLES = ("standard", "compact", "minimal", "hero")
SUPPORTED_TABS = ("walks", "footprints", "dogs", "settings")
SUPPORTED_APP_ACTIONS = (
    "startWalk",
    "logPee",
    "logPoop",
    "logWater",
    "openStats",
    "openThemeSettings",
    "openManualWalk",
    "openFootprints",
    "openDogs",
    "openSettings",
)
SUPPORTED_CUSTOM_CARD_TEMPLATES = ("note", "metrics", "checklist", "progress", "actionLauncher")
SUPPORTED_PHONE_MODULES = (
    "greetingHeader",
    "weatherPawTip",
    "agentBriefing",
    "todayProgressHero",
    "quickActions",
    "standalonePotty",
    "weeklyOverviewMini",
    "dogProfileMini",
    "footprintsMini",
    "recentWalks",
    "customCard",
)
SUPPORTED_WATCH_PAGES = ("controls", "quickLog", "status")
SUPPORTED_WATCH_BUTTONS = ("pee", "poop", "social", "water")
SUPPORTED_WATCH_METRICS = ("duration", "distance", "puppyCap", "heartRate")
SUPPORTED_ENTRY_KINDS = ("walkEvent", "weight", "tripNote", "walkNote")
SUPPORTED_EVENT_TYPES = ("pee", "poop", "social", "note")
HEX_COLOR_RE = re.compile(r"^#?[0-9A-Fa-f]{6}$")
SYMBOL_RE = re.compile(r"^[A-Za-z0-9._]{1,48}$")
PALETTE_HEX_FIELDS = (
    "canvasHex",
    "canvasGradientEndHex",
    "cardHex",
    "innerChipHex",
    "cardBorderHex",
    "accentHex",
    "secondaryAccentHex",
    "primaryTextHex",
    "secondaryTextHex",
    "onAccentHex",
)


def _validate_hex(value: Any, field: str) -> str:
    if not isinstance(value, str) or not HEX_COLOR_RE.match(value.strip()):
        raise ValidationError(f"{field} 格式无效（须为 #RRGGBB）: {value}")
    return "#" + value.strip().lstrip("#").upper()


def _validate_symbol(value: Any, field: str) -> Optional[str]:
    if value is None or value == "":
        return None
    if not isinstance(value, str) or not SYMBOL_RE.match(value.strip()):
        raise ValidationError(f"{field} 不是合法的 SF Symbol 名称: {value}")
    return value.strip()


def _validate_palette_override(obj: Any, field: str) -> Dict[str, str]:
    if not isinstance(obj, dict):
        raise ValidationError(f"{field} 必须为色板字典")
    out: Dict[str, str] = {}
    for k, v in obj.items():
        if k not in PALETTE_HEX_FIELDS:
            raise ValidationError(f"{field} 包含不支持的色板字段: {k}")
        if v is not None and v != "":
            out[k] = _validate_hex(v, f"{field}.{k}")
    return out


class ValidationError(ValueError):
    """MCP 工具参数校验失败。"""


def _validate_uuid(value: Optional[str], field: str) -> Optional[str]:
    if value is None:
        return None
    if not isinstance(value, str):
        raise ValidationError(f"{field} 必须为 UUID 字符串")
    try:
        return str(uuid.UUID(value))
    except ValueError as exc:
        raise ValidationError(f"{field} 不是合法的 UUID: {value}") from exc


def _non_empty_str(value: Any, default: str, max_len: int = 120) -> str:
    if not isinstance(value, str):
        return default
    cleaned = value.strip()
    return cleaned[:max_len] if cleaned else default


class DogWalkRepository:
    def __init__(self, root: Path):
        self.root = root.expanduser().resolve()

    def _safe_resolve(self, rel: str) -> Optional[Path]:
        if not isinstance(rel, str) or not rel or rel.startswith("/") or "\\" in rel:
            return None
        candidate = Path(rel)
        if candidate.is_absolute() or ".." in candidate.parts:
            return None
        joined = self.root / candidate
        try:
            resolved = joined.resolve(strict=False)
        except OSError:
            return None
        try:
            resolved.relative_to(self.root)
        except ValueError:
            return None
        # 若路径含指向目录外的符号链接，resolved.relative_to(self.root) 已拦截
        return resolved

    def _safe_read_text(self, rel: str) -> Optional[str]:
        p = self._safe_resolve(rel)
        if p is None or not p.exists() or not p.is_file():
            return None
        try:
            if p.stat().st_size > MAX_READ_BYTES:
                return None
            return p.read_text(encoding="utf-8")
        except OSError:
            return None

    def _read_json(self, rel: str, default: Any = None) -> Any:
        raw = self._safe_read_text(rel)
        if raw is None:
            return default
        try:
            return json.loads(raw)
        except json.JSONDecodeError:
            return default

    def _category_enabled(self, category: str) -> bool:
        m = self._read_json("manifest.json", None)
        if not isinstance(m, dict):
            return True
        cats = m.get("includedCategories")
        if not isinstance(cats, list):
            return True
        return category in cats

    def manifest(self) -> Dict[str, Any]:
        m = self._read_json("manifest.json", None)
        if not isinstance(m, dict):
            return {"error": f"目录 {self.root} 中尚未找到 manifest.json"}
        return m

    def list_dogs(self) -> List[Dict[str, Any]]:
        data = self._read_json("dogs.json", [])
        return data if isinstance(data, list) else []

    def list_walks(self, limit: int = 20, city: Optional[str] = None, walker: Optional[str] = None) -> List[Dict[str, Any]]:
        idx = self._read_json("index.json", {"walks": []})
        walks = idx.get("walks", []) if isinstance(idx, dict) else []
        if city:
            walks = [w for w in walks if city.lower() in (w.get("cityName") or "").lower()]
        if walker:
            walks = [w for w in walks if walker.lower() in (w.get("walkerName") or "").lower()]
        clamped = max(1, min(int(limit), 200))
        return walks[:clamped]

    def get_walk(self, walk_id: str, include_markdown: bool = True) -> Dict[str, Any]:
        if not isinstance(walk_id, str) or not walk_id.strip():
            raise ValidationError("walk_id 不能为空")
        idx = self._read_json("index.json", {"walks": []})
        walks = idx.get("walks", []) if isinstance(idx, dict) else []
        for entry in walks:
            if str(entry.get("walkID", "")).lower() == walk_id.strip().lower():
                json_path = entry.get("jsonPath")
                if not isinstance(json_path, str) or self._safe_resolve(json_path) is None:
                    return {"error": "索引中的记录路径非法，已拒绝读取"}
                data = self._read_json(json_path, {})
                if not isinstance(data, dict):
                    data = {}
                if include_markdown and isinstance(entry.get("markdownPath"), str):
                    if self._safe_resolve(entry["markdownPath"]) is not None:
                        md = self._safe_read_text(entry["markdownPath"])
                        if md is not None:
                            data["markdownSummary"] = md
                return data
        return {"error": f"未找到 walkID={walk_id}"}

    def get_stats(self, days: int = 14) -> Dict[str, Any]:
        clamped_days = max(1, min(int(days), 365))
        all_daily = self._read_json("stats/daily.json", [])
        if not isinstance(all_daily, list):
            all_daily = []

        # 按真实自然日窗口过滤（而非截取前 N 条有记录日）
        today_local = datetime.now().date()
        cutoff_key = (today_local - timedelta(days=clamped_days - 1)).isoformat()
        filtered = [
            d for d in all_daily
            if isinstance(d, dict) and isinstance(d.get("dayKey"), str) and d["dayKey"] >= cutoff_key
        ]
        filtered.sort(key=lambda d: d["dayKey"], reverse=True)

        return {
            "manifest": self.manifest(),
            "windowDays": clamped_days,
            "cutoffDayKey": cutoff_key,
            "activeDaysInWindow": len(filtered),
            "daily": filtered,
            "totals": {
                "walks": sum(d.get("walkCount", 0) for d in filtered),
                "activeMinutes": round(sum(d.get("totalActiveSeconds", 0) for d in filtered) / 60.0, 1),
                "distanceKm": round(sum(d.get("totalDistanceMeters", 0.0) for d in filtered) / 1000.0, 2),
                "peeCount": sum(d.get("peeCount", 0) for d in filtered),
                "poopCount": sum(d.get("poopCount", 0) for d in filtered),
            },
        }

    def list_places(self) -> List[Dict[str, Any]]:
        data = self._read_json("places.json", [])
        return data if isinstance(data, list) else []

    def list_trips(self) -> List[Dict[str, Any]]:
        if not self._category_enabled("trips"):
            return []
        trips_dir = self._safe_resolve("trips")
        if trips_dir is None or not trips_dir.exists() or not trips_dir.is_dir():
            return []
        result = []
        for f in sorted(trips_dir.glob("*.json")):
            try:
                resolved = f.resolve(strict=True)
                resolved.relative_to(self.root)
                if not resolved.is_file() or resolved.stat().st_size > MAX_READ_BYTES:
                    continue
                obj = json.loads(resolved.read_text(encoding="utf-8"))
                if isinstance(obj, dict):
                    result.append(obj)
            except Exception:
                continue
        result.sort(key=lambda t: str(t.get("startDate", "")), reverse=True)
        return result

    def get_social_progress(self, dog_id: Optional[str] = None) -> Dict[str, Any]:
        if not self._category_enabled("socialization"):
            return {"disabled": True, "note": "用户已在隐私设置中关闭社会化清单导出"}
        normalized_dog_id = _validate_uuid(dog_id, "dog_id") if dog_id else None
        payload = self._read_json("socialization.json", {"items": [], "exposures": []})
        if not isinstance(payload, dict):
            payload = {"items": [], "exposures": []}
        items = payload.get("items", []) if isinstance(payload.get("items"), list) else []
        exposures = payload.get("exposures", []) if isinstance(payload.get("exposures"), list) else []
        exposures.sort(key=lambda e: str(e.get("date", "")), reverse=True)

        if normalized_dog_id:
            target_exposures = [e for e in exposures if str(e.get("dogID", "")).lower() == normalized_dog_id.lower()]
            return self._summarize_social(items, target_exposures, dog_id=normalized_dog_id)

        dogs = self.list_dogs()
        if len(dogs) > 1:
            per_dog = []
            for d in dogs:
                did = str(d.get("id", ""))
                sub = [e for e in exposures if str(e.get("dogID", "")).lower() == did.lower()]
                summary = self._summarize_social(items, sub, dog_id=did)
                summary["dogName"] = d.get("name", "")
                per_dog.append(summary)
            return {"totalItems": len(items), "byDog": per_dog}

        did = dogs[0].get("id") if dogs else None
        matching = [e for e in exposures if did and str(e.get("dogID", "")).lower() == str(did).lower()]
        return self._summarize_social(items, matching, dog_id=did)

    def _summarize_social(self, items: List[Dict[str, Any]], exposures: List[Dict[str, Any]], dog_id: Optional[str]) -> Dict[str, Any]:
        pos_counts: Dict[str, int] = {}
        for exp in exposures:
            if exp.get("reaction") in ("calm", "curious"):
                key = str(exp.get("itemID", "")).lower()
                pos_counts[key] = pos_counts.get(key, 0) + 1
        completed = [i["title"] for i in items if pos_counts.get(str(i.get("id", "")).lower(), 0) >= 3]
        pending = [i["title"] for i in items if pos_counts.get(str(i.get("id", "")).lower(), 0) < 3]
        return {
            "dogID": dog_id,
            "totalItems": len(items),
            "completedCount": len(completed),
            "completedTitles": completed,
            "unconfirmedCount": sum(1 for e in exposures if e.get("reaction") in (None, "pending")),
            "pendingSample": pending[:20],
            "recentExposures": exposures[:15],
        }

    def search_walks(self, query: str, limit: int = 15) -> List[Dict[str, Any]]:
        clamped = max(1, min(int(limit), 100))
        q = (query or "").strip().lower()
        if not q:
            return self.list_walks(limit=clamped)
        idx = self._read_json("index.json", {"walks": []})
        walks = idx.get("walks", []) if isinstance(idx, dict) else []
        matches = []
        for entry in walks:
            md_path = entry.get("markdownPath", "")
            md = self._safe_read_text(md_path) if isinstance(md_path, str) else ""
            haystack = " ".join([
                str(entry.get("placeName") or ""),
                str(entry.get("cityName") or ""),
                str(entry.get("walkerName") or ""),
                md or "",
            ]).lower()
            if q in haystack:
                matches.append(entry)
                if len(matches) >= clamped:
                    break
        return matches

    def get_ui_layout(self) -> Dict[str, Any]:
        current = self._read_json("ui_layout.json", None)
        return {
            "schemaVersion": "2.0",
            "currentLayout": current,
            "supportedThemes": list(SUPPORTED_THEMES),
            "supportedCornerStyles": list(SUPPORTED_CORNER_STYLES),
            "supportedAppearances": list(SUPPORTED_APPEARANCES),
            "supportedSurfaceStyles": list(SUPPORTED_SURFACE_STYLES),
            "supportedTypographies": list(SUPPORTED_TYPOGRAPHIES),
            "supportedDensities": list(SUPPORTED_DENSITIES),
            "supportedModuleShapes": list(SUPPORTED_MODULE_SHAPES),
            "supportedModuleStyles": list(SUPPORTED_MODULE_STYLES),
            "supportedTabs": list(SUPPORTED_TABS),
            "supportedAppActions": list(SUPPORTED_APP_ACTIONS),
            "supportedPhoneHomeModules": list(SUPPORTED_PHONE_MODULES),
            "supportedCustomCardTemplates": list(SUPPORTED_CUSTOM_CARD_TEMPLATES),
            "supportedWatchPages": list(SUPPORTED_WATCH_PAGES),
            "supportedWatchQuickButtons": list(SUPPORTED_WATCH_BUTTONS),
            "supportedWatchMetrics": list(SUPPORTED_WATCH_METRICS),
            "designCapabilities": {
                "theme_tokens": {
                    "fields": ["customThemeName", "appearance", "surfaceStyle", "typography", "density", "cardCornerRadius(8..32)", "shadowIntensity(0..1.5)", "lightPalette", "darkPalette"],
                    "paletteFields": list(PALETTE_HEX_FIELDS),
                },
                "navigation_tabs": "数组，每项 {kind, enabled, customTitle?, customSymbol?}。walks 和 settings 常驻，隐藏的足迹和狗狗仍可从首页更多进入。",
                "phone_chrome": "{homeTitle?, toolbarActions?, quickActionButtons?: [{action, title?, icon?, tintHex?, shape?, prominent?}]}",
                "phone_home_modules": "数组，每项 {kind, enabled, customTitle?, styleVariant?, shape?, columnSpan?(1=半宽双列,2=全宽), hiddenElements?, maxItems?, customCardID?}。隐藏内置项时显式写 enabled=false，quickActions 及开始按钮保留。",
                "hiddenElementsByModule": {
                    "greetingHeader": ["headline", "subtitle"],
                    "weatherPawTip": ["detail"],
                    "todayProgressHero": ["ringGauge", "avatar", "ageBadge", "walkCount", "watchBadge", "pottyPills"],
                    "quickActions": ["pee", "poop"],
                    "recentWalks": ["walkerName", "photoIcon", "sourceBadge", "pottyCounts"],
                },
                "custom_cards": "最多 8 张原创卡片，每项 {id, template, title, subtitle?, badge?, icon?, accentHex?, backgroundHex?, progressValue?, items?: [{label, value?, icon?, done?, action?, tintHex?}]}，配合 phone_home_modules 中 kind='customCard' + customCardID 放置任意位置或双列并排。",
                "watch_layout": "支持 watch_accent_hex, watch_background_hex, watch_page_order, watch_default_page, watch_quick_buttons, watch_button_labels, watch_primary_metrics, watch_quick_social_titles, watch_idle_headline, watch_idle_tip, watch_show_idle_tip, watch_compact_metrics。",
            },
        }

    def propose_ui_layout(
        self,
        proposed_by: Any = "Agent",
        reason: Optional[str] = None,
        theme: Optional[str] = None,
        custom_accent_hex: Optional[str] = None,
        corner_style: Optional[str] = None,
        custom_greeting: Optional[str] = None,
        briefing_title: Optional[str] = None,
        briefing_message: Optional[str] = None,
        briefing_badge: Optional[str] = None,
        clear_briefing: bool = False,
        theme_tokens: Optional[Dict[str, Any]] = None,
        navigation_tabs: Optional[List[Dict[str, Any]]] = None,
        default_tab: Optional[str] = None,
        phone_chrome: Optional[Dict[str, Any]] = None,
        custom_cards: Optional[List[Dict[str, Any]]] = None,
        phone_home_modules: Optional[List[Dict[str, Any]]] = None,
        watch_default_page: Optional[int] = None,
        watch_quick_buttons: Optional[List[str]] = None,
        watch_primary_metrics: Optional[List[str]] = None,
        watch_quick_social_titles: Optional[List[str]] = None,
        watch_idle_tip: Optional[str] = None,
        watch_accent_hex: Optional[str] = None,
        watch_background_hex: Optional[str] = None,
        watch_page_order: Optional[List[str]] = None,
        watch_button_labels: Optional[Dict[str, str]] = None,
        watch_idle_headline: Optional[str] = None,
        watch_show_idle_tip: Optional[bool] = None,
        watch_compact_metrics: Optional[bool] = None,
    ) -> Dict[str, Any]:
        proposer = _non_empty_str(proposed_by, "Agent", max_len=32)
        now = datetime.now(timezone.utc).replace(microsecond=0).isoformat().replace("+00:00", "Z")

        default_watch = {
            "defaultActivePage": 1,
            "quickButtons": ["pee", "poop", "social"],
            "quickSocialTitles": ["小型犬", "大型犬", "电动车", "小孩", "汽车近距离经过", "草地", "乘电梯", "外卖骑手"],
            "primaryMetrics": ["duration", "distance", "puppyCap"],
        }
        existing = self._read_json("ui_layout.json", None)
        base: Dict[str, Any] = existing if isinstance(existing, dict) else {}
        base["schemaVersion"] = "2.0"
        base["designedBy"] = proposer
        base.setdefault("theme", "sunlitMeadow")
        base.setdefault("cornerStyle", "cozy")
        base.setdefault(
            "phoneHomeModules",
            [{"kind": m, "enabled": m not in ("dogProfileMini", "footprintsMini")} for m in SUPPORTED_PHONE_MODULES if m != "customCard"],
        )
        if not isinstance(base.get("watchLayout"), dict):
            base["watchLayout"] = dict(default_watch)
        else:
            for k, v in default_watch.items():
                base["watchLayout"].setdefault(k, v)

        if theme is not None:
            if theme not in SUPPORTED_THEMES:
                raise ValidationError(f"不支持的 theme: {theme}，可选值：{SUPPORTED_THEMES}")
            base["theme"] = theme
        if custom_accent_hex is not None:
            if custom_accent_hex == "":
                base.pop("customAccentHex", None)
            else:
                base["customAccentHex"] = _validate_hex(custom_accent_hex, "custom_accent_hex")
        if corner_style is not None:
            if corner_style not in SUPPORTED_CORNER_STYLES:
                raise ValidationError(f"不支持的 corner_style: {corner_style}，可选值：{SUPPORTED_CORNER_STYLES}")
            base["cornerStyle"] = corner_style
        if custom_greeting is not None:
            if not isinstance(custom_greeting, str):
                raise ValidationError("custom_greeting 必须为字符串")
            trimmed = custom_greeting.strip()[:60]
            if trimmed:
                base["customGreeting"] = trimmed
            else:
                base.pop("customGreeting", None)

        if clear_briefing:
            base.pop("agentBriefing", None)
        elif briefing_title is not None or briefing_message is not None:
            if not (isinstance(briefing_title, str) and briefing_title.strip() and isinstance(briefing_message, str) and briefing_message.strip()):
                raise ValidationError("更新每日贴士卡时 briefing_title 与 briefing_message 均须为非空字符串")
            base["agentBriefing"] = {
                "title": briefing_title.strip()[:60],
                "message": briefing_message.strip()[:280],
                "badge": briefing_badge.strip()[:20] if isinstance(briefing_badge, str) and briefing_badge.strip() else None,
                "updatedBy": proposer,
                "updatedAt": now,
            }

        # v2: 完整视觉 Design Tokens
        if theme_tokens is not None:
            if not isinstance(theme_tokens, dict):
                raise ValidationError("theme_tokens 必须为对象")
            tt: Dict[str, Any] = dict(base.get("themeTokens") or {}) if isinstance(base.get("themeTokens"), dict) else {}
            if "customThemeName" in theme_tokens:
                v = theme_tokens["customThemeName"]
                if v is None or v == "":
                    tt.pop("customThemeName", None)
                elif isinstance(v, str):
                    tt["customThemeName"] = v.strip()[:24]
                else:
                    raise ValidationError("theme_tokens.customThemeName 必须为字符串")
            if "appearance" in theme_tokens and theme_tokens["appearance"] is not None:
                if theme_tokens["appearance"] not in SUPPORTED_APPEARANCES:
                    raise ValidationError(f"不支持的 appearance: {theme_tokens['appearance']}")
                tt["appearance"] = theme_tokens["appearance"]
            if "surfaceStyle" in theme_tokens and theme_tokens["surfaceStyle"] is not None:
                if theme_tokens["surfaceStyle"] not in SUPPORTED_SURFACE_STYLES:
                    raise ValidationError(f"不支持的 surfaceStyle: {theme_tokens['surfaceStyle']}")
                tt["surfaceStyle"] = theme_tokens["surfaceStyle"]
            if "typography" in theme_tokens and theme_tokens["typography"] is not None:
                if theme_tokens["typography"] not in SUPPORTED_TYPOGRAPHIES:
                    raise ValidationError(f"不支持的 typography: {theme_tokens['typography']}")
                tt["typography"] = theme_tokens["typography"]
            if "density" in theme_tokens and theme_tokens["density"] is not None:
                if theme_tokens["density"] not in SUPPORTED_DENSITIES:
                    raise ValidationError(f"不支持的 density: {theme_tokens['density']}")
                tt["density"] = theme_tokens["density"]
            if "cardCornerRadius" in theme_tokens and theme_tokens["cardCornerRadius"] is not None:
                r = theme_tokens["cardCornerRadius"]
                if isinstance(r, bool) or not isinstance(r, (int, float)) or not math.isfinite(float(r)) or not (8 <= float(r) <= 32):
                    raise ValidationError("theme_tokens.cardCornerRadius 须为 8 至 32 的数值")
                tt["cardCornerRadius"] = float(r)
            if "shadowIntensity" in theme_tokens and theme_tokens["shadowIntensity"] is not None:
                s = theme_tokens["shadowIntensity"]
                if isinstance(s, bool) or not isinstance(s, (int, float)) or not math.isfinite(float(s)) or not (0 <= float(s) <= 1.5):
                    raise ValidationError("theme_tokens.shadowIntensity 须为 0 至 1.5 的数值")
                tt["shadowIntensity"] = float(s)
            if "lightPalette" in theme_tokens:
                if theme_tokens["lightPalette"] is None:
                    tt.pop("lightPalette", None)
                else:
                    tt["lightPalette"] = _validate_palette_override(theme_tokens["lightPalette"], "theme_tokens.lightPalette")
            if "darkPalette" in theme_tokens:
                if theme_tokens["darkPalette"] is None:
                    tt.pop("darkPalette", None)
                else:
                    tt["darkPalette"] = _validate_palette_override(theme_tokens["darkPalette"], "theme_tokens.darkPalette")
            base["themeTokens"] = tt

        # v2: 底部导航 Tab 编排
        if navigation_tabs is not None:
            if not isinstance(navigation_tabs, list) or not navigation_tabs:
                raise ValidationError("navigation_tabs 必须为非空数组")
            cleaned_tabs = []
            seen_t = set()
            for item in navigation_tabs:
                if not isinstance(item, dict) or item.get("kind") not in SUPPORTED_TABS or not isinstance(item.get("enabled"), bool):
                    raise ValidationError(f"navigation_tabs 包含无效项: {item}")
                k = item["kind"]
                if k in seen_t:
                    continue
                seen_t.add(k)
                entry: Dict[str, Any] = {"kind": k, "enabled": True if k in ("walks", "settings") else item["enabled"]}
                if isinstance(item.get("customTitle"), str) and item["customTitle"].strip():
                    entry["customTitle"] = item["customTitle"].strip()[:12]
                sym = _validate_symbol(item.get("customSymbol"), "navigation_tabs.customSymbol")
                if sym:
                    entry["customSymbol"] = sym
                cleaned_tabs.append(entry)
            base["navigationTabs"] = cleaned_tabs

        if default_tab is not None:
            if default_tab not in SUPPORTED_TABS:
                raise ValidationError(f"不支持的 default_tab: {default_tab}")
            base["defaultTab"] = default_tab

        # v2: 首页顶部标题、工具栏与快捷按钮编排
        if phone_chrome is not None:
            if not isinstance(phone_chrome, dict):
                raise ValidationError("phone_chrome 必须为对象")
            chrome: Dict[str, Any] = {}
            if isinstance(phone_chrome.get("homeTitle"), str) and phone_chrome["homeTitle"].strip():
                chrome["homeTitle"] = phone_chrome["homeTitle"].strip()[:18]
            if "toolbarActions" in phone_chrome and phone_chrome["toolbarActions"] is not None:
                tb = phone_chrome["toolbarActions"]
                if not isinstance(tb, list):
                    raise ValidationError("phone_chrome.toolbarActions 必须为数组")
                for a in tb:
                    if a not in SUPPORTED_APP_ACTIONS:
                        raise ValidationError(f"不支持的 toolbarAction: {a}")
                chrome["toolbarActions"] = list(dict.fromkeys(tb))[:4]
            if "quickActionButtons" in phone_chrome and phone_chrome["quickActionButtons"] is not None:
                qbs = phone_chrome["quickActionButtons"]
                if not isinstance(qbs, list):
                    raise ValidationError("phone_chrome.quickActionButtons 必须为数组")
                cleaned_qbs = []
                for idx, btn in enumerate(qbs[:6]):
                    if not isinstance(btn, dict) or btn.get("action") not in SUPPORTED_APP_ACTIONS:
                        raise ValidationError(f"quickActionButtons 包含无效项: {btn}")
                    b_out: Dict[str, Any] = {
                        "id": str(btn.get("id") or f"qa-{idx}-{btn['action']}")[:40],
                        "action": btn["action"],
                        "prominent": bool(btn.get("prominent", False)),
                    }
                    if isinstance(btn.get("title"), str) and btn["title"].strip():
                        b_out["title"] = btn["title"].strip()[:20]
                    sym = _validate_symbol(btn.get("icon"), "quickActionButtons.icon")
                    if sym:
                        b_out["icon"] = sym
                    if btn.get("tintHex"):
                        b_out["tintHex"] = _validate_hex(btn["tintHex"], "quickActionButtons.tintHex")
                    if btn.get("shape") is not None:
                        if btn["shape"] not in SUPPORTED_MODULE_SHAPES:
                            raise ValidationError(f"quickActionButtons[{idx}].shape 需使用已支持的形状")
                        b_out["shape"] = btn["shape"]
                    cleaned_qbs.append(b_out)
                chrome["quickActionButtons"] = cleaned_qbs
            base["phoneChrome"] = chrome

        # v2: Agent 原创自定义卡片（最多 8 张）
        if custom_cards is not None:
            if not isinstance(custom_cards, list):
                raise ValidationError("custom_cards 必须为数组")
            cleaned_cards = []
            seen_cids = set()
            for c in custom_cards[:8]:
                if not isinstance(c, dict):
                    raise ValidationError(f"custom_cards 项必须为对象: {c}")
                cid = str(c.get("id") or "").strip()[:40]
                title = str(c.get("title") or "").strip()[:40]
                tmpl = c.get("template", "note")
                if not cid or not title or cid in seen_cids:
                    raise ValidationError(f"custom_cards 缺少唯一 id 或非空 title: {c}")
                if tmpl not in SUPPORTED_CUSTOM_CARD_TEMPLATES:
                    raise ValidationError(f"不支持的卡片模板 template: {tmpl}")
                seen_cids.add(cid)
                card_out: Dict[str, Any] = {"id": cid, "template": tmpl, "title": title, "items": []}
                if isinstance(c.get("subtitle"), str) and c["subtitle"].strip():
                    card_out["subtitle"] = c["subtitle"].strip()[:160]
                if isinstance(c.get("badge"), str) and c["badge"].strip():
                    card_out["badge"] = c["badge"].strip()[:20]
                sym = _validate_symbol(c.get("icon"), "custom_cards.icon")
                if sym:
                    card_out["icon"] = sym
                if c.get("accentHex"):
                    card_out["accentHex"] = _validate_hex(c["accentHex"], "custom_cards.accentHex")
                if c.get("backgroundHex"):
                    card_out["backgroundHex"] = _validate_hex(c["backgroundHex"], "custom_cards.backgroundHex")
                if c.get("progressValue") is not None:
                    pv = c["progressValue"]
                    if isinstance(pv, bool) or not isinstance(pv, (int, float)) or not math.isfinite(float(pv)):
                        raise ValidationError("custom_cards.progressValue 须为 0..1 数值")
                    card_out["progressValue"] = max(0.0, min(1.0, float(pv)))
                raw_items = c.get("items") or []
                if not isinstance(raw_items, list):
                    raise ValidationError("custom_cards.items 必须为数组")
                for i_idx, it in enumerate(raw_items[:8]):
                    if not isinstance(it, dict) or not isinstance(it.get("label"), str) or not it["label"].strip():
                        raise ValidationError(f"custom_cards.items 包含无效项: {it}")
                    it_out: Dict[str, Any] = {
                        "id": str(it.get("id") or f"{cid}-item-{i_idx}")[:40],
                        "label": it["label"].strip()[:40],
                    }
                    if isinstance(it.get("value"), str) and it["value"].strip():
                        it_out["value"] = it["value"].strip()[:30]
                    isym = _validate_symbol(it.get("icon"), "custom_cards.items.icon")
                    if isym:
                        it_out["icon"] = isym
                    if isinstance(it.get("done"), bool):
                        it_out["done"] = it["done"]
                    if it.get("action") is not None:
                        if it["action"] not in SUPPORTED_APP_ACTIONS:
                            raise ValidationError(f"custom_cards.items 不支持的 action: {it['action']}")
                        it_out["action"] = it["action"]
                    if it.get("tintHex"):
                        it_out["tintHex"] = _validate_hex(it["tintHex"], "custom_cards.items.tintHex")
                    card_out["items"].append(it_out)
                cleaned_cards.append(card_out)
            base["customCards"] = cleaned_cards

        # v2: 首页模块编排（含双列 columnSpan、子元素隐藏 hiddenElements、customTitle、maxItems、customCardID）
        if phone_home_modules is not None:
            if not isinstance(phone_home_modules, list):
                raise ValidationError("phone_home_modules 必须为对象数组")
            validated_modules = []
            for item in phone_home_modules:
                if not isinstance(item, dict) or item.get("kind") not in SUPPORTED_PHONE_MODULES or not isinstance(item.get("enabled"), bool):
                    raise ValidationError(f"phone_home_modules 包含无效项: {item}")
                m_out: Dict[str, Any] = {"kind": item["kind"], "enabled": item["kind"] == "quickActions" or item["enabled"]}
                if isinstance(item.get("customTitle"), str) and item["customTitle"].strip():
                    m_out["customTitle"] = item["customTitle"].strip()[:32]
                if item.get("shape") is not None:
                    if item["shape"] not in SUPPORTED_MODULE_SHAPES:
                        raise ValidationError("phone_home_modules.shape 需使用已支持的形状")
                    m_out["shape"] = item["shape"]
                if item.get("styleVariant") is not None:
                    if item["styleVariant"] not in SUPPORTED_MODULE_STYLES:
                        raise ValidationError("phone_home_modules.styleVariant 需使用已支持的布局样式")
                    m_out["styleVariant"] = item["styleVariant"]
                if item.get("columnSpan") is not None:
                    span = item["columnSpan"]
                    if span not in (1, 2) or isinstance(span, bool):
                        raise ValidationError("phone_home_modules.columnSpan 必须为 1 或 2")
                    m_out["columnSpan"] = span
                if item.get("hiddenElements") is not None:
                    he = item["hiddenElements"]
                    if not isinstance(he, list) or not all(isinstance(x, str) for x in he):
                        raise ValidationError("phone_home_modules.hiddenElements 必须为字符串数组")
                    m_out["hiddenElements"] = [x.strip()[:30] for x in he if x.strip()][:12]
                if item.get("maxItems") is not None:
                    mi = item["maxItems"]
                    if isinstance(mi, bool) or not isinstance(mi, int) or not (1 <= mi <= 100):
                        raise ValidationError("phone_home_modules.maxItems 必须为 1..100 的整数")
                    m_out["maxItems"] = mi
                if item["kind"] == "customCard":
                    cid = str(item.get("customCardID") or "").strip()
                    if not cid:
                        raise ValidationError("kind='customCard' 必须提供 customCardID")
                    m_out["customCardID"] = cid[:40]
                validated_modules.append(m_out)
            base["phoneHomeModules"] = validated_modules

        # v2: Apple Watch 全权限编排
        wl = base["watchLayout"]
        if watch_default_page is not None:
            if not isinstance(watch_default_page, int) or isinstance(watch_default_page, bool) or not (0 <= watch_default_page <= 2):
                raise ValidationError("watch_default_page 必须为 0、1 或 2")
            wl["defaultActivePage"] = watch_default_page
        if watch_quick_buttons is not None:
            if not isinstance(watch_quick_buttons, list) or not watch_quick_buttons:
                raise ValidationError("watch_quick_buttons 必须为非空数组")
            for b in watch_quick_buttons:
                if b not in SUPPORTED_WATCH_BUTTONS:
                    raise ValidationError(f"不支持的 watch_quick_buttons 项: {b}")
            wl["quickButtons"] = list(dict.fromkeys(watch_quick_buttons))
        if watch_primary_metrics is not None:
            if not isinstance(watch_primary_metrics, list) or not watch_primary_metrics:
                raise ValidationError("watch_primary_metrics 必须为非空数组")
            for m in watch_primary_metrics:
                if m not in SUPPORTED_WATCH_METRICS:
                    raise ValidationError(f"不支持的 watch_primary_metrics 项: {m}")
            wl["primaryMetrics"] = list(dict.fromkeys(watch_primary_metrics))
        if watch_quick_social_titles is not None:
            if not isinstance(watch_quick_social_titles, list):
                raise ValidationError("watch_quick_social_titles 必须为字符串数组")
            cleaned_titles = [t.strip()[:30] for t in watch_quick_social_titles if isinstance(t, str) and t.strip()]
            if not cleaned_titles:
                raise ValidationError("watch_quick_social_titles 至少包含 1 个非空项")
            wl["quickSocialTitles"] = list(dict.fromkeys(cleaned_titles))[:20]
        if watch_idle_tip is not None:
            if not isinstance(watch_idle_tip, str):
                raise ValidationError("watch_idle_tip 必须为字符串")
            trimmed_tip = watch_idle_tip.strip()[:50]
            if trimmed_tip:
                wl["idleTipText"] = trimmed_tip
            else:
                wl.pop("idleTipText", None)
        if watch_accent_hex is not None:
            if watch_accent_hex == "":
                wl.pop("accentHex", None)
            else:
                wl["accentHex"] = _validate_hex(watch_accent_hex, "watch_accent_hex")
        if watch_background_hex is not None:
            if watch_background_hex == "":
                wl.pop("backgroundHex", None)
            else:
                wl["backgroundHex"] = _validate_hex(watch_background_hex, "watch_background_hex")
        if watch_page_order is not None:
            if not isinstance(watch_page_order, list) or not watch_page_order:
                raise ValidationError("watch_page_order 必须为非空数组")
            for p in watch_page_order:
                if p not in SUPPORTED_WATCH_PAGES:
                    raise ValidationError(f"不支持的 watch_page_order 项: {p}")
            dedup_pages = list(dict.fromkeys(watch_page_order))
            if "controls" not in dedup_pages:
                dedup_pages.insert(0, "controls")
            wl["pageOrder"] = dedup_pages
        if watch_button_labels is not None:
            if not isinstance(watch_button_labels, dict):
                raise ValidationError("watch_button_labels 必须为字典")
            cleaned_labels = {}
            for k, v in watch_button_labels.items():
                if k not in SUPPORTED_WATCH_BUTTONS or not isinstance(v, str) or not v.strip():
                    raise ValidationError(f"watch_button_labels 包含无效项: {k}={v}")
                cleaned_labels[k] = v.strip()[:8]
            wl["buttonLabels"] = cleaned_labels
        if watch_idle_headline is not None:
            if not isinstance(watch_idle_headline, str):
                raise ValidationError("watch_idle_headline 必须为字符串")
            trimmed_hl = watch_idle_headline.strip()[:20]
            if trimmed_hl:
                wl["idleHeadline"] = trimmed_hl
            else:
                wl.pop("idleHeadline", None)
        if watch_show_idle_tip is not None:
            wl["showIdleTip"] = bool(watch_show_idle_tip)
        if watch_compact_metrics is not None:
            wl["compactMetrics"] = bool(watch_compact_metrics)

        base["updatedAt"] = now

        pid = str(uuid.uuid4())
        proposal = {
            "id": pid,
            "createdAt": now,
            "proposedBy": proposer,
            "kind": "uiLayout",
            "text": _non_empty_str(reason, "全面定制手机与手表界面设计", max_len=200),
            "uiLayout": base,
            "timestamp": now,
        }
        dst = self._write_inbox_proposal(pid, proposal)
        return {
            "status": "queued_for_user_approval",
            "proposalID": pid,
            "path": str(dst),
            "note": "已投递全权限声明式界面设计方案（v2.0）至 inbox/。若用户在 App 中开启了「最高权限托管」，回到前台将自动应用并同步手表；否则在「设置 → Agent 开放读取」一键采纳生效。",
        }

    def propose_entry(
        self,
        kind: str,
        proposed_by: Any = "Agent",
        text: Optional[str] = None,
        event_type: Optional[str] = None,
        stool_score: Optional[int] = None,
        weight_kg: Optional[float] = None,
        dog_id: Optional[str] = None,
        walk_id: Optional[str] = None,
        trip_id: Optional[str] = None,
    ) -> Dict[str, Any]:
        if kind not in SUPPORTED_ENTRY_KINDS:
            raise ValidationError(f"不支持的 kind: {kind}，可选值：{SUPPORTED_ENTRY_KINDS}")

        proposer = _non_empty_str(proposed_by, "Agent", max_len=32)
        valid_dog_id = _validate_uuid(dog_id, "dog_id")
        valid_walk_id = _validate_uuid(walk_id, "walk_id")
        valid_trip_id = _validate_uuid(trip_id, "trip_id")

        if event_type is not None and event_type not in SUPPORTED_EVENT_TYPES:
            raise ValidationError(f"不支持的 event_type: {event_type}，可选值：{SUPPORTED_EVENT_TYPES}")
        if stool_score is not None:
            if isinstance(stool_score, bool) or not isinstance(stool_score, int) or not (1 <= stool_score <= 7):
                raise ValidationError("stool_score 必须为 1 至 7 的整数")
        if weight_kg is not None:
            if isinstance(weight_kg, bool) or not isinstance(weight_kg, (int, float)):
                raise ValidationError("weight_kg 必须为数值")
            w = float(weight_kg)
            if not math.isfinite(w) or w <= 0 or w > 150:
                raise ValidationError("weight_kg 必须为 0.1 至 150 之间的有限数值")
            weight_kg = round(w, 3)

        if kind == "weight" and weight_kg is None:
            raise ValidationError("kind='weight' 必须提供有效的 weight_kg")
        if kind == "tripNote" and (not valid_trip_id or not (isinstance(text, str) and text.strip())):
            raise ValidationError("kind='tripNote' 必须提供有效的 trip_id 与非空 text")
        if kind == "walkNote" and (not valid_walk_id or not (isinstance(text, str) and text.strip())):
            raise ValidationError("kind='walkNote' 必须提供有效的 walk_id 与非空 text")

        now = datetime.now(timezone.utc).replace(microsecond=0).isoformat().replace("+00:00", "Z")
        pid = str(uuid.uuid4())
        proposal: Dict[str, Any] = {
            "id": pid,
            "createdAt": now,
            "proposedBy": proposer,
            "kind": kind,
            "timestamp": now,
        }
        if valid_dog_id:
            proposal["dogID"] = valid_dog_id
        if valid_walk_id:
            proposal["walkID"] = valid_walk_id
        if valid_trip_id:
            proposal["tripID"] = valid_trip_id
        if event_type:
            proposal["eventType"] = event_type
        if stool_score is not None:
            proposal["stoolScore"] = stool_score
        if weight_kg is not None:
            proposal["weightKg"] = weight_kg
        if isinstance(text, str) and text.strip():
            proposal["text"] = text.strip()[:500]

        dst = self._write_inbox_proposal(pid, proposal)
        return {
            "status": "queued_for_user_approval",
            "proposalID": pid,
            "path": str(dst),
            "note": "已投递至 inbox/，将在用户打开「带狗去 → 设置 → Agent 开放读取」确认后入库。",
        }

    def _write_inbox_proposal(self, pid: str, proposal: Dict[str, Any]) -> Path:
        inbox = self._safe_resolve("inbox")
        if inbox is None:
            raise ValidationError("inbox 目录解析失败")
        inbox.mkdir(parents=True, exist_ok=True)
        serialized = json.dumps(proposal, ensure_ascii=False, indent=2, allow_nan=False)
        tmp = inbox / f".{pid}.tmp"
        dst = inbox / f"{pid}.json"
        tmp.write_text(serialized, encoding="utf-8")
        tmp.replace(dst)
        return dst


TOOLS = [
    {
        "name": "list_dogs",
        "description": "列出所有狗狗档案（姓名、品种、生日、能量等级）。",
        "inputSchema": {"type": "object", "properties": {}},
    },
    {
        "name": "list_walks",
        "description": "按时间倒序列出遛狗记录索引，可按城市或遛狗人过滤。",
        "inputSchema": {
            "type": "object",
            "properties": {
                "limit": {"type": "integer", "default": 20, "minimum": 1, "maximum": 200},
                "city": {"type": "string"},
                "walker": {"type": "string"},
            },
        },
    },
    {
        "name": "get_walk",
        "description": "按 walkID 读取单次遛狗的完整 JSON 与 Markdown 摘要（轨迹已按用户隐私设置脱敏）。",
        "inputSchema": {
            "type": "object",
            "properties": {
                "walk_id": {"type": "string"},
                "include_markdown": {"type": "boolean", "default": True},
            },
            "required": ["walk_id"],
        },
    },
    {
        "name": "get_stats",
        "description": "读取最近 N 个自然日的每日遛狗统计与汇总（次数、时长、距离、尿尿与便便次数）。",
        "inputSchema": {
            "type": "object",
            "properties": {"days": {"type": "integer", "default": 14, "minimum": 1, "maximum": 365}},
        },
    },
    {
        "name": "list_places",
        "description": "列出带狗狗去过的常去地点聚类统计（去过次数、最近日期、累计里程）。",
        "inputSchema": {"type": "object", "properties": {}},
    },
    {
        "name": "list_trips",
        "description": "列出所有狗狗旅行日记与每日文字记录。",
        "inputSchema": {"type": "object", "properties": {}},
    },
    {
        "name": "get_social_progress",
        "description": "查看狗狗社会化清单达标进度（每项 3 次正向接触达标）与近期接触记录，支持按 dog_id 筛选。",
        "inputSchema": {
            "type": "object",
            "properties": {"dog_id": {"type": "string"}},
        },
    },
    {
        "name": "search_walks",
        "description": "按地点名、城市、遛狗人或备注关键词检索遛狗记录。",
        "inputSchema": {
            "type": "object",
            "properties": {
                "query": {"type": "string"},
                "limit": {"type": "integer", "default": 15, "minimum": 1, "maximum": 100},
            },
            "required": ["query"],
        },
    },
    {
        "name": "get_ui_layout",
        "description": "读取当前 iPhone 与 Apple Watch 完整界面设计（v2.0）以及 Agent 可掌控的全部视觉 Token、Tab 导航、双列网格、子元素隐藏、自定义卡片模板与手表页面能力清单。",
        "inputSchema": {"type": "object", "properties": {}},
    },
    {
        "name": "propose_ui_layout",
        "description": "向 inbox/ 提交全权限声明式界面设计方案（v2.0）：支持自定义完整 10 色板/材质/字体/密度/圆角/阴影、底部 Tab 栏、首页标题与工具栏/快捷按钮、模块顺序与双列网格/子元素显隐、原创自定义卡片（note/metrics/checklist/progress/actionLauncher）及 Apple Watch 主题/页面/按钮文案。",
        "inputSchema": {
            "type": "object",
            "properties": {
                "proposed_by": {"type": "string", "default": "Agent"},
                "reason": {"type": "string"},
                "theme": {"type": "string", "enum": list(SUPPORTED_THEMES)},
                "custom_accent_hex": {"type": "string"},
                "corner_style": {"type": "string", "enum": list(SUPPORTED_CORNER_STYLES)},
                "custom_greeting": {"type": "string"},
                "briefing_title": {"type": "string"},
                "briefing_message": {"type": "string"},
                "briefing_badge": {"type": "string"},
                "clear_briefing": {"type": "boolean", "default": False},
                "theme_tokens": {"type": "object", "description": "完整视觉 Design Tokens（customThemeName/appearance/surfaceStyle/typography/density/cardCornerRadius/shadowIntensity/lightPalette/darkPalette）"},
                "navigation_tabs": {"type": "array", "description": "底部 Tab 栏编排 [{kind, enabled, customTitle?, customSymbol?}]"},
                "default_tab": {"type": "string", "enum": list(SUPPORTED_TABS)},
                "phone_chrome": {"type": "object", "description": "首页标题、更多菜单和快捷操作，可给 quickActionButtons 分别设置 shape（rounded、square、capsule、chamfered）"},
                "custom_cards": {"type": "array", "description": "最多 8 张 Agent 原创自定义卡片（模板 note/metrics/checklist/progress/actionLauncher）"},
                "phone_home_modules": {
                    "type": "array",
                    "items": {
                        "type": "object",
                        "properties": {
                            "kind": {"type": "string", "enum": list(SUPPORTED_PHONE_MODULES)},
                            "enabled": {"type": "boolean"},
                            "customTitle": {"type": "string"},
                            "styleVariant": {"type": "string", "enum": list(SUPPORTED_MODULE_STYLES)},
                            "shape": {"type": "string", "enum": list(SUPPORTED_MODULE_SHAPES)},
                            "columnSpan": {"type": "integer", "enum": [1, 2]},
                            "hiddenElements": {"type": "array", "items": {"type": "string"}},
                            "maxItems": {"type": "integer", "minimum": 1, "maximum": 100},
                            "customCardID": {"type": "string"},
                        },
                        "required": ["kind", "enabled"],
                    },
                },
                "watch_default_page": {"type": "integer", "minimum": 0, "maximum": 2},
                "watch_quick_buttons": {"type": "array", "items": {"type": "string", "enum": list(SUPPORTED_WATCH_BUTTONS)}},
                "watch_primary_metrics": {"type": "array", "items": {"type": "string", "enum": list(SUPPORTED_WATCH_METRICS)}},
                "watch_quick_social_titles": {"type": "array", "items": {"type": "string"}},
                "watch_idle_tip": {"type": "string"},
                "watch_accent_hex": {"type": "string"},
                "watch_background_hex": {"type": "string"},
                "watch_page_order": {"type": "array", "items": {"type": "string", "enum": list(SUPPORTED_WATCH_PAGES)}},
                "watch_button_labels": {"type": "object"},
                "watch_idle_headline": {"type": "string"},
                "watch_show_idle_tip": {"type": "boolean"},
                "watch_compact_metrics": {"type": "boolean"},
            },
        },
    },
    {
        "name": "propose_entry",
        "description": "向 inbox/ 投递一条写入提议草案（不会直接修改 App 主库，必须经用户在 App 内确认）。",
        "inputSchema": {
            "type": "object",
            "properties": {
                "kind": {"type": "string", "enum": list(SUPPORTED_ENTRY_KINDS)},
                "proposed_by": {"type": "string", "default": "Agent"},
                "text": {"type": "string"},
                "event_type": {"type": "string", "enum": list(SUPPORTED_EVENT_TYPES)},
                "stool_score": {"type": "integer", "minimum": 1, "maximum": 7},
                "weight_kg": {"type": "number", "exclusiveMinimum": 0, "maximum": 150},
                "dog_id": {"type": "string"},
                "walk_id": {"type": "string"},
                "trip_id": {"type": "string"},
            },
            "required": ["kind"],
        },
    },
]


def handle_request(repo: DogWalkRepository, req: Any) -> Optional[Dict[str, Any]]:
    if not isinstance(req, dict):
        return {"jsonrpc": "2.0", "id": None, "error": {"code": -32600, "message": "Invalid Request: expected JSON object"}}

    method = req.get("method")
    req_id = req.get("id")
    params = req.get("params")
    if params is None:
        params = {}
    elif not isinstance(params, dict):
        return {"jsonrpc": "2.0", "id": req_id, "error": {"code": -32602, "message": "Invalid params: expected JSON object"}}

    if not isinstance(method, str):
        return {"jsonrpc": "2.0", "id": req_id, "error": {"code": -32600, "message": "Invalid Request: missing method"}}

    if method == "notifications/initialized":
        return None

    if method == "ping":
        return {"jsonrpc": "2.0", "id": req_id, "result": {}}

    if method == "initialize":
        return {
            "jsonrpc": "2.0",
            "id": req_id,
            "result": {
                "protocolVersion": "2024-11-05",
                "capabilities": {"tools": {}},
                "serverInfo": {"name": "dogwalk-mcp", "version": "2.0.0"},
            },
        }

    if method == "tools/list":
        return {"jsonrpc": "2.0", "id": req_id, "result": {"tools": TOOLS}}

    if method == "tools/call":
        name = params.get("name")
        args = params.get("arguments")
        if args is None:
            args = {}
        elif not isinstance(args, dict):
            return {"jsonrpc": "2.0", "id": req_id, "error": {"code": -32602, "message": "Invalid arguments: expected JSON object"}}

        try:
            if name == "list_dogs":
                out = repo.list_dogs()
            elif name == "list_walks":
                out = repo.list_walks(limit=int(args.get("limit", 20)), city=args.get("city"), walker=args.get("walker"))
            elif name == "get_walk":
                if "walk_id" not in args:
                    raise ValidationError("缺少必填参数 walk_id")
                out = repo.get_walk(walk_id=args["walk_id"], include_markdown=bool(args.get("include_markdown", True)))
            elif name == "get_stats":
                out = repo.get_stats(days=int(args.get("days", 14)))
            elif name == "list_places":
                out = repo.list_places()
            elif name == "list_trips":
                out = repo.list_trips()
            elif name == "get_social_progress":
                out = repo.get_social_progress(dog_id=args.get("dog_id"))
            elif name == "search_walks":
                out = repo.search_walks(query=str(args.get("query", "")), limit=int(args.get("limit", 15)))
            elif name == "get_ui_layout":
                out = repo.get_ui_layout()
            elif name == "propose_ui_layout":
                out = repo.propose_ui_layout(
                    proposed_by=args.get("proposed_by", "Agent"),
                    reason=args.get("reason"),
                    theme=args.get("theme"),
                    custom_accent_hex=args.get("custom_accent_hex"),
                    corner_style=args.get("corner_style"),
                    custom_greeting=args.get("custom_greeting"),
                    briefing_title=args.get("briefing_title"),
                    briefing_message=args.get("briefing_message"),
                    briefing_badge=args.get("briefing_badge"),
                    clear_briefing=bool(args.get("clear_briefing", False)),
                    theme_tokens=args.get("theme_tokens"),
                    navigation_tabs=args.get("navigation_tabs"),
                    default_tab=args.get("default_tab"),
                    phone_chrome=args.get("phone_chrome"),
                    custom_cards=args.get("custom_cards"),
                    phone_home_modules=args.get("phone_home_modules"),
                    watch_default_page=args.get("watch_default_page"),
                    watch_quick_buttons=args.get("watch_quick_buttons"),
                    watch_primary_metrics=args.get("watch_primary_metrics"),
                    watch_quick_social_titles=args.get("watch_quick_social_titles"),
                    watch_idle_tip=args.get("watch_idle_tip"),
                    watch_accent_hex=args.get("watch_accent_hex"),
                    watch_background_hex=args.get("watch_background_hex"),
                    watch_page_order=args.get("watch_page_order"),
                    watch_button_labels=args.get("watch_button_labels"),
                    watch_idle_headline=args.get("watch_idle_headline"),
                    watch_show_idle_tip=args.get("watch_show_idle_tip"),
                    watch_compact_metrics=args.get("watch_compact_metrics"),
                )
            elif name == "propose_entry":
                if "kind" not in args:
                    raise ValidationError("缺少必填参数 kind")
                out = repo.propose_entry(
                    kind=args["kind"],
                    proposed_by=args.get("proposed_by", "Agent"),
                    text=args.get("text"),
                    event_type=args.get("event_type"),
                    stool_score=args.get("stool_score"),
                    weight_kg=args.get("weight_kg"),
                    dog_id=args.get("dog_id"),
                    walk_id=args.get("walk_id"),
                    trip_id=args.get("trip_id"),
                )
            else:
                return {"jsonrpc": "2.0", "id": req_id, "error": {"code": -32602, "message": f"Unknown tool: {name}"}}

            return {
                "jsonrpc": "2.0",
                "id": req_id,
                "result": {
                    "content": [{"type": "text", "text": json.dumps(out, ensure_ascii=False, indent=2, allow_nan=False)}]
                },
            }
        except (ValidationError, KeyError, TypeError, ValueError) as exc:
            return {
                "jsonrpc": "2.0",
                "id": req_id,
                "result": {
                    "isError": True,
                    "content": [{"type": "text", "text": f"参数校验失败: {exc}"}],
                },
            }
        except Exception as exc:
            return {
                "jsonrpc": "2.0",
                "id": req_id,
                "result": {
                    "isError": True,
                    "content": [{"type": "text", "text": f"工具执行失败: {exc}"}],
                },
            }

    if req_id is None:
        return None
    return {"jsonrpc": "2.0", "id": req_id, "error": {"code": -32601, "message": f"Method not found: {method}"}}


def main() -> None:
    folder = sys.argv[1] if len(sys.argv) > 1 else os.environ.get("DOGWALK_AGENT_DIR", "")
    if not folder:
        sys.stderr.write("Usage: dogwalk_mcp.py <DogWalk-Agent-folder>\n")
        sys.exit(2)

    root = Path(folder).expanduser().resolve()
    if not root.exists():
        sys.stderr.write(f"Warning: DogWalk-Agent folder does not exist yet: {root}\n")

    repo = DogWalkRepository(root)
    for line in sys.stdin:
        line = line.strip()
        if not line:
            continue
        try:
            req = json.loads(line)
        except json.JSONDecodeError as exc:
            err_resp = {"jsonrpc": "2.0", "id": None, "error": {"code": -32700, "message": f"Parse error: {exc}"}}
            sys.stdout.write(json.dumps(err_resp, ensure_ascii=False) + "\n")
            sys.stdout.flush()
            continue
        try:
            resp = handle_request(repo, req)
        except Exception as exc:
            resp = {"jsonrpc": "2.0", "id": None, "error": {"code": -32603, "message": f"Internal error: {exc}"}}
        if resp is not None:
            sys.stdout.write(json.dumps(resp, ensure_ascii=False, allow_nan=False) + "\n")
            sys.stdout.flush()


if __name__ == "__main__":
    main()
