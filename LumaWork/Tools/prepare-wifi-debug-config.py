#!/usr/bin/env python3
"""Generate the optional local Wi-Fi details configuration for an iOS Debug device build."""

import plistlib
from pathlib import Path


def main():
    root = Path(__file__).resolve().parents[2]
    output = root / ".codex-tmp" / "wifi-debug"
    output.mkdir(parents=True, exist_ok=True)

    info = plistlib.loads((root / "Info.plist").read_bytes())
    info["LUMAWORK_WIFI_DETAILS_ENABLED"] = True
    info["NSLocationWhenInUseUsageDescription"] = (
        "iOS использует это разрешение, чтобы показать название и параметры текущей сети Wi-Fi. "
        "На карте заявок местоположение запрашивается по нажатию кнопки."
    )
    info["NSLocationTemporaryUsageDescriptionDictionary"] = {
        **info.get("NSLocationTemporaryUsageDescriptionDictionary", {}),
        "WiFiNetworkDetails": "Точная геопозиция нужна iOS для доступа к параметрам текущей сети Wi-Fi.",
    }
    (output / "Info.plist").write_bytes(plistlib.dumps(info))

    entitlements = plistlib.loads((root / "LumaWork/LumaWork/LumaWork.entitlements").read_bytes())
    entitlements["com.apple.developer.networking.wifi-info"] = True
    (output / "LumaWork.entitlements").write_bytes(plistlib.dumps(entitlements))

    # These settings are consumed only by the app target's Debug configuration.
    config = output / "WiFiDebug.xcconfig"
    config.write_text(
        "LUMAWORK_DEBUG_APP_INFOPLIST = $(SRCROOT)/../.codex-tmp/wifi-debug/Info.plist\n"
        "LUMAWORK_DEBUG_APP_ENTITLEMENTS = $(SRCROOT)/../.codex-tmp/wifi-debug/LumaWork.entitlements\n",
        encoding="utf-8",
    )
    print(config)


if __name__ == "__main__":
    main()
