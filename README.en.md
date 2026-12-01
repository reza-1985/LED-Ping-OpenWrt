# LED Ping (OpenWrt)

[🇮🇷 راهنمای فارسی (README.md)](./README.md)

Lightweight real-ping RGB LED controller & modern bilingual LuCI UI for OpenWrt VPNs.

## ✨ Features (v1.0)

- **Automatic VPN Support**: Automatic detection and real-ping testing for Pol, Passwall, and Zirgozar.
- **Lightweight Bilingual UI**: Modern, fast LuCI graphical theme with full Persian and English language support.
- **Live Blinking LED & Ping History Chart**: Real-time blinking LED status indicator paired with a chart of the last 10 ping tests.
- **5 Customizable Color Ranges & Instant Router Test**: Configure 5 custom latency (ms) color thresholds with an instant LED test button on the router.
- **Night Mode**: Automatically dim or turn off the LED during night hours.
- **Speed Test Button**: Run a quick connection speed test directly from the UI.

## 🚀 Quick Install (One-Line)

Run the following command in your OpenWrt router SSH terminal to install from the `main` branch:

```sh
wget -O - https://raw.githubusercontent.com/reza-1985/LED-Ping-OpenWrt/main/install.sh | sh
```

## 📄 License

This project is licensed under the [MIT License](./LICENSE).
