# LED Ping (OpenWrt)

[راهنمای فارسی](README.md)

<p align="center">
  <img src="assets/preview.jpg" alt="LED Ping LuCI Desktop Preview" width="100%" />
</p>

<p align="center">
  <img src="assets/mobile-green.jpg?v=2" alt="Mobile Dashboard — Green Status" width="24%" />
  <img src="assets/mobile-purple.jpg" alt="Mobile Dashboard — Purple Status" width="24%" />
  <img src="assets/mobile-settings.jpg" alt="Mobile General Settings" width="24%" />
  <img src="assets/mobile-rules.jpg" alt="Mobile Ping Color Rules" width="24%" />
</p>

A super-lightweight OpenWrt background service and modern bilingual LuCI dashboard that automatically changes your router's RGB LED color based on the **real latency (ping) through your active VPN tunnel**.

## Features

- **Universal VPN & Proxy Auto-Detection:** Works out of the box with Pol (HTTP & SOCKS5), Passwall / Passwall2, Mihomo, Clash, Zirgozar, Xray, sing-box, V2Ray, Hysteria, WireGuard, and OpenVPN — displaying the active service badge right in LuCI.
- **Lightweight Responsive LuCI UI (FA / EN):** Live status hero card with `Vazirmatn` typography, instant ping refresh button, synchronized blinking LED orb, a 10-check mini ping sparkline bar chart with live `avg`, `max`, and uptime `%` matched to your custom color rules, instant Persian (RTL) / English (LTR) toggle, and mobile-first styling tested on Aurora, Bootstrap, and Argon themes.
- **Smart Unique Ping Color Rules (Up to 5 Rows):** Pick from 13 solid and blinking colors with automatic duplicate-color prevention, separate **Disconnected/Timeout** (with anti-flicker instant retry) vs. **Above Max Ping** colors, plus an instant **Preview LED** button to test any color on the physical router for 4 seconds.
- **Night Mode Schedule:** Automatically dim or turn off the router LED between your chosen start and end hours.
- **On-Demand VPN Speed Test:** Measure real Ping, Download, and Upload through your active tunnel only when clicked.
- **Sysupgrade Safe:** Registers all files in `/etc/sysupgrade.conf` to survive OpenWrt firmware upgrades when keeping settings.

## One-Line Installation

SSH into your OpenWrt router and run:

```sh
wget -O /tmp/install.sh https://raw.githubusercontent.com/reza-1985/LED-Ping-OpenWrt/main/install.sh && sh /tmp/install.sh
```

Then refresh LuCI and open **Services → LED Ping**.

## Tested Hardware

- **Google WiFi (Gale / AC-1304)** (`ipq40xx/chromium`, LP5523 RGB LED controller) on OpenWrt 25.12 (Kernel 6.12).
- Automatically detects both separate R/G/B channels and `multi_intensity` tricolor LEDs under `/sys/class/leds/`.

## Uninstall

```sh
sh /tmp/install.sh uninstall
```

## License

MIT License — see [LICENSE](LICENSE).
