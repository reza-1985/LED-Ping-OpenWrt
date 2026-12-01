#!/bin/sh
# LED Ping (OpenWrt) v1.0 — Lightweight Real-Ping RGB LED Controller & Modern LuCI UI
# Target: OpenWrt 23.x / 24.x / 25.x (tested on Google WiFi Gale / AC-1304)
# Features:
#   - Auto-detects Pol, Passwall / Passwall2, Zirgozar, Xray, sing-box, WireGuard, OpenVPN
#   - Up to 5 custom ping-to-color rules with 13 solid & blinking colors
#   - Synchronized blinking LED orb & lightweight modern Light/Dark LuCI theme
#   - Built-in Persian (RTL) / English (LTR) UI language switcher
#   - Live 10-check ping mini bar chart & active VPN service badge
#   - Night Mode schedule (dim or turn off LED automatically at night)
#   - Instant color preview on physical router LED + on-demand VPN speed test
#
# Install / Upgrade: sh install.sh
# Uninstall:         sh install.sh uninstall

set -eu

if [ "${1:-}" = "uninstall" ]; then
    /etc/init.d/pol-led stop 2>/dev/null || true
    /etc/init.d/pol-led disable 2>/dev/null || true
    rm -f /etc/init.d/pol-led \
          /usr/bin/pol-led.sh \
          /usr/bin/pol-led-speedtest.sh \
          /usr/bin/pol-led-preview.sh \
          /etc/config/pol-led \
          /usr/share/luci/menu.d/luci-app-pol-led.json \
          /usr/share/rpcd/acl.d/luci-app-pol-led.json \
          /www/luci-static/resources/view/pol-led/settings.js \
          /tmp/pol-led.status
    rmdir /www/luci-static/resources/view/pol-led 2>/dev/null || true
    if [ -f /etc/sysupgrade.conf ]; then
        sed -i '/pol-led/d' /etc/sysupgrade.conf 2>/dev/null || true
    fi
    rm -rf /tmp/luci-indexcache* /tmp/luci-modulecache 2>/dev/null || true
    /etc/init.d/rpcd reload 2>/dev/null || true
    echo "LED Ping (OpenWrt) uninstalled."
    exit 0
fi

# 1. Create or upgrade UCI config while preserving existing user settings
if [ ! -f /etc/config/pol-led ]; then
cat << 'EOF' > /etc/config/pol-led
config settings 'main'
	option enabled '1'
	option brightness '90'
	option interval '30'
	option timeout '2'
	option off_color 'blue'
	option fail_color 'blink_red'
	option night_enabled '0'
	option night_start '23'
	option night_end '7'
	option night_brightness '0'
	option test_url 'http://www.gstatic.com/generate_204'

config rule
	option color 'green'
	option max_ms '200'

config rule
	option color 'purple'
	option max_ms '500'

config rule
	option color 'red'
	option max_ms '1000'
EOF
else
    uci -q get pol-led.main.off_color >/dev/null        || uci set pol-led.main.off_color='blue'
    uci -q get pol-led.main.fail_color >/dev/null       || uci set pol-led.main.fail_color='blink_red'
    uci -q get pol-led.main.night_enabled >/dev/null    || uci set pol-led.main.night_enabled='0'
    uci -q get pol-led.main.night_start >/dev/null      || uci set pol-led.main.night_start='23'
    uci -q get pol-led.main.night_end >/dev/null        || uci set pol-led.main.night_end='7'
    uci -q get pol-led.main.night_brightness >/dev/null || uci set pol-led.main.night_brightness='0'
    if ! uci -q get pol-led.@rule[0] >/dev/null 2>&1; then
        g_max=$(uci -q get pol-led.main.green_max || echo "200")
        p_max=$(uci -q get pol-led.main.purple_max || echo "500")
        r_max=$(uci -q get pol-led.main.red_max || echo "1000")
        uci add pol-led rule >/dev/null
        uci set pol-led.@rule[-1].color='green'
        uci set pol-led.@rule[-1].max_ms="$g_max"
        uci add pol-led rule >/dev/null
        uci set pol-led.@rule[-1].color='purple'
        uci set pol-led.@rule[-1].max_ms="$p_max"
        uci add pol-led rule >/dev/null
        uci set pol-led.@rule[-1].color='red'
        uci set pol-led.@rule[-1].max_ms="$r_max"
    fi
    uci commit pol-led
fi

# 2. Create main lightweight LED daemon (with Night Mode, active VPN detection & 10-point history)
cat << 'EOF' > /usr/bin/pol-led.sh
#!/bin/sh
# LED Ping (OpenWrt) — Lightweight real-ping RGB LED daemon

STATUS_FILE="/tmp/pol-led.status"

TEST_URL=$(uci -q get pol-led.main.test_url || echo "http://www.gstatic.com/generate_204")
INTERVAL=$(uci -q get pol-led.main.interval || echo "30")
TIMEOUT=$(uci -q get pol-led.main.timeout || echo "2")
BRIGHTNESS=$(uci -q get pol-led.main.brightness || echo "90")
OFF_COLOR=$(uci -q get pol-led.main.off_color || echo "blue")
FAIL_COLOR=$(uci -q get pol-led.main.fail_color || echo "blink_red")
NIGHT_ENABLED=$(uci -q get pol-led.main.night_enabled || echo "0")
NIGHT_START=$(uci -q get pol-led.main.night_start || echo "23")
NIGHT_END=$(uci -q get pol-led.main.night_end || echo "7")
NIGHT_BRIGHTNESS=$(uci -q get pol-led.main.night_brightness || echo "0")

[ -n "$TEST_URL" ]         || TEST_URL="http://www.gstatic.com/generate_204"
[ -n "$INTERVAL" ]         || INTERVAL=30
[ -n "$TIMEOUT" ]          || TIMEOUT=2
[ -n "$BRIGHTNESS" ]       || BRIGHTNESS=90
[ -n "$OFF_COLOR" ]        || OFF_COLOR="blue"
[ -n "$FAIL_COLOR" ]       || FAIL_COLOR="blink_red"
[ -n "$NIGHT_ENABLED" ]    || NIGHT_ENABLED=0
[ -n "$NIGHT_START" ]      || NIGHT_START=23
[ -n "$NIGHT_END" ]        || NIGHT_END=7
[ -n "$NIGHT_BRIGHTNESS" ] || NIGHT_BRIGHTNESS=0

# Load up to 5 dynamic rules and sort ascending by max_ms
RULES=""
i=0
while [ "$i" -lt 5 ]; do
    c=$(uci -q get "pol-led.@rule[$i].color" 2>/dev/null) || break
    m=$(uci -q get "pol-led.@rule[$i].max_ms" 2>/dev/null || echo "")
    if [ -n "$c" ] && [ -n "$m" ] && [ "$m" -gt 0 ] 2>/dev/null; then
        RULES="${RULES}${m} ${c}\n"
    fi
    i=$((i + 1))
done
SORTED_RULES=$(printf '%b' "$RULES" | sort -n)

RED_LED=""
GREEN_LED=""
BLUE_LED=""
MULTI_LED=""

detect_leds() {
    for d in /sys/class/leds/*; do
        [ -d "$d" ] || continue
        if [ -f "$d/multi_intensity" ]; then
            MULTI_LED="$d"
            return 0
        fi
        name=$(basename "$d" | tr 'A-Z' 'a-z')
        case "$name" in
            *red*)   [ -z "$RED_LED" ] && RED_LED="$d" ;;
            *green*) [ -z "$GREEN_LED" ] && GREEN_LED="$d" ;;
            *blue*)  [ -z "$BLUE_LED" ] && BLUE_LED="$d" ;;
        esac
    done
}

set_trigger() {
    led="$1"
    trig="$2"
    [ -n "$led" ] && [ -w "$led/trigger" ] && echo "$trig" > "$led/trigger" 2>/dev/null || true
}

set_val() {
    led="$1"
    val="$2"
    [ -n "$led" ] && [ -w "$led/brightness" ] && echo "$val" > "$led/brightness" 2>/dev/null || true
}

current_brightness() {
    if [ "$NIGHT_ENABLED" != "1" ]; then
        echo "$BRIGHTNESS"
        return 0
    fi
    hr=$(date +%H | sed 's/^0//')
    [ -n "$hr" ] || hr=0
    in_night=0
    if [ "$NIGHT_START" -gt "$NIGHT_END" ]; then
        if [ "$hr" -ge "$NIGHT_START" ] || [ "$hr" -lt "$NIGHT_END" ]; then
            in_night=1
        fi
    elif [ "$NIGHT_START" -lt "$NIGHT_END" ]; then
        if [ "$hr" -ge "$NIGHT_START" ] && [ "$hr" -lt "$NIGHT_END" ]; then
            in_night=1
        fi
    fi
    if [ "$in_night" = "1" ]; then
        echo "$NIGHT_BRIGHTNESS"
    else
        echo "$BRIGHTNESS"
    fi
}

apply_rgb() {
    r="$1" g="$2" b="$3" blink="$4" br="$5"

    if [ -n "$MULTI_LED" ]; then
        set_trigger "$MULTI_LED" "none"
        if [ "$br" -le 0 ] || { [ "$r" -eq 0 ] && [ "$g" -eq 0 ] && [ "$b" -eq 0 ]; }; then
            set_val "$MULTI_LED" 0
            return 0
        fi
        set_val "$MULTI_LED" "$br"
        echo "$r $g $b" > "$MULTI_LED/multi_intensity" 2>/dev/null || true
        [ "$blink" = "1" ] && set_trigger "$MULTI_LED" "timer"
        return 0
    fi

    set_trigger "$RED_LED" "none"
    set_trigger "$GREEN_LED" "none"
    set_trigger "$BLUE_LED" "none"

    if [ "$br" -le 0 ]; then
        set_val "$RED_LED" 0
        set_val "$GREEN_LED" 0
        set_val "$BLUE_LED" 0
        return 0
    fi

    rv=$((br * r / 255))
    gv=$((br * g / 255))
    bv=$((br * b / 255))

    set_val "$RED_LED" "$rv"
    set_val "$GREEN_LED" "$gv"
    set_val "$BLUE_LED" "$bv"

    if [ "$blink" = "1" ]; then
        [ "$rv" -gt 0 ] && set_trigger "$RED_LED" "timer"
        [ "$gv" -gt 0 ] && set_trigger "$GREEN_LED" "timer"
        [ "$bv" -gt 0 ] && set_trigger "$BLUE_LED" "timer"
    fi
}

set_color() {
    col="$1"
    br="${2:-$BRIGHTNESS}"
    case "$col" in
        green)        apply_rgb 0   255 0   0 "$br" ;;
        cyan)         apply_rgb 0   255 255 0 "$br" ;;
        blue)         apply_rgb 0   0   255 0 "$br" ;;
        purple)       apply_rgb 255 0   255 0 "$br" ;;
        yellow)       apply_rgb 255 255 0   0 "$br" ;;
        orange)       apply_rgb 255 85  0   0 "$br" ;;
        red)          apply_rgb 255 0   0   0 "$br" ;;
        white)        apply_rgb 255 255 255 0 "$br" ;;
        blink_red)    apply_rgb 255 0   0   1 "$br" ;;
        blink_yellow) apply_rgb 255 255 0   1 "$br" ;;
        blink_green)  apply_rgb 0   255 0   1 "$br" ;;
        blink_blue)   apply_rgb 0   0   255 1 "$br" ;;
        off)          apply_rgb 0   0   0   0 0     ;;
        *)            apply_rgb 0   0   255 0 "$br" ;;
    esac
}

port_listening() {
    hex=$(printf '%04X' "$1")
    grep -q ":${hex} .* 0A " /proc/net/tcp /proc/net/tcp6 2>/dev/null
}

detect_active_vpn() {
    if port_listening 24801 || port_listening 24800; then
        echo "Pol"
        return 0
    fi
    if [ "$(uci -q get passwall2.@global[0].enabled || echo 0)" = "1" ] && pidof xray sing-box v2ray hysteria >/dev/null 2>&1; then
        echo "Passwall2"
        return 0
    fi
    if [ "$(uci -q get passwall.@global[0].enabled || echo 0)" = "1" ] && pidof xray sing-box v2ray hysteria >/dev/null 2>&1; then
        echo "Passwall"
        return 0
    fi
    if pgrep -f 'zirgozar' >/dev/null 2>&1 && pidof xray sing-box v2ray >/dev/null 2>&1; then
        echo "Zirgozar"
        return 0
    fi
    if pidof xray sing-box v2ray hysteria mihomo clash >/dev/null 2>&1; then
        echo "VPN"
        return 0
    fi
    if ip link show up 2>/dev/null | grep -Eq ': (tun|utun|singtun|wg|pol)[0-9a-zA-Z_-]*:'; then
        echo "Tunnel"
        return 0
    fi
    echo "None"
    return 1
}

detect_proxy_url() {
    if port_listening 24801; then
        echo "http://127.0.0.1:24801"
        return 0
    fi
    for cfg in passwall passwall2; do
        p=$(uci -q get "${cfg}.@global[0].http_port" 2>/dev/null || true)
        if [ -n "$p" ] && [ "$p" -gt 0 ] 2>/dev/null && port_listening "$p"; then
            echo "http://127.0.0.1:${p}"
            return 0
        fi
    done
    echo ""
}

measure_ping_ms() {
    proxy_url=$(detect_proxy_url)

    if command -v curl >/dev/null 2>&1; then
        if [ -n "$proxy_url" ]; then
            t=$(curl --max-time "$TIMEOUT" -x "$proxy_url" -o /dev/null -s -w '%{time_total}' "$TEST_URL" 2>/dev/null) || {
                echo 9999
                return
            }
        else
            t=$(curl --max-time "$TIMEOUT" -o /dev/null -s -w '%{time_total}' "$TEST_URL" 2>/dev/null) || {
                echo 9999
                return
            }
        fi
        awk -v t="$t" 'BEGIN { printf "%d\n", (t * 1000) }'
    else
        t1=$(awk '{ printf "%d\n", ($1 * 1000) }' /proc/uptime)
        if [ -n "$proxy_url" ]; then
            if ! http_proxy="$proxy_url" wget -q -T "$TIMEOUT" -O /dev/null "$TEST_URL" 2>/dev/null; then
                echo 9999
                return
            fi
        else
            if ! wget -q -T "$TIMEOUT" -O /dev/null "$TEST_URL" 2>/dev/null; then
                echo 9999
                return
            fi
        fi
        t2=$(awk '{ printf "%d\n", ($1 * 1000) }' /proc/uptime)
        echo $((t2 - t1))
    fi
}

pick_color_for_ping() {
    ms_val="$1"
    if [ "$ms_val" -le 0 ] 2>/dev/null || [ "$ms_val" -ge 9999 ] 2>/dev/null; then
        echo "$FAIL_COLOR"
        return 0
    fi

    matched=""
    while IFS=' ' read -r limit col; do
        [ -z "$limit" ] && continue
        if [ "$ms_val" -lt "$limit" ] 2>/dev/null; then
            matched="$col"
            break
        fi
    done << EOR
$SORTED_RULES
EOR

    if [ -n "$matched" ]; then
        echo "$matched"
    else
        echo "$FAIL_COLOR"
    fi
}

detect_leds

if [ "${1:-}" = "--blue-only" ]; then
    set_color "$OFF_COLOR" "$BRIGHTNESS"
    echo "disabled 0 $OFF_COLOR None -" > "$STATUS_FILE"
    exit 0
fi

if [ "${1:-}" = "--preview" ]; then
    pcol="${2:-green}"
    pbr="${3:-$BRIGHTNESS}"
    set_color "$pcol" "$pbr"
    exit 0
fi

LAST_SIG=""
HISTORY=""

while true; do
    BR=$(current_brightness)
    VPN_NAME=$(detect_active_vpn || true)

    if [ "$VPN_NAME" = "None" ]; then
        STATE="off_vpn"
        COLOR="$OFF_COLOR"
        ms=0
    else
        ms=$(measure_ping_ms)
        COLOR=$(pick_color_for_ping "$ms")
        STATE="on_${COLOR}"
        if [ -z "$HISTORY" ]; then
            HISTORY="$ms"
        else
            HISTORY="${HISTORY},${ms}"
            HISTORY=$(echo "$HISTORY" | awk -F',' '{ s = (NF > 10 ? NF - 9 : 1); out = ""; for (i = s; i <= NF; i++) out = (out == "" ? $i : out "," $i); print out }')
        fi
    fi

    HIST_OUT="${HISTORY:--}"
    echo "${STATE} ${ms} ${COLOR} ${VPN_NAME} ${HIST_OUT}" > "$STATUS_FILE"

    SIG="${STATE}_${BR}"
    if [ "$SIG" != "$LAST_SIG" ]; then
        set_color "$COLOR" "$BR"
        LAST_SIG="$SIG"
    fi

    sleep "$INTERVAL"
done
EOF
chmod +x /usr/bin/pol-led.sh

# 3. Create instant LED color preview helper (4s preview, then restores active color)
cat << 'EOF' > /usr/bin/pol-led-preview.sh
#!/bin/sh
col="${1:-green}"
br="${2:-$(uci -q get pol-led.main.brightness || echo 90)}"
/usr/bin/pol-led.sh --preview "$col" "$br"
(
    sleep 4
    cur=$(awk '{print $3}' /tmp/pol-led.status 2>/dev/null || echo "blue")
    /usr/bin/pol-led.sh --preview "$cur" "$br"
) >/dev/null 2>&1 &
echo "ok"
EOF
chmod +x /usr/bin/pol-led-preview.sh

# 4. Create on-demand speed test helper (runs only when user clicks in LuCI)
cat << 'EOF' > /usr/bin/pol-led-speedtest.sh
#!/bin/sh
port_listening() {
    hex=$(printf '%04X' "$1")
    grep -q ":${hex} .* 0A " /proc/net/tcp /proc/net/tcp6 2>/dev/null
}

PROXY_ARG=""
if port_listening 24801; then
    PROXY_ARG="-x http://127.0.0.1:24801"
else
    for cfg in passwall passwall2; do
        p=$(uci -q get "${cfg}.@global[0].http_port" 2>/dev/null || true)
        if [ -n "$p" ] && [ "$p" -gt 0 ] 2>/dev/null && port_listening "$p"; then
            PROXY_ARG="-x http://127.0.0.1:${p}"
            break
        fi
    done
fi

if ! command -v curl >/dev/null 2>&1; then
    echo '{"error":"curl not found"}'
    exit 1
fi

t_ping=$(curl --max-time 4 $PROXY_ARG -o /dev/null -s -w '%{time_total}' 'http://www.gstatic.com/generate_204' 2>/dev/null || echo "0")
ping_ms=$(awk -v t="$t_ping" 'BEGIN { printf "%d", (t * 1000) }')

dl_bps=$(curl --max-time 12 $PROXY_ARG -o /dev/null -s -w '%{speed_download}' 'https://speed.cloudflare.com/__down?bytes=5000000' 2>/dev/null || echo "0")
dl_mbps=$(awk -v b="$dl_bps" 'BEGIN { printf "%.2f", (b * 8 / 1000000) }')

ul_bps=$(head -c 2097152 /dev/zero | curl --max-time 12 $PROXY_ARG -o /dev/null -s -w '%{speed_upload}' -X POST --data-binary @- 'https://speed.cloudflare.com/__up' 2>/dev/null || echo "0")
ul_mbps=$(awk -v b="$ul_bps" 'BEGIN { printf "%.2f", (b * 8 / 1000000) }')

printf '{"ping":%s,"download":%s,"upload":%s}\n' "$ping_ms" "$dl_mbps" "$ul_mbps"
EOF
chmod +x /usr/bin/pol-led-speedtest.sh

# 5. Create procd init service with UCI reload trigger
cat << 'EOF' > /etc/init.d/pol-led
#!/bin/sh /etc/rc.common

START=99
STOP=10
USE_PROCD=1

start_service() {
    local enabled
    enabled=$(uci -q get pol-led.main.enabled || echo "1")
    if [ "$enabled" != "1" ]; then
        /usr/bin/pol-led.sh --blue-only
        return 0
    fi

    procd_open_instance
    procd_set_param command /usr/bin/pol-led.sh
    procd_set_param respawn
    procd_close_instance
}

service_triggers() {
    procd_add_reload_trigger "pol-led"
}

reload_service() {
    stop
    start
}
EOF
chmod +x /etc/init.d/pol-led

# 6. Create LuCI menu registration (Services -> LED Ping)
mkdir -p /usr/share/luci/menu.d /usr/share/rpcd/acl.d /www/luci-static/resources/view/pol-led

cat << 'EOF' > /usr/share/luci/menu.d/luci-app-pol-led.json
{
	"admin/services/pol-led": {
		"title": "LED Ping",
		"order": 90,
		"action": {
			"type": "view",
			"path": "pol-led/settings"
		},
		"depends": {
			"acl": [ "luci-app-pol-led" ]
		}
	}
}
EOF

# 7. Create rpcd ACL permissions for LuCI
cat << 'EOF' > /usr/share/rpcd/acl.d/luci-app-pol-led.json
{
	"luci-app-pol-led": {
		"description": "Grant access to LED Ping settings, status, preview and speed test",
		"read": {
			"uci": [ "pol-led" ],
			"file": {
				"/tmp/pol-led.status": [ "read" ],
				"/usr/bin/pol-led-speedtest.sh": [ "exec" ],
				"/usr/bin/pol-led-preview.sh": [ "exec" ]
			}
		},
		"write": {
			"uci": [ "pol-led" ]
		}
	}
}
EOF

# 8. Create modern bilingual (FA/EN) lightweight LuCI UI with blinking orb, sparkline, preview & night mode
cat << 'EOF' > /www/luci-static/resources/view/pol-led/settings.js
'use strict';
'require view';
'require form';
'require fs';
'require poll';

var LANG = (window.localStorage && localStorage.getItem('ledping_lang')) || 'fa';
var THEME = (window.localStorage && localStorage.getItem('ledping_theme')) || 'auto';
var ACTIVE_TAB = (window.localStorage && localStorage.getItem('ledping_tab')) || 'home';

var I18N = {
	fa: {
		pageTitle: 'LED Ping',
		version: 'نسخه ۱٫۰',
		pageDesc: 'مدیریت هوشمند چراغ وضعیت وی‌پی‌ان در روتر شما',
		tabHome: 'خانه',
		tabSettings: 'تنظیمات',
		tabRules: 'بازه‌های رنگ',
		statusTitle: 'وضعیت',
		connected: 'متصل',
		disconnected: 'خاموش',
		timeoutBadge: 'قطعی',
		lblVpn: 'سرویس فعال',
		lblPing: 'پینگ واقعی',
		lblColor: 'رنگ چراغ',
		mainSec: 'تنظیمات اصلی',
		enabled: 'فعال‌سازی سرویس',
		brightness: 'شدت نور چراغ (1 تا 255)',
		interval: 'بازه زمانی بررسی (ثانیه)',
		offColor: 'رنگ وقتی وی‌پی‌ان خاموش است',
		failColor: 'رنگ در قطعی یا بالاتر از آخرین سقف',
		testUrl: 'نشانی تست پینگ',
		nightEnabled: 'فعال‌سازی حالت شب (برنامه زمانی نور)',
		nightStart: 'ساعت شروع حالت شب (0 تا 23)',
		nightEnd: 'ساعت پایان حالت شب (0 تا 23)',
		nightBrightness: 'شدت نور در شب (0 = خاموش)',
		rulesSec: 'بازه رنگ‌های پینگ (حداکثر ۵ سطر)',
		rulesDesc: 'برای هر سطر رنگ و سقف پینگ (میلی‌ثانیه) را مشخص کنید (حداکثر ۵ بازه).',
		addBtn: '+ افزودن رنگ و سقف جدید',
		colorLabel: 'رنگ چراغ',
		maxMsLabel: 'سقف پینگ (میلی‌ثانیه)',
		maxAlert: 'حداکثر ۵ سطر رنگ می‌توانید اضافه کنید.',
		speedTitle: 'تست سرعت تونل',
		speedHint: 'سنجش پینگ، دانلود و آپلود واقعی از داخل وی‌پی‌ان',
		speedBtn: 'شروع تست',
		speedRunning: 'در حال تست...',
		speedWait: 'در حال اندازه‌گیری...',
		speedErr: 'خطا در اجرای تست سرعت.',
		ping: 'پینگ',
		download: 'دانلود',
		upload: 'آپلود',
		previewTitle: 'تست فوری رنگ روی روتر',
		previewHint: 'روی هر رنگ بزنید تا ۴ ثانیه روی روتر روشن شود',
		previewDone: 'در حال نمایش روی روتر (۴ ثانیه)...',
		historyLabel: 'نمودار ۱۰ تست آخر پینگ',
		none: 'خاموش'
	},
	en: {
		pageTitle: 'LED Ping',
		version: 'Version 1.0',
		pageDesc: 'Smart RGB LED VPN ping monitor for your OpenWrt router',
		tabHome: 'Home',
		tabSettings: 'Settings',
		tabRules: 'Color Rules',
		statusTitle: 'Status',
		connected: 'Connected',
		disconnected: 'Idle',
		timeoutBadge: 'Timeout',
		lblVpn: 'Active Service',
		lblPing: 'Real Ping',
		lblColor: 'LED Color',
		mainSec: 'General Settings',
		enabled: 'Enable Service',
		brightness: 'LED Brightness (1–255)',
		interval: 'Check Interval (seconds)',
		offColor: 'Idle Color (VPN Off)',
		failColor: 'Timeout / High-Ping Color',
		testUrl: 'Ping Test URL',
		nightEnabled: 'Enable Night Mode Schedule',
		nightStart: 'Night Start Hour (0–23)',
		nightEnd: 'Night End Hour (0–23)',
		nightBrightness: 'Night Brightness (0 = Off)',
		rulesSec: 'Ping Color Rules (Max 5 Rows)',
		rulesDesc: 'Pick a color and millisecond ceiling for each rule (max 5 rows).',
		addBtn: '+ Add Color Rule',
		colorLabel: 'LED Color',
		maxMsLabel: 'Max Ping (ms)',
		maxAlert: 'You can add a maximum of 5 color rules.',
		speedTitle: 'VPN Speed Test',
		speedHint: 'Measure real ping, download and upload through VPN',
		speedBtn: 'Run Test',
		speedRunning: 'Testing...',
		speedWait: 'Measuring speed...',
		speedErr: 'Speed test failed.',
		ping: 'Ping',
		download: 'Down',
		upload: 'Up',
		previewTitle: 'Instant Router LED Preview',
		previewHint: 'Tap any color to light up your router for 4 seconds',
		previewDone: 'Previewing on router (4s)...',
		historyLabel: 'Last 10 Ping Checks',
		none: 'Off'
	}
};

function t(k) { return (I18N[LANG] && I18N[LANG][k]) || k; }

var COLOR_META = {
	green:        { hex: '#22c55e', fa: 'سبز',          en: 'Green',           blink: false },
	cyan:         { hex: '#06b6d4', fa: 'فیروزه‌ای',    en: 'Cyan',            blink: false },
	blue:         { hex: '#3b82f6', fa: 'آبی',          en: 'Blue',            blink: false },
	purple:       { hex: '#a855f7', fa: 'بنفش',         en: 'Purple',          blink: false },
	yellow:       { hex: '#eab308', fa: 'زرد',          en: 'Yellow',          blink: false },
	orange:       { hex: '#f97316', fa: 'نارنجی',       en: 'Orange',          blink: false },
	red:          { hex: '#ef4444', fa: 'قرمز',         en: 'Red',             blink: false },
	white:        { hex: '#f1f5f9', fa: 'سفید',         en: 'White',           blink: false },
	blink_red:    { hex: '#ef4444', fa: 'قرمز چشمک‌زن', en: 'Blinking Red',    blink: true  },
	blink_yellow: { hex: '#eab308', fa: 'زرد چشمک‌زن',  en: 'Blinking Yellow', blink: true  },
	blink_green:  { hex: '#22c55e', fa: 'سبز چشمک‌زن',  en: 'Blinking Green',  blink: true  },
	blink_blue:   { hex: '#3b82f6', fa: 'آبی چشمک‌زن',  en: 'Blinking Blue',   blink: true  },
	off:          { hex: '#64748b', fa: 'خاموش',        en: 'Off',             blink: false }
};

var PREVIEW_KEYS = ['green', 'cyan', 'blue', 'purple', 'yellow', 'orange', 'red', 'white', 'blink_red'];

function colorName(key) {
	var c = COLOR_META[key];
	return c ? (c[LANG] || c.en) : key;
}

function addColorChoices(opt) {
	Object.keys(COLOR_META).forEach(function(key) {
		opt.value(key, colorName(key));
	});
}

function resolvedTheme() {
	if (THEME === 'auto') {
		return (window.matchMedia && window.matchMedia('(prefers-color-scheme: light)').matches) ? 'light' : 'dark';
	}
	return THEME;
}

function injectTheme() {
	if (document.getElementById('vpn-led-theme')) return;
	document.head.appendChild(E('style', { 'id': 'vpn-led-theme' }, [
		'@keyframes lpBlink { 0%, 100% { opacity: 1; filter: drop-shadow(0 0 9px var(--led-hex)); } 50% { opacity: 0.12; filter: drop-shadow(0 0 1px var(--led-hex)); } }',
		'@keyframes lpGlow { 0%, 100% { opacity: 0.9; filter: drop-shadow(0 0 6px var(--led-hex)); } 50% { opacity: 1; filter: drop-shadow(0 0 14px var(--led-hex)); } }',
		'.lp-shell { --bg-page: linear-gradient(180deg, #16233a 0%, #101b2e 100%); --bg-card: linear-gradient(180deg, #213456 0%, #1a2a47 100%); --bg-inset: rgba(11, 20, 38, 0.55); --border-card: rgba(147, 197, 253, 0.24); --glow-card: 0 8px 24px rgba(2, 10, 28, 0.45), inset 0 1px 0 rgba(255,255,255,0.12), 0 3px 14px rgba(59, 130, 246, 0.18); --txt-main: #f1f5f9; --txt-muted: #94a3b8; --input-bg: rgba(11, 20, 38, 0.65); --input-border: rgba(147, 197, 253, 0.28); max-width: 820px; margin: 0 auto; padding: 14px; border-radius: 22px; background: var(--bg-page); color: var(--txt-main); box-shadow: 0 12px 32px rgba(8, 15, 30, 0.35); }',
		'.lp-shell.lp-light { --bg-page: linear-gradient(180deg, #e8eef7 0%, #dce5f2 100%); --bg-card: linear-gradient(180deg, #ffffff 0%, #f8fafc 100%); --bg-inset: rgba(15, 23, 42, 0.05); --border-card: rgba(37, 99, 235, 0.16); --glow-card: 0 8px 22px rgba(15, 23, 42, 0.08), inset 0 1px 0 #ffffff; --txt-main: #0f172a; --txt-muted: #475569; --input-bg: #f1f5f9; --input-border: rgba(100, 116, 139, 0.3); }',
		'.lp-shell > h2, .lp-shell > .cbi-map-descr { display: none !important; }',
		'.lp-gcard { background: var(--bg-card); border: 1px solid var(--border-card); border-radius: 20px; padding: 16px; margin-bottom: 14px; box-shadow: var(--glow-card); }',
		'.lp-brand-row { display: flex; align-items: center; justify-content: space-between; gap: 12px; margin-bottom: 10px; }',
		'.lp-ver-pill { display: inline-block; padding: 4px 12px; border-radius: 999px; font-size: 12px; font-weight: 700; background: var(--bg-inset); border: 1px solid var(--border-card); color: var(--txt-main); }',
		'.lp-subtitle { font-size: 12.5px; color: var(--txt-muted); margin-bottom: 14px; }',
		'.lp-ctrl-row { display: flex; flex-wrap: wrap; align-items: center; justify-content: space-between; gap: 10px; }',
		'.lp-blue-pill { display: inline-flex; align-items: center; gap: 8px; padding: 8px 16px; border-radius: 12px; font-size: 13px; font-weight: 700; color: #ffffff; cursor: pointer; border: 1px solid rgba(147, 197, 253, 0.55); background: linear-gradient(180deg, #3b82f6 0%, #1d4ed8 100%); box-shadow: 0 4px 14px rgba(37, 99, 235, 0.45), inset 0 1px 0 rgba(255,255,255,0.35); }',
		'.lp-theme-grp { display: inline-flex; align-items: center; gap: 4px; padding: 4px; border-radius: 13px; background: var(--bg-inset); border: 1px solid var(--border-card); }',
		'.lp-tbtn { width: 38px; height: 34px; display: inline-flex; align-items: center; justify-content: center; border-radius: 10px; border: none; background: transparent; color: var(--txt-muted); cursor: pointer; font-size: 15px; transition: all 0.18s; }',
		'.lp-tbtn.active { color: #ffffff; background: linear-gradient(180deg, #3b82f6 0%, #1d4ed8 100%); box-shadow: 0 3px 10px rgba(37, 99, 235, 0.45), inset 0 1px 0 rgba(255,255,255,0.35); }',
		'.lp-nav { display: flex; align-items: center; gap: 6px; padding: 6px; border-radius: 18px; background: var(--bg-card); border: 1px solid var(--border-card); box-shadow: var(--glow-card); margin-bottom: 14px; }',
		'.lp-nav-btn { flex: 1; display: inline-flex; align-items: center; justify-content: center; gap: 6px; padding: 9px 10px; border-radius: 13px; border: 1px solid transparent; background: transparent; color: var(--txt-muted); font-size: 13px; font-weight: 700; cursor: pointer; transition: all 0.18s; }',
		'.lp-nav-btn.active { color: #ffffff; border-color: rgba(147, 197, 253, 0.55); background: linear-gradient(180deg, #3b82f6 0%, #1d4ed8 100%); box-shadow: 0 4px 14px rgba(37, 99, 235, 0.45), inset 0 1px 0 rgba(255,255,255,0.35); }',
		'.lp-st-head { display: flex; align-items: center; justify-content: space-between; margin-bottom: 14px; }',
		'.lp-st-title { display: inline-flex; align-items: center; gap: 8px; font-size: 15px; font-weight: 800; }',
		'.lp-st-pill { display: inline-flex; align-items: center; gap: 7px; padding: 5px 13px; border-radius: 999px; font-size: 12.5px; font-weight: 700; border: 1px solid var(--led-hex); background: var(--led-tint); color: var(--led-hex); }',
		'.lp-st-dot { width: 9px; height: 9px; border-radius: 50%; background: var(--led-hex); box-shadow: 0 0 8px var(--led-hex); }',
		'.lp-st-dot.is-blink { animation: lpBlink 0.85s ease-in-out infinite; }',
		'.lp-st-grid { display: flex; align-items: center; justify-content: space-between; gap: 14px; margin-bottom: 14px; }',
		'.lp-kv-list { flex: 1; display: flex; flex-direction: column; gap: 9px; }',
		'.lp-kv { display: flex; align-items: center; justify-content: space-between; font-size: 13px; padding-bottom: 7px; border-bottom: 1px solid rgba(148,163,184,0.14); }',
		'.lp-kv:last-child { border-bottom: none; padding-bottom: 0; }',
		'.lp-k { color: var(--txt-muted); }',
		'.lp-v { font-weight: 700; direction: ltr; }',
		'.lp-puck { flex-shrink: 0; width: 82px; height: 82px; display: flex; align-items: center; justify-content: center; border-radius: 18px; background: var(--bg-inset); border: 1px solid var(--border-card); }',
		'.lp-ring-solid { animation: lpGlow 2.4s ease-in-out infinite; }',
		'.lp-ring-blink { animation: lpBlink 0.8s ease-in-out infinite; }',
		'.lp-spark-wrap { background: var(--bg-inset); border: 1px solid var(--border-card); border-radius: 14px; padding: 10px 12px; }',
		'.lp-spark-top { display: flex; justify-content: space-between; font-size: 11.5px; color: var(--txt-muted); margin-bottom: 8px; }',
		'.lp-spark { display: flex; align-items: flex-end; gap: 6px; height: 34px; direction: ltr; }',
		'.lp-bar { flex: 1; border-radius: 5px 5px 2px 2px; min-height: 5px; }',
		'.lp-metrics { display: grid; grid-template-columns: repeat(3, 1fr); gap: 8px; margin-top: 10px; }',
		'.lp-mbox { border-radius: 13px; padding: 9px; background: var(--bg-inset); border: 1px solid var(--border-card); text-align: center; }',
		'.lp-mlbl { font-size: 11px; color: var(--txt-muted); }',
		'.lp-mval { font-size: 14px; font-weight: 800; margin-top: 3px; direction: ltr; }',
		'.lp-swatches { display: flex; flex-wrap: wrap; gap: 8px; margin-top: 10px; }',
		'.lp-swatch { display: inline-flex; align-items: center; gap: 6px; padding: 6px 11px; border-radius: 999px; border: 1px solid var(--border-card); background: var(--bg-inset); cursor: pointer; font-size: 12px; font-weight: 600; color: var(--txt-main); }',
		'.lp-sdot { width: 11px; height: 11px; border-radius: 50%; flex-shrink: 0; }',
		'.lp-hidden { display: none !important; }',
		'.lp-shell #cbi-pol-led-main, .lp-shell #cbi-pol-led-rule { background: var(--bg-card) !important; border: 1px solid var(--border-card) !important; border-radius: 20px !important; padding: 16px !important; margin-bottom: 14px !important; box-shadow: var(--glow-card) !important; color: var(--txt-main) !important; }',
		'.lp-shell #cbi-pol-led-main h3, .lp-shell #cbi-pol-led-rule h3, .lp-shell .cbi-value-title, .lp-shell .cbi-section-descr { color: var(--txt-main) !important; }',
		'.lp-shell .cbi-section-descr { opacity: 0.78; }',
		'.lp-shell input[type="text"], .lp-shell select, .lp-shell .cbi-dropdown { background: var(--input-bg) !important; color: var(--txt-main) !important; border: 1px solid var(--input-border) !important; border-radius: 10px !important; }',
		'.lp-shell #cbi-pol-led-rule .cbi-section-node { position: relative; border: 1px solid var(--border-card); border-radius: 14px; padding: 14px 14px 6px; margin-bottom: 10px; background: var(--bg-inset); }',
		'.lp-shell #cbi-pol-led-rule .cbi-section-remove { position: absolute; top: 10px; inset-inline-end: 10px; margin: 0; padding: 0; z-index: 5; }',
		'.lp-shell #cbi-pol-led-rule .cbi-section-remove .cbi-button { padding: 3px 10px; font-size: 12px; border-radius: 8px; color: #f87171; border: 1px solid rgba(248,113,113,0.45); background: rgba(239,68,68,0.14); }',
		'.lp-shell .cbi-section-create .cbi-button { color: #ffffff !important; border: 1px solid rgba(147,197,253,0.5) !important; background: linear-gradient(180deg, #3b82f6 0%, #1d4ed8 100%) !important; border-radius: 11px !important; padding: 7px 14px !important; font-weight: 700 !important; }',
		'@media (min-width: 640px) { .lp-shell #cbi-pol-led-rule .cbi-section-node { display: grid; grid-template-columns: 1fr 1fr; gap: 12px; padding-inline-end: 84px; } .lp-shell #cbi-pol-led-rule .cbi-value { margin-bottom: 0; } }'
	].join('\n')));
}

function buildLogoSvg() {
	var d = E('div', { 'style': 'width:46px;height:46px;flex-shrink:0;' });
	d.innerHTML = '<svg width="46" height="46" viewBox="0 0 48 48" fill="none" xmlns="http://www.w3.org/2000/svg">' +
		'<defs><linearGradient id="lg1" x1="0" y1="0" x2="48" y2="48"><stop offset="0%" stop-color="#22c55e"/><stop offset="50%" stop-color="#38bdf8"/><stop offset="100%" stop-color="#a855f7"/></linearGradient></defs>' +
		'<circle cx="24" cy="24" r="20" stroke="url(#lg1)" stroke-width="4" fill="rgba(15,23,42,0.5)"/>' +
		'<path d="M12 24h5l3-7 4 14 3-7h9" stroke="#ffffff" stroke-width="2.6" stroke-linecap="round" stroke-linejoin="round"/>' +
		'</svg>';
	return d;
}

function buildRouterSvg(hex, isBlink, isOff) {
	var ringCls = isOff ? '' : (isBlink ? 'lp-ring-blink' : 'lp-ring-solid');
	var ringCol = isOff ? '#475569' : hex;
	var wrap = E('div', { 'class': 'lp-puck' });
	wrap.innerHTML = '<svg width="58" height="58" viewBox="0 0 64 64" fill="none" xmlns="http://www.w3.org/2000/svg">' +
		'<ellipse cx="32" cy="18" rx="22" ry="7" fill="#e2e8f0"/>' +
		'<path d="M10 18v12c0 3.9 9.8 7 22 7s22-3.1 22-7V18c0 3.9-9.8 7-22 7s-22-3.1-22-7z" fill="#cbd5e1"/>' +
		'<path d="M10 33v13c0 3.9 9.8 7 22 7s22-3.1 22-7V33c0 3.9-9.8 7-22 7s-22-3.1-22-7z" fill="#94a3b8"/>' +
		'<path class="' + ringCls + '" d="M10 31.5c0 3.9 9.8 7 22 7s22-3.1 22-7" stroke="' + ringCol + '" stroke-width="3.8" stroke-linecap="round"/>' +
		'</svg>';
	return wrap;
}

function renderStatusCard(raw) {
	var parts = (raw || '').trim().split(/\s+/);
	var state = parts[0] || 'unknown';
	var ms = parseInt(parts[1], 10);
	var colKey = parts[2] || 'blue';
	var vpnName = parts[3] || 'None';
	var histStr = parts[4] || '-';
	var col = COLOR_META[colKey] || { hex: '#3b82f6', fa: 'آبی', en: 'Blue', blink: false };

	var pillText = t('disconnected');
	var pingVal = '—';
	if (state.indexOf('on_') === 0) {
		if (!isNaN(ms) && ms > 0 && ms < 9999) {
			pillText = t('connected');
			pingVal = ms + ' ms';
		} else {
			pillText = t('timeoutBadge');
			pingVal = 'Timeout';
		}
	}

	var pulseIcon = E('span', { 'style': 'display:inline-flex;opacity:0.85;' });
	pulseIcon.innerHTML = '<svg width="18" height="18" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round"><polyline points="22 12 18 12 15 21 9 3 6 12 2 12"/></svg>';

	var children = [
		E('div', { 'class': 'lp-st-head' }, [
			E('div', { 'class': 'lp-st-title' }, [ pulseIcon, E('span', {}, t('statusTitle')) ]),
			E('span', { 'class': 'lp-st-pill' }, [
				E('span', { 'class': 'lp-st-dot' + (col.blink ? ' is-blink' : '') }),
				E('span', {}, pillText)
			])
		]),
		E('div', { 'class': 'lp-st-grid' }, [
			E('div', { 'class': 'lp-kv-list' }, [
				E('div', { 'class': 'lp-kv' }, [ E('span', { 'class': 'lp-k' }, t('lblVpn')), E('span', { 'class': 'lp-v' }, vpnName === 'None' ? t('none') : vpnName) ]),
				E('div', { 'class': 'lp-kv' }, [ E('span', { 'class': 'lp-k' }, t('lblPing')), E('span', { 'class': 'lp-v' }, pingVal) ]),
				E('div', { 'class': 'lp-kv' }, [ E('span', { 'class': 'lp-k' }, t('lblColor')), E('span', { 'class': 'lp-v', 'style': 'color:' + col.hex + ';' }, colorName(colKey)) ])
			]),
			buildRouterSvg(col.hex, col.blink, colKey === 'off')
		])
	];

	if (histStr && histStr !== '-') {
		var vals = histStr.split(',').map(function(v) { return parseInt(v, 10) || 0; });
		var maxV = Math.max.apply(null, vals.map(function(v) { return v >= 9999 ? 1000 : v; }).concat([300]));
		var bars = vals.map(function(v) {
			var norm = v >= 9999 ? maxV : v;
			var pct = Math.max(18, Math.round((norm / maxV) * 100));
			var bCol = v >= 9999 ? '#ef4444' : (v < 200 ? '#22c55e' : (v < 500 ? '#a855f7' : '#ef4444'));
			return E('div', {
				'class': 'lp-bar',
				'title': v >= 9999 ? 'Timeout' : (v + ' ms'),
				'style': 'height:' + pct + '%;background:' + bCol + ';box-shadow:0 0 8px ' + bCol + '66;'
			});
		});
		children.push(E('div', { 'class': 'lp-spark-wrap' }, [
			E('div', { 'class': 'lp-spark-top' }, [
				E('span', {}, t('historyLabel')),
				E('span', { 'style': 'direction:ltr;' }, 'max ' + maxV + ' ms')
			]),
			E('div', { 'class': 'lp-spark' }, bars)
		]));
	}

	return E('div', {
		'id': 'pol-led-status-box',
		'class': 'lp-gcard',
		'style': '--led-hex:' + col.hex + ';--led-tint:' + col.hex + '1f;'
	}, children);
}

function buildSpeedCard() {
	var pVal = E('div', { 'class': 'lp-mval' }, '—');
	var dVal = E('div', { 'class': 'lp-mval', 'style': 'color:#22c55e;' }, '—');
	var uVal = E('div', { 'class': 'lp-mval', 'style': 'color:#38bdf8;' }, '—');
	var hintEl = E('div', { 'class': 'lp-subtitle', 'style': 'margin-bottom:0;' }, t('speedHint'));

	var btn = E('button', {
		'type': 'button',
		'class': 'lp-blue-pill',
		'click': function() {
			btn.disabled = true;
			btn.textContent = t('speedRunning');
			hintEl.textContent = t('speedWait');
			fs.exec('/usr/bin/pol-led-speedtest.sh').then(function(res) {
				btn.disabled = false;
				btn.textContent = t('speedBtn');
				if (!res || res.code !== 0 || !res.stdout) { hintEl.textContent = t('speedErr'); return; }
				try {
					var data = JSON.parse(res.stdout);
					if (data.error) { hintEl.textContent = data.error; return; }
					pVal.textContent = data.ping + ' ms';
					dVal.textContent = data.download + ' Mbps';
					uVal.textContent = data.upload + ' Mbps';
					hintEl.textContent = t('speedHint');
				} catch (e) { hintEl.textContent = t('speedErr'); }
			}).catch(function() {
				btn.disabled = false;
				btn.textContent = t('speedBtn');
				hintEl.textContent = t('speedErr');
			});
		}
	}, t('speedBtn'));

	return E('div', { 'class': 'lp-gcard' }, [
		E('div', { 'style': 'display:flex;align-items:center;justify-content:space-between;gap:10px;' }, [
			E('div', {}, [ E('div', { 'style': 'font-weight:800;font-size:14px;margin-bottom:3px;' }, t('speedTitle')), hintEl ]),
			btn
		]),
		E('div', { 'class': 'lp-metrics' }, [
			E('div', { 'class': 'lp-mbox' }, [ E('div', { 'class': 'lp-mlbl' }, t('ping')), pVal ]),
			E('div', { 'class': 'lp-mbox' }, [ E('div', { 'class': 'lp-mlbl' }, t('download')), dVal ]),
			E('div', { 'class': 'lp-mbox' }, [ E('div', { 'class': 'lp-mlbl' }, t('upload')), uVal ])
		])
	]);
}

function buildPreviewCard() {
	var hintEl = E('div', { 'class': 'lp-subtitle', 'style': 'margin-bottom:0;' }, t('previewHint'));
	var swatches = PREVIEW_KEYS.map(function(k) {
		var c = COLOR_META[k];
		return E('button', {
			'type': 'button',
			'class': 'lp-swatch',
			'click': function() {
				hintEl.textContent = t('previewDone');
				fs.exec('/usr/bin/pol-led-preview.sh', [k]).then(function() {
					setTimeout(function() { hintEl.textContent = t('previewHint'); }, 3500);
				}).catch(function() {});
			}
		}, [
			E('span', { 'class': 'lp-sdot', 'style': 'background:' + c.hex + ';box-shadow:0 0 6px ' + c.hex + ';' }),
			E('span', {}, colorName(k))
		]);
	});

	return E('div', { 'class': 'lp-gcard' }, [
		E('div', { 'style': 'font-weight:800;font-size:14px;margin-bottom:3px;' }, t('previewTitle')),
		hintEl,
		E('div', { 'class': 'lp-swatches' }, swatches)
	]);
}

return view.extend({
	load: function() {
		return fs.read('/tmp/pol-led.status').catch(function() { return ''; });
	},

	render: function(statusRaw) {
		var m, s, s2, o;

		injectTheme();

		m = new form.Map('pol-led', t('pageTitle'), t('pageDesc'));

		s = m.section(form.NamedSection, 'main', 'settings', t('mainSec'));
		s.anonymous = true;
		s.addremove = false;

		o = s.option(form.Flag, 'enabled', t('enabled'));
		o.default = '1';
		o.rmempty = false;

		o = s.option(form.Value, 'brightness', t('brightness'));
		o.datatype = 'range(1,255)';
		o.default = '90';
		o.rmempty = false;

		o = s.option(form.Value, 'interval', t('interval'));
		o.datatype = 'range(3,300)';
		o.default = '30';
		o.rmempty = false;

		o = s.option(form.ListValue, 'off_color', t('offColor'));
		addColorChoices(o);
		o.default = 'blue';

		o = s.option(form.ListValue, 'fail_color', t('failColor'));
		addColorChoices(o);
		o.default = 'blink_red';

		o = s.option(form.Flag, 'night_enabled', t('nightEnabled'));
		o.default = '0';
		o.rmempty = false;

		o = s.option(form.Value, 'night_start', t('nightStart'));
		o.datatype = 'range(0,23)';
		o.default = '23';
		o.depends('night_enabled', '1');

		o = s.option(form.Value, 'night_end', t('nightEnd'));
		o.datatype = 'range(0,23)';
		o.default = '7';
		o.depends('night_enabled', '1');

		o = s.option(form.Value, 'night_brightness', t('nightBrightness'));
		o.datatype = 'range(0,255)';
		o.default = '0';
		o.depends('night_enabled', '1');

		o = s.option(form.Value, 'test_url', t('testUrl'));
		o.default = 'http://www.gstatic.com/generate_204';
		o.rmempty = false;

		s2 = m.section(form.TypedSection, 'rule', t('rulesSec'), t('rulesDesc'));
		s2.anonymous = true;
		s2.addremove = true;
		s2.maxrows = 5;
		s2.addbtntitle = t('addBtn');

		o = s2.option(form.ListValue, 'color', t('colorLabel'));
		addColorChoices(o);
		o.default = 'green';

		o = s2.option(form.Value, 'max_ms', t('maxMsLabel'));
		o.datatype = 'uinteger';
		o.default = '200';
		o.rmempty = false;

		poll.add(function() {
			return fs.read('/tmp/pol-led.status').catch(function() { return ''; }).then(function(raw) {
				var oldBox = document.getElementById('pol-led-status-box');
				if (oldBox && oldBox.parentNode) {
					oldBox.parentNode.replaceChild(renderStatusCard(raw), oldBox);
				}
			});
		}, 5);

		return m.render().then(function(node) {
			var isRtl = (LANG === 'fa');
			node.setAttribute('dir', isRtl ? 'rtl' : 'ltr');
			node.style.textAlign = isRtl ? 'right' : 'left';
			node.classList.add('lp-shell');
			if (resolvedTheme() === 'light') node.classList.add('lp-light');

			if (window.matchMedia) {
				var mq = window.matchMedia('(prefers-color-scheme: light)');
				if (mq.addEventListener) mq.addEventListener('change', function() { if (THEME === 'auto') node.classList.toggle('lp-light', mq.matches); });
			}
			function applyTheme(mode) {
				THEME = mode;
				if (window.localStorage) localStorage.setItem('ledping_theme', mode);
				node.classList.toggle('lp-light', resolvedTheme() === 'light');
				['dark', 'light', 'auto'].forEach(function(k) {
					var el = node.querySelector('[data-lp-theme="' + k + '"]');
					if (el) el.classList.toggle('active', k === mode);
				});
			}

			var headerCard = E('div', { 'class': 'lp-gcard' }, [
				E('div', { 'class': 'lp-brand-row' }, [
					buildLogoSvg(),
					E('div', { 'style': 'display:flex;align-items:center;gap:8px;' }, [
						E('span', { 'style': 'font-size:16px;font-weight:800;' }, t('pageTitle')),
						E('span', { 'class': 'lp-ver-pill' }, t('version'))
					])
				]),
				E('div', { 'class': 'lp-subtitle' }, t('pageDesc')),
				E('div', { 'class': 'lp-ctrl-row' }, [
					E('button', {
						'type': 'button',
						'class': 'lp-blue-pill',
						'click': function() {
							if (window.localStorage) localStorage.setItem('ledping_lang', LANG === 'fa' ? 'en' : 'fa');
							window.location.reload();
						}
					}, LANG === 'fa' ? 'فارسی ▾' : 'English ▾'),
					E('div', { 'class': 'lp-theme-grp' }, [
						E('button', { 'type': 'button', 'class': 'lp-tbtn' + (THEME === 'dark' ? ' active' : ''), 'data-lp-theme': 'dark', 'title': 'Dark', 'click': function() { applyTheme('dark'); } }, '☾'),
						E('button', { 'type': 'button', 'class': 'lp-tbtn' + (THEME === 'light' ? ' active' : ''), 'data-lp-theme': 'light', 'title': 'Light', 'click': function() { applyTheme('light'); } }, '☀'),
						E('button', { 'type': 'button', 'class': 'lp-tbtn' + (THEME === 'auto' ? ' active' : ''), 'data-lp-theme': 'auto', 'title': 'System', 'click': function() { applyTheme('auto'); } }, '🖥')
					])
				])
			]);

			var homeWrap = E('div', { 'id': 'lp-tab-home' }, [
				renderStatusCard(statusRaw),
				buildSpeedCard(),
				buildPreviewCard()
			]);

			var mainSec = node.querySelector('#cbi-pol-led-main');
			var ruleSec = node.querySelector('#cbi-pol-led-rule');

			function setTab(tab) {
				ACTIVE_TAB = tab;
				if (window.localStorage) localStorage.setItem('ledping_tab', tab);
				homeWrap.classList.toggle('lp-hidden', tab !== 'home');
				if (mainSec) mainSec.classList.toggle('lp-hidden', tab !== 'settings');
				if (ruleSec) ruleSec.classList.toggle('lp-hidden', tab !== 'rules');
				['home', 'settings', 'rules'].forEach(function(k) {
					var b = node.querySelector('[data-lp-tab="' + k + '"]');
					if (b) b.classList.toggle('active', k === tab);
				});
			}

			var navBar = E('div', { 'class': 'lp-nav' }, [
				E('button', { 'type': 'button', 'class': 'lp-nav-btn', 'data-lp-tab': 'home', 'click': function() { setTab('home'); } }, t('tabHome')),
				E('button', { 'type': 'button', 'class': 'lp-nav-btn', 'data-lp-tab': 'settings', 'click': function() { setTab('settings'); } }, t('tabSettings')),
				E('button', { 'type': 'button', 'class': 'lp-nav-btn', 'data-lp-tab': 'rules', 'click': function() { setTab('rules'); } }, t('tabRules'))
			]);

			function fixCards() {
				node.querySelectorAll('#cbi-pol-led-rule .cbi-section-remove').forEach(function(rem) {
					var next = rem.nextElementSibling;
					if (next && next.classList.contains('cbi-section-node')) {
						next.insertBefore(rem, next.firstChild);
					}
				});
			}
			fixCards();
			new MutationObserver(fixCards).observe(node, { childList: true, subtree: true });

			node.addEventListener('click', function(e) {
				if (e.target && e.target.closest('#cbi-pol-led-rule .cbi-section-create')) {
					if (node.querySelectorAll('#cbi-pol-led-rule .cbi-section-node').length >= 5) {
						e.preventDefault();
						e.stopPropagation();
						e.stopImmediatePropagation();
						alert(t('maxAlert'));
						return false;
					}
				}
			}, true);

			node.insertBefore(homeWrap, node.firstChild);
			node.insertBefore(navBar, homeWrap);
			node.insertBefore(headerCard, navBar);
			setTab(ACTIVE_TAB);
			return node;
		});
	}
});
EOF

# 9. Preserve files across OpenWrt sysupgrade (when "Keep settings" is checked)
for f in /usr/bin/pol-led.sh /usr/bin/pol-led-speedtest.sh /usr/bin/pol-led-preview.sh /etc/init.d/pol-led /etc/config/pol-led /usr/share/luci/menu.d/luci-app-pol-led.json /usr/share/rpcd/acl.d/luci-app-pol-led.json /www/luci-static/resources/view/pol-led/settings.js; do
    grep -qxF "$f" /etc/sysupgrade.conf 2>/dev/null || echo "$f" >> /etc/sysupgrade.conf
done

# 10. Clear LuCI cache, reload rpcd, enable and restart pol-led
rm -rf /tmp/luci-indexcache* /tmp/luci-modulecache 2>/dev/null || true
/etc/init.d/rpcd reload 2>/dev/null || true
/etc/init.d/pol-led enable
/etc/init.d/pol-led restart

echo "LED Ping (OpenWrt) v1.0 installed! Refresh LuCI -> Services -> LED Ping."
