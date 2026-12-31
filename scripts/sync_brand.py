#!/usr/bin/env python3
"""Synchronize branding & configuration constants from config/brand.json into Rust and Dart."""

from __future__ import annotations

import json
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
BRAND_JSON = ROOT / "config" / "brand.json"
RUST_OUT = ROOT / "rust" / "crates" / "core-protocol" / "src" / "brand.rs"
DART_OUT = ROOT / "app" / "lib" / "core" / "config" / "brand_config.dart"


def rs_str(value: str) -> str:
    return json.dumps(value)


def dart_str(value: str) -> str:
    escaped = value.replace("\\", "\\\\").replace("'", "\\'").replace("$", "\\$")
    return f"'{escaped}'"


def main() -> None:
    cfg = json.loads(BRAND_JSON.read_text(encoding="utf-8"))

    rust_src = f"""// GENERATED FILE - DO NOT EDIT DIRECTLY.
// Edit config/brand.json and run `python scripts/sync_brand.py`.

pub const APP_NAME: &str = {rs_str(cfg["appName"])};
pub const APP_SLUG: &str = {rs_str(cfg["slug"])};
pub const APP_TAGLINE: &str = {rs_str(cfg["tagline"])};
pub const ORG_DOMAIN: &str = {rs_str(cfg["orgDomain"])};
pub const MDNS_SERVICE_TYPE: &str = {rs_str(cfg["mdnsServiceType"])};
pub const MDNS_SERVICE_TYPE_LOCAL: &str = {rs_str(cfg["mdnsServiceTypeLocal"])};
pub const DEFAULT_SAVE_FOLDER_NAME: &str = {rs_str(cfg["defaultSaveFolderName"])};
pub const DEFAULT_APP_PORT: u16 = {int(cfg["defaultAppPort"])};
pub const DEFAULT_WEB_SHARE_PORT: u16 = {int(cfg["defaultWebSharePort"])};
pub const DEFAULT_DISCOVERY_PORT: u16 = {int(cfg.get("defaultDiscoveryPort", 54519))};
pub const PROTOCOL_VERSION: &str = {rs_str(cfg["protocolVersion"])};
pub const APP_VERSION: &str = {rs_str(cfg["version"])};
"""

    dart_src = f"""// GENERATED FILE - DO NOT EDIT DIRECTLY.
// Edit config/brand.json and run `python scripts/sync_brand.py`.

class BrandConfig {{
  const BrandConfig._();

  static const String appName = {dart_str(cfg["appName"])};
  static const String slug = {dart_str(cfg["slug"])};
  static const String tagline = {dart_str(cfg["tagline"])};
  static const String orgDomain = {dart_str(cfg["orgDomain"])};
  static const String androidApplicationId = {dart_str(cfg["androidApplicationId"])};
  static const String appleBundleId = {dart_str(cfg["appleBundleId"])};
  static const String appleAppGroupId = {dart_str(cfg["appleAppGroupId"])};
  static const String linuxAppId = {dart_str(cfg["linuxAppId"])};
  static const String mdnsServiceType = {dart_str(cfg["mdnsServiceType"])};
  static const String defaultSaveFolderName = {dart_str(cfg["defaultSaveFolderName"])};
  static const int defaultAppPort = {int(cfg["defaultAppPort"])};
  static const int defaultWebSharePort = {int(cfg["defaultWebSharePort"])};
  static const int defaultDiscoveryPort = {int(cfg.get("defaultDiscoveryPort", 54519))};
  static const String protocolVersion = {dart_str(cfg["protocolVersion"])};
  static const String githubRepo = {dart_str(cfg["githubRepo"])};
  static const String websiteUrl = {dart_str(cfg.get("websiteUrl", ""))};
  static const String msStoreProductId = {dart_str(cfg.get("msStoreProductId", ""))};
  static const String version = {dart_str(cfg["version"])};
}}
"""

    RUST_OUT.parent.mkdir(parents=True, exist_ok=True)
    DART_OUT.parent.mkdir(parents=True, exist_ok=True)
    RUST_OUT.write_text(rust_src, encoding="utf-8")
    DART_OUT.write_text(dart_src, encoding="utf-8")
    print(f"Synced brand constants -> {RUST_OUT.relative_to(ROOT)} & {DART_OUT.relative_to(ROOT)}")


if __name__ == "__main__":
    main()
