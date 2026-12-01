# OpenWrt VPN LED

[راهنمای فارسی](README.md)

A super-lightweight OpenWrt background service and modern LuCI dashboard that automatically changes your router's RGB LED color based on the **real latency (ping) through your active VPN tunnel**.

## Features

- **Universal VPN Detection:** Works out of the box with Pol, Passwall / Passwall2, Zirgozar, and any service running Xray, sing-box, V2Ray, Hysteria, Mihomo, Clash, WireGuard, or OpenVPN.
- **Custom Ping-to-Color Rules (up to 5 rows):** Choose from 13 solid and blinking colors (Green, Cyan, Blue, Purple, Yellow, Orange, Red, White, Blinking Red/Yellow/Green/Blue, Off) and set custom millisecond thresholds right in LuCI.
- **Lightweight Modern LuCI UI:** Live status hero card with a synchronized blinking LED orb, adaptive Light/Dark styling, zero external assets, and negligible CPU/RAM usage (< 25 KB on disk).
- **On-Demand Speed Test:** Built-in Ping, Download, and Upload test button that runs through your active VPN tunnel only when clicked.
- **Default Idle Color & Sysupgrade Safe:** Returns to your chosen idle color (solid blue by default) when no VPN is running, and registers itself in `/etc/sysupgrade.conf` to survive firmware upgrades.

## One-Line Installation

SSH into your OpenWrt router and run:

```sh
wget -O /tmp/install.sh https://raw.githubusercontent.com/reza-1985/openwrt-vpn-led/main/install.sh && sh /tmp/install.sh
```

Then refresh LuCI and open **Services → VPN LED**.

## Tested Hardware

- **Google WiFi (Gale / AC-1304)** (`ipq40xx/chromium`, LP5523 RGB LED controller) on OpenWrt 25.12 (Kernel 6.12).
- Automatically detects both separate R/G/B channels and `multi_intensity` tricolor LEDs under `/sys/class/leds/`.

## Uninstall

```sh
sh /tmp/install.sh uninstall
```

## License

MIT License — see [LICENSE](LICENSE).
