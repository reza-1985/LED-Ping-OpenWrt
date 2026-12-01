#!/bin/sh
# LED Ping (OpenWrt) v1.2 — Lightweight Real-Ping RGB LED Controller & Modern LuCI UI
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
          /usr/bin/pol-led-update.sh \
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

# 3b. Create one-click GitHub updater helper (checks VERSION & installs update safely)
cat << 'EOF' > /usr/bin/pol-led-update.sh
#!/bin/sh
CURRENT="1.2"
REPO_RAW="https://raw.githubusercontent.com/reza-1985/LED-Ping-OpenWrt/main"
TS=$(date +%s 2>/dev/null || echo 1)

port_listening() {
    hex=$(printf '%04X' "$1")
    grep -q ":${hex} .* 0A " /proc/net/tcp /proc/net/tcp6 2>/dev/null
}

PROXY_URL=""
if port_listening 24801; then
    PROXY_URL="http://127.0.0.1:24801"
else
    for cfg in passwall passwall2; do
        p=$(uci -q get "${cfg}.@global[0].http_port" 2>/dev/null || true)
        if [ -n "$p" ] && [ "$p" -gt 0 ] 2>/dev/null && port_listening "$p"; then
            PROXY_URL="http://127.0.0.1:${p}"
            break
        fi
    done
fi

fetch_url() {
    url="$1"
    out="$2"
    if command -v curl >/dev/null 2>&1; then
        if [ -n "$PROXY_URL" ]; then
            curl -fsSL --max-time 12 -x "$PROXY_URL" "$url" -o "$out" 2>/dev/null && return 0
        fi
        curl -fsSL --max-time 12 "$url" -o "$out" 2>/dev/null && return 0
    fi
    if [ -n "$PROXY_URL" ]; then
        http_proxy="$PROXY_URL" https_proxy="$PROXY_URL" wget -q -T 12 -O "$out" "$url" 2>/dev/null && return 0
    fi
    wget -q -T 12 -O "$out" "$url" 2>/dev/null
}

case "${1:-check}" in
    check)
        tmpv="/tmp/ledping.ver"
        if ! fetch_url "${REPO_RAW}/VERSION?t=${TS}" "$tmpv"; then
            printf '{"current":"%s","error":"network"}\n' "$CURRENT"
            exit 0
        fi
        LATEST=$(tr -d ' \r\n\t' < "$tmpv" | head -c 16)
        rm -f "$tmpv"
        if [ -z "$LATEST" ]; then
            printf '{"current":"%s","error":"empty"}\n' "$CURRENT"
            exit 0
        fi
        if [ "$LATEST" != "$CURRENT" ]; then
            printf '{"current":"%s","latest":"%s","has_update":true}\n' "$CURRENT" "$LATEST"
        else
            printf '{"current":"%s","latest":"%s","has_update":false}\n' "$CURRENT" "$LATEST"
        fi
        ;;
    apply)
        tmps="/tmp/ledping-update.sh"
        if ! fetch_url "${REPO_RAW}/install.sh?t=${TS}" "$tmps"; then
            echo '{"ok":false,"error":"download"}'
            exit 0
        fi
        if ! head -n 1 "$tmps" | grep -q '^#!/bin/sh' || ! sh -n "$tmps" 2>/dev/null; then
            rm -f "$tmps"
            echo '{"ok":false,"error":"invalid"}'
            exit 0
        fi
        if sh "$tmps" >/dev/null 2>&1; then
            rm -f "$tmps"
            echo '{"ok":true}'
        else
            rm -f "$tmps"
            echo '{"ok":false,"error":"install"}'
        fi
        ;;
esac
EOF
chmod +x /usr/bin/pol-led-update.sh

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
				"/usr/bin/pol-led-preview.sh": [ "exec" ],
				"/usr/bin/pol-led-update.sh": [ "exec" ]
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

var I18N = {
	fa: {
		pageTitle: 'چراغ وضعیت وی‌پی‌ان',
		pageDesc: 'پایش زنده پینگ تونل و کنترل هوشمند رنگ چراغ روتر',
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
		rulesDesc: 'برای هر سطر رنگ و سقف پینگ (میلی‌ثانیه) را مشخص کنید. می‌توانید تا ۵ بازه دلخواه بسازید.',
		addBtn: '+ افزودن رنگ و سقف جدید',
		colorLabel: 'رنگ چراغ',
		maxMsLabel: 'سقف پینگ (میلی‌ثانیه)',
		maxAlert: 'حداکثر ۵ سطر رنگ می‌توانید اضافه کنید.',
		speedTitle: 'تست سرعت تونل',
		speedHint: 'آماده اندازه‌گیری پینگ، دانلود و آپلود واقعی',
		speedBtn: 'شروع تست',
		speedRunning: 'در حال تست...',
		speedWait: 'در حال سنجش سرعت از داخل تونل...',
		speedErr: 'خطا در اجرای تست سرعت.',
		ping: 'پینگ',
		download: 'دانلود',
		upload: 'آپلود',
		previewTitle: 'تست فوری رنگ روی روتر',
		previewHint: 'روی هر رنگ بزنید تا ۴ ثانیه روی روتر روشن شود',
		previewDone: 'در حال نمایش روی روتر (۴ ثانیه)...',
		checking: 'در حال بررسی...',
		connecting: 'اتصال به سرویس پایش چراغ',
		vpnOff: 'وی‌پی‌ان خاموش است',
		idleSub: 'حالت پیش‌فرض روتر',
		disabled: 'سرویس غیرفعال است',
		disabledSub: 'کنترل خودکار چراغ متوقف شده',
		activeColor: 'رنگ فعال:',
		blinkingSub: 'هشدار وضعیت — چشمک‌زن فعال',
		connectedSub: 'اتصال تونل برقرار است',
		timeoutTitle: 'قطعی یا تأخیر بالا',
		timeoutSub: 'پاسخی از تونل دریافت نشد',
		historyLabel: 'نمودار ۱۰ تست آخر پینگ',
		langSwitch: 'EN',
		updCheck: 'بررسی آپدیت',
		updChecking: 'در حال بررسی...',
		updLatest: 'به‌روز است ✓',
		updAvail: 'آپدیت به v',
		updInstalling: 'در حال نصب...',
		updDone: 'آپدیت شد! بارگذاری مجدد...',
		updErr: 'خطا در اتصال'
	},
	en: {
		pageTitle: 'LED Ping',
		pageDesc: 'Live VPN tunnel ping monitor & smart RGB LED controller',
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
		rulesDesc: 'Choose a color and millisecond ceiling for each rule (up to 5 rules).',
		addBtn: '+ Add Color Rule',
		colorLabel: 'LED Color',
		maxMsLabel: 'Max Ping (ms)',
		maxAlert: 'You can add a maximum of 5 color rules.',
		speedTitle: 'VPN Speed Test',
		speedHint: 'Ready to measure real tunnel ping, download & upload',
		speedBtn: 'Run Test',
		speedRunning: 'Testing...',
		speedWait: 'Measuring speed through VPN tunnel...',
		speedErr: 'Speed test failed.',
		ping: 'Ping',
		download: 'Down',
		upload: 'Up',
		previewTitle: 'Instant Router LED Preview',
		previewHint: 'Tap any swatch to light up the router for 4 seconds',
		previewDone: 'Previewing on router (4s)...',
		checking: 'Checking...',
		connecting: 'Connecting to LED monitor',
		vpnOff: 'VPN is Off',
		idleSub: 'Default router idle color',
		disabled: 'Service Disabled',
		disabledSub: 'Automatic LED control is paused',
		activeColor: 'Active:',
		blinkingSub: 'Alert — Blinking active',
		connectedSub: 'VPN tunnel active',
		timeoutTitle: 'Disconnected / Timeout',
		timeoutSub: 'No response from VPN tunnel',
		historyLabel: 'Last 10 Ping Checks',
		langSwitch: 'فا',
		updCheck: 'Update',
		updChecking: 'Checking...',
		updLatest: 'Up to date ✓',
		updAvail: 'Update v',
		updInstalling: 'Updating...',
		updDone: 'Updated! Reloading...',
		updErr: 'Check failed'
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
	off:          { hex: '#475569', fa: 'خاموش',        en: 'Off',             blink: false }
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

function injectTheme() {
	if (document.getElementById('vpn-led-theme')) return;
	document.head.appendChild(E('style', { 'id': 'vpn-led-theme' }, [
		'@keyframes lpBlink { 0%, 100% { opacity: 1; filter: drop-shadow(0 0 8px var(--led-hex)); } 50% { opacity: 0.14; filter: drop-shadow(0 0 1px var(--led-hex)); } }',
		'@keyframes lpGlow { 0%, 100% { opacity: 0.92; filter: drop-shadow(0 0 6px var(--led-hex)); } 50% { opacity: 1; filter: drop-shadow(0 0 14px var(--led-hex)); } }',
		'.lp-wrap { max-width: 820px; margin: 0 auto; }',
		'.lp-wrap > h2, .lp-wrap > .cbi-map-descr { display: none !important; }',
		'.lp-hero { position: relative; overflow: hidden; border-radius: 20px; padding: 18px 18px 16px; margin-bottom: 14px; color: #f8fafc; background: radial-gradient(circle at 20% 20%, var(--led-ambient), transparent 58%), linear-gradient(145deg, #0f172a 0%, #1e293b 100%); box-shadow: 0 12px 28px rgba(15,23,42,0.22); border: 1px solid rgba(255,255,255,0.08); }',
		'.lp-hero-head { display: flex; flex-wrap: wrap; align-items: center; justify-content: space-between; gap: 8px; margin-bottom: 14px; }',
		'.lp-brand { display: flex; align-items: center; gap: 8px; font-weight: 800; font-size: 15px; letter-spacing: -0.2px; white-space: nowrap; }',
		'.lp-brand-tag { font-size: 11px; font-weight: 700; padding: 2px 8px; border-radius: 999px; background: rgba(255,255,255,0.1); color: #cbd5e1; }',
		'.lp-upd-btn { font-size: 11px; font-weight: 700; padding: 3px 9px; border-radius: 999px; cursor: pointer; border: 1px solid rgba(255,255,255,0.18); background: rgba(255,255,255,0.08); color: #e2e8f0; white-space: nowrap; flex-shrink: 0; }',
		'.lp-upd-btn.has-upd { border-color: #22c55e; background: rgba(34,197,94,0.22); color: #4ade80; }',
		'.lp-head-right { display: flex; align-items: center; gap: 6px; flex-shrink: 0; }',
		'.lp-vpn-chip { display: inline-flex; align-items: center; gap: 5px; padding: 3px 9px; border-radius: 999px; font-size: 11.5px; font-weight: 700; background: rgba(255,255,255,0.1); border: 1px solid rgba(255,255,255,0.14); color: #e2e8f0; white-space: nowrap; flex-shrink: 0; }',
		'.lp-vpn-dot { width: 7px; height: 7px; border-radius: 50%; background: var(--led-hex); box-shadow: 0 0 8px var(--led-hex); }',
		'.lp-lang { padding: 3px 9px; border-radius: 999px; font-size: 11.5px; font-weight: 700; cursor: pointer; border: 1px solid rgba(255,255,255,0.18); background: rgba(255,255,255,0.08); color: #f8fafc; white-space: nowrap; flex-shrink: 0; }',
		'.lp-hero-body { display: flex; align-items: center; justify-content: space-between; gap: 16px; margin-bottom: 14px; }',
		'.lp-puck-box { flex-shrink: 0; width: 76px; height: 76px; display: flex; align-items: center; justify-content: center; border-radius: 18px; background: rgba(255,255,255,0.05); border: 1px solid rgba(255,255,255,0.08); }',
		'.lp-ring-solid { animation: lpGlow 2.4s ease-in-out infinite; }',
		'.lp-ring-blink { animation: lpBlink 0.8s ease-in-out infinite; }',
		'.lp-stat-col { flex: 1; min-width: 0; }',
		'.lp-ping-big { font-size: 28px; font-weight: 800; line-height: 1.1; color: #ffffff; direction: ltr; display: inline-block; }',
		'.lp-ping-unit { font-size: 13px; font-weight: 600; color: #94a3b8; margin-left: 4px; }',
		'.lp-status-txt { font-size: 13px; font-weight: 700; color: var(--led-hex); margin-top: 4px; }',
		'.lp-status-sub { font-size: 11.5px; color: #94a3b8; margin-top: 2px; }',
		'.lp-spark-wrap { background: rgba(255,255,255,0.04); border: 1px solid rgba(255,255,255,0.07); border-radius: 12px; padding: 8px 12px; }',
		'.lp-spark-top { display: flex; justify-content: space-between; font-size: 11px; color: #94a3b8; margin-bottom: 6px; }',
		'.lp-spark { display: flex; align-items: flex-end; gap: 6px; height: 34px; direction: ltr; }',
		'.lp-bar { flex: 1; max-width: 24px; border-radius: 5px 5px 2px 2px; min-height: 5px; transition: height 0.25s; opacity: 0.92; }',
		'.lp-wrap { --led-hex: #22c55e; --led-ambient: #22c55e44; }',
		'.lp-card { position: relative; overflow: hidden; border-radius: 20px; padding: 16px 18px; margin-bottom: 14px; color: #f8fafc; background: radial-gradient(circle at 20% 20%, var(--led-ambient), transparent 58%), linear-gradient(145deg, #0f172a 0%, #1e293b 100%); box-shadow: 0 12px 28px rgba(15,23,42,0.22); border: 1px solid rgba(255,255,255,0.08); }',
		'.lp-card-head { display: flex; align-items: center; justify-content: space-between; gap: 10px; margin-bottom: 10px; }',
		'.lp-card-title { font-weight: 700; font-size: 13.5px; }',
		'.lp-card-hint { font-size: 11.5px; opacity: 0.68; }',
		'.lp-metrics { display: grid; grid-template-columns: repeat(3, 1fr); gap: 8px; }',
		'.lp-mbox { border-radius: 12px; padding: 8px 10px; background: rgba(255,255,255,0.05); border: 1px solid rgba(255,255,255,0.08); text-align: center; }',
		'.lp-mlbl { font-size: 11px; opacity: 0.7; }',
		'.lp-mval { font-size: 14px; font-weight: 800; margin-top: 2px; direction: ltr; }',
		'.lp-btn-grad { padding: 7px 16px !important; border-radius: 11px !important; font-weight: 700 !important; font-size: 12.5px !important; border: none !important; color: #fff !important; background: linear-gradient(135deg, #2563eb, #7c3aed) !important; box-shadow: 0 4px 12px rgba(79,70,229,0.28); cursor: pointer; }',
		'.lp-btn-grad:disabled { opacity: 0.6; cursor: wait; }',
		'.lp-swatches { display: flex; flex-wrap: wrap; gap: 8px; margin-top: 6px; }',
		'.lp-swatch { display: inline-flex; align-items: center; gap: 6px; padding: 5px 11px; border-radius: 999px; border: 1px solid rgba(255,255,255,0.12); background: rgba(255,255,255,0.06); cursor: pointer; font-size: 11.5px; font-weight: 600; color: #f8fafc; transition: transform 0.15s; }',
		'.lp-swatch:active { transform: scale(0.94); }',
		'.lp-sdot { width: 11px; height: 11px; border-radius: 50%; flex-shrink: 0; }',
		'#cbi-pol-led-main, #cbi-pol-led-rule { border-radius: 20px !important; padding: 16px 18px !important; margin-bottom: 14px !important; color: #f8fafc !important; background: radial-gradient(circle at 20% 20%, var(--led-ambient), transparent 58%), linear-gradient(145deg, #0f172a 0%, #1e293b 100%) !important; box-shadow: 0 12px 28px rgba(15,23,42,0.22) !important; border: 1px solid rgba(255,255,255,0.08) !important; }',
		'#cbi-pol-led-main h3, #cbi-pol-led-rule h3, .lp-wrap .cbi-value-title { color: #f8fafc !important; }',
		'.lp-wrap .cbi-section-descr { color: #94a3b8 !important; }',
		'.lp-wrap .cbi-section-node { background: transparent !important; border-color: rgba(255,255,255,0.08) !important; }',
		'.lp-wrap input[type="text"], .lp-wrap select, .lp-wrap .cbi-dropdown { background: rgba(15,23,42,0.72) !important; color: #f8fafc !important; border: 1px solid rgba(255,255,255,0.16) !important; border-radius: 10px !important; }',
		'.lp-wrap .cbi-checkbox { direction: ltr !important; display: inline-block; }',
		'.lp-wrap .cbi-section-create .cbi-button { color: #ffffff !important; border: none !important; background: linear-gradient(135deg, #2563eb, #7c3aed) !important; border-radius: 11px !important; padding: 7px 14px !important; font-weight: 700 !important; }',
		'#cbi-pol-led-rule .cbi-section-node { position: relative; border: 1px solid rgba(255,255,255,0.1) !important; border-radius: 14px; padding: 14px 14px 6px; margin-bottom: 10px; background: rgba(255,255,255,0.04) !important; }',
		'#cbi-pol-led-rule .cbi-section-remove { position: absolute; top: 10px; inset-inline-end: 10px; margin: 0; padding: 0; z-index: 5; }',
		'#cbi-pol-led-rule .cbi-section-remove .cbi-button { padding: 3px 10px; font-size: 12px; border-radius: 8px; color: #dc2626; border: 1px solid rgba(220,38,38,0.4); background: rgba(220,38,38,0.08); }',
		'@media (min-width: 640px) { #cbi-pol-led-rule .cbi-section-node { display: grid; grid-template-columns: 1fr 1fr; gap: 12px; padding-inline-end: 84px; } #cbi-pol-led-rule .cbi-value { margin-bottom: 0; } }'
	].join('\n')));
}

function buildRouterSvg(hex, isBlink, isOff) {
	var ringCls = isOff ? '' : (isBlink ? 'lp-ring-blink' : 'lp-ring-solid');
	var ringCol = isOff ? '#334155' : hex;
	var svg = '<svg width="56" height="56" viewBox="0 0 64 64" fill="none" xmlns="http://www.w3.org/2000/svg">' +
		'<ellipse cx="32" cy="18" rx="22" ry="7" fill="#e2e8f0"/>' +
		'<path d="M10 18v12c0 3.9 9.8 7 22 7s22-3.1 22-7V18c0 3.9-9.8 7-22 7s-22-3.1-22-7z" fill="#cbd5e1"/>' +
		'<path d="M10 33v13c0 3.9 9.8 7 22 7s22-3.1 22-7V33c0 3.9-9.8 7-22 7s-22-3.1-22-7z" fill="#94a3b8"/>' +
		'<path class="' + ringCls + '" d="M10 31.5c0 3.9 9.8 7 22 7s22-3.1 22-7" stroke="' + ringCol + '" stroke-width="3.6" stroke-linecap="round"/>' +
		'</svg>';
	var wrap = E('div', { 'class': 'lp-puck-box' });
	wrap.innerHTML = svg;
	return wrap;
}

function renderStatus(raw) {
	var parts = (raw || '').trim().split(/\s+/);
	var state = parts[0] || 'unknown';
	var ms = parseInt(parts[1], 10);
	var colKey = parts[2] || 'blue';
	var vpnName = parts[3] || 'None';
	var histStr = parts[4] || '-';
	var col = COLOR_META[colKey] || { hex: '#3b82f6', fa: 'آبی', en: 'Blue', blink: false };

	var bigVal = '---', bigUnit = '';
	var stTxt = t('checking'), stSub = t('connecting');

	if (state === 'off_vpn') {
		bigVal = 'OFF';
		stTxt = colorName(colKey) + ' — ' + t('vpnOff');
		stSub = t('idleSub');
	} else if (state === 'disabled') {
		bigVal = 'OFF';
		stTxt = colorName(colKey) + ' — ' + t('disabled');
		stSub = t('disabledSub');
	} else if (state.indexOf('on_') === 0) {
		if (!isNaN(ms) && ms > 0 && ms < 9999) {
			bigVal = String(ms);
			bigUnit = 'ms';
			stTxt = t('activeColor') + ' ' + colorName(colKey);
			stSub = col.blink ? t('blinkingSub') : t('connectedSub');
		} else {
			bigVal = 'ERR';
			stTxt = colorName(colKey) + ' — ' + t('timeoutTitle');
			stSub = t('timeoutSub');
		}
	}

	var headRight = [];
	if (vpnName && vpnName !== 'None') {
		headRight.push(E('span', { 'class': 'lp-vpn-chip' }, [
			E('span', { 'class': 'lp-vpn-dot' }),
			E('span', {}, vpnName)
		]));
	}
	headRight.push(E('button', {
		'type': 'button',
		'class': 'lp-lang',
		'click': function() {
			if (window.localStorage) {
				localStorage.setItem('ledping_lang', LANG === 'fa' ? 'en' : 'fa');
			}
			window.location.reload();
		}
	}, t('langSwitch')));

	var children = [
		E('div', { 'class': 'lp-hero-head' }, [
			E('div', { 'class': 'lp-brand' }, [
				E('span', {}, t('pageTitle')),
				(function() {
					var ub = E('button', {
						'type': 'button',
						'class': 'lp-upd-btn',
						'title': t('updCheck'),
						'click': function() {
							if (ub.dataset.ready === '1') {
								ub.disabled = true;
								ub.textContent = t('updInstalling');
								fs.exec('/usr/bin/pol-led-update.sh', ['apply']).then(function(r) {
									try {
										var d = JSON.parse((r && r.stdout) || '{}');
										if (d.ok) {
											ub.textContent = t('updDone');
											setTimeout(function() { window.location.reload(); }, 1200);
											return;
										}
									} catch (e) {}
									ub.disabled = false;
									ub.textContent = t('updErr');
								}).catch(function() { ub.disabled = false; ub.textContent = t('updErr'); });
								return;
							}
							ub.disabled = true;
							ub.textContent = t('updChecking');
							fs.exec('/usr/bin/pol-led-update.sh', ['check']).then(function(r) {
								ub.disabled = false;
								try {
									var d = JSON.parse((r && r.stdout) || '{}');
									if (d.has_update && d.latest) {
										ub.dataset.ready = '1';
										ub.classList.add('has-upd');
										ub.textContent = t('updAvail') + d.latest + ' ⬇';
									} else if (d.latest) {
										ub.textContent = t('updLatest');
										setTimeout(function() { ub.textContent = 'v1.2 ↻'; }, 3000);
									} else {
										ub.textContent = t('updErr');
										setTimeout(function() { ub.textContent = 'v1.2 ↻'; }, 3000);
									}
								} catch (e) {
									ub.textContent = t('updErr');
									setTimeout(function() { ub.textContent = 'v1.2 ↻'; }, 3000);
								}
							}).catch(function() { ub.disabled = false; ub.textContent = t('updErr'); });
						}
					}, 'v1.2 ↻');
					return ub;
				})()
			]),
			E('div', { 'class': 'lp-head-right' }, headRight)
		]),
		E('div', { 'class': 'lp-hero-body' }, [
			E('div', { 'class': 'lp-stat-col' }, [
				E('div', {}, [
					E('span', { 'class': 'lp-ping-big' }, bigVal),
					bigUnit ? E('span', { 'class': 'lp-ping-unit' }, bigUnit) : ''
				]),
				E('div', { 'class': 'lp-status-txt' }, stTxt),
				E('div', { 'class': 'lp-status-sub' }, stSub)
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

	var wrapEl = document.querySelector('.lp-wrap');
	if (wrapEl) {
		wrapEl.style.setProperty('--led-hex', col.hex);
		wrapEl.style.setProperty('--led-ambient', col.hex + '44');
	}
	return E('div', {
		'id': 'pol-led-status-box',
		'class': 'lp-hero',
		'style': '--led-hex:' + col.hex + ';--led-ambient:' + col.hex + '44;'
	}, children);
}

function buildSpeedCard() {
	var pVal = E('div', { 'class': 'lp-mval' }, '—');
	var dVal = E('div', { 'class': 'lp-mval', 'style': 'color:#16a34a;' }, '—');
	var uVal = E('div', { 'class': 'lp-mval', 'style': 'color:#2563eb;' }, '—');
	var hintEl = E('div', { 'class': 'lp-card-hint' }, t('speedHint'));

	var btn = E('button', {
		'type': 'button',
		'class': 'cbi-button lp-btn-grad',
		'click': function() {
			btn.disabled = true;
			btn.textContent = t('speedRunning');
			hintEl.textContent = t('speedWait');
			fs.exec('/usr/bin/pol-led-speedtest.sh').then(function(res) {
				btn.disabled = false;
				btn.textContent = t('speedBtn');
				if (!res || res.code !== 0 || !res.stdout) {
					hintEl.textContent = t('speedErr');
					return;
				}
				try {
					var data = JSON.parse(res.stdout);
					if (data.error) { hintEl.textContent = data.error; return; }
					pVal.textContent = data.ping + ' ms';
					dVal.textContent = data.download + ' Mbps';
					uVal.textContent = data.upload + ' Mbps';
					hintEl.textContent = t('speedHint');
				} catch (e) {
					hintEl.textContent = t('speedErr');
				}
			}).catch(function() {
				btn.disabled = false;
				btn.textContent = t('speedBtn');
				hintEl.textContent = t('speedErr');
			});
		}
	}, t('speedBtn'));

	return E('div', { 'class': 'lp-card' }, [
		E('div', { 'class': 'lp-card-head' }, [
			E('div', {}, [
				E('div', { 'class': 'lp-card-title' }, t('speedTitle')),
				hintEl
			]),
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
	var hintEl = E('div', { 'class': 'lp-card-hint' }, t('previewHint'));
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
			E('span', {
				'class': 'lp-sdot',
				'style': 'background:' + c.hex + ';box-shadow:0 0 6px ' + c.hex + ';'
			}),
			E('span', {}, colorName(k))
		]);
	});

	return E('div', { 'class': 'lp-card' }, [
		E('div', { 'class': 'lp-card-title' }, t('previewTitle')),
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
					oldBox.parentNode.replaceChild(renderStatus(raw), oldBox);
				}
			});
		}, 5);

		return m.render().then(function(node) {
			var isRtl = (LANG === 'fa');
			node.setAttribute('dir', isRtl ? 'rtl' : 'ltr');
			node.style.textAlign = isRtl ? 'right' : 'left';
			node.classList.add('lp-wrap');
			var initColKey = ((statusRaw || '').trim().split(/\s+/)[2]) || 'blue';
			var initCol = COLOR_META[initColKey] || COLOR_META.blue;
			node.style.setProperty('--led-hex', initCol.hex);
			node.style.setProperty('--led-ambient', initCol.hex + '44');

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

			var hero = renderStatus(statusRaw);
			var speedCard = buildSpeedCard();
			var previewCard = buildPreviewCard();
			node.insertBefore(previewCard, node.firstChild);
			node.insertBefore(speedCard, previewCard);
			node.insertBefore(hero, speedCard);
			return node;
		});
	}
});
EOF

# 9. Preserve files across OpenWrt sysupgrade (when "Keep settings" is checked)
for f in /usr/bin/pol-led.sh /usr/bin/pol-led-speedtest.sh /usr/bin/pol-led-preview.sh /usr/bin/pol-led-update.sh /etc/init.d/pol-led /etc/config/pol-led /usr/share/luci/menu.d/luci-app-pol-led.json /usr/share/rpcd/acl.d/luci-app-pol-led.json /www/luci-static/resources/view/pol-led/settings.js; do
    grep -qxF "$f" /etc/sysupgrade.conf 2>/dev/null || echo "$f" >> /etc/sysupgrade.conf
done

# 10. Clear LuCI cache, reload rpcd, enable and restart pol-led
rm -rf /tmp/luci-indexcache* /tmp/luci-modulecache 2>/dev/null || true
/etc/init.d/rpcd reload 2>/dev/null || true
/etc/init.d/pol-led enable
/etc/init.d/pol-led restart

echo "LED Ping (OpenWrt) v1.2 installed! Refresh LuCI -> Services -> LED Ping."
