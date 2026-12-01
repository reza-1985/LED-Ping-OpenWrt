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

var I18N = {
	fa: {
		pageTitle: 'چراغ وضعیت وی‌پی‌ان (LED Ping)',
		pageDesc: 'کنترل خودکار رنگ ال‌ای‌دی روتر بر اساس پینگ واقعی پُل، پس‌وال، زیرگذر و سایر وی‌پی‌ان‌ها.',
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
		speedHint: 'برای سنجش سرعت واقعی تونل روی دکمه بزنید.',
		speedBtn: 'تست سرعت',
		speedRunning: 'در حال تست...',
		speedWait: 'در حال اندازه‌گیری پینگ، دانلود و آپلود...',
		speedErr: 'خطا در اجرای تست سرعت.',
		ping: 'پینگ',
		download: 'دانلود',
		upload: 'آپلود',
		previewBtn: 'تست روی روتر',
		previewDone: 'چراغ به مدت ۴ ثانیه تست شد',
		checking: 'در حال بررسی وضعیت...',
		connecting: 'اتصال به سرویس پایش چراغ',
		vpnOff: 'وی‌پی‌ان خاموش است',
		idleSub: 'حالت پیش‌فرض روتر',
		disabled: 'سرویس غیرفعال است',
		disabledSub: 'کنترل خودکار چراغ متوقف شده',
		activeColor: 'رنگ فعال:',
		blinkingSub: 'هشدار وضعیت — چشمک‌زن فعال',
		connectedSub: 'اتصال برقرار است',
		timeoutTitle: 'قطعی یا تأخیر بسیار بالا',
		timeoutSub: 'پاسخی از تونل دریافت نشد',
		historyLabel: '۱۰ تست آخر:',
		langSwitch: 'English'
	},
	en: {
		pageTitle: 'LED Ping (OpenWrt)',
		pageDesc: 'Automatic RGB LED status indicator driven by real VPN tunnel ping (Pol, Passwall, Zirgozar & more).',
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
		rulesDesc: 'Choose a color and millisecond ceiling for each rule. You can add up to 5 custom rules.',
		addBtn: '+ Add Color Rule',
		colorLabel: 'LED Color',
		maxMsLabel: 'Max Ping (ms)',
		maxAlert: 'You can add a maximum of 5 color rules.',
		speedHint: 'Click to measure real VPN tunnel speed.',
		speedBtn: 'Speed Test',
		speedRunning: 'Testing...',
		speedWait: 'Measuring ping, download and upload...',
		speedErr: 'Speed test failed.',
		ping: 'Ping',
		download: 'Down',
		upload: 'Up',
		previewBtn: 'Preview LED',
		previewDone: 'LED previewed for 4s',
		checking: 'Checking status...',
		connecting: 'Connecting to LED monitor',
		vpnOff: 'VPN is Off',
		idleSub: 'Default router idle color',
		disabled: 'Service Disabled',
		disabledSub: 'Automatic LED control is paused',
		activeColor: 'Active Color:',
		blinkingSub: 'Alert — Blinking active',
		connectedSub: 'VPN tunnel active',
		timeoutTitle: 'Disconnected or Timeout',
		timeoutSub: 'No response from VPN tunnel',
		historyLabel: 'Last 10:',
		langSwitch: 'فارسی'
	}
};

function t(k) { return (I18N[LANG] && I18N[LANG][k]) || k; }

var COLOR_META = {
	green:        { hex: '#16a34a', fa: 'سبز',          en: 'Green',         blink: false },
	cyan:         { hex: '#06b6d4', fa: 'فیروزه‌ای',    en: 'Cyan',          blink: false },
	blue:         { hex: '#2563eb', fa: 'آبی',          en: 'Blue',          blink: false },
	purple:       { hex: '#9333ea', fa: 'بنفش',         en: 'Purple',        blink: false },
	yellow:       { hex: '#eab308', fa: 'زرد',          en: 'Yellow',        blink: false },
	orange:       { hex: '#f97316', fa: 'نارنجی',       en: 'Orange',        blink: false },
	red:          { hex: '#dc2626', fa: 'قرمز',         en: 'Red',           blink: false },
	white:        { hex: '#cbd5e1', fa: 'سفید',         en: 'White',         blink: false },
	blink_red:    { hex: '#ef4444', fa: 'قرمز چشمک‌زن', en: 'Blinking Red',  blink: true  },
	blink_yellow: { hex: '#eab308', fa: 'زرد چشمک‌زن',  en: 'Blinking Yellow', blink: true },
	blink_green:  { hex: '#22c55e', fa: 'سبز چشمک‌زن',  en: 'Blinking Green', blink: true },
	blink_blue:   { hex: '#3b82f6', fa: 'آبی چشمک‌زن',  en: 'Blinking Blue', blink: true  },
	off:          { hex: '#475569', fa: 'خاموش',        en: 'Off',           blink: false }
};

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
		'@keyframes vpnLedBlink { 0%, 100% { opacity: 1; transform: scale(1); } 50% { opacity: 0.1; transform: scale(0.82); } }',
		'@keyframes vpnLedPulse { 0%, 100% { box-shadow: 0 0 0 0 var(--led-glow), 0 0 14px var(--led-hex); } 50% { box-shadow: 0 0 0 8px transparent, 0 0 22px var(--led-hex); } }',
		'.vpn-led-wrap { max-width: 840px; margin: 0 auto; }',
		'.vpn-led-topbar { display: flex; align-items: center; justify-content: flex-end; gap: 8px; margin-bottom: 10px; }',
		'.vpn-led-langbtn { padding: 4px 12px; border-radius: 999px; font-size: 12px; font-weight: 600; cursor: pointer; border: 1px solid rgba(127,127,127,0.3); background: rgba(127,127,127,0.08); color: inherit; }',
		'.vpn-led-hero { display: flex; flex-direction: column; gap: 10px; padding: 14px 16px; margin-bottom: 12px; border-radius: 14px; border: 1px solid var(--led-border); background: linear-gradient(135deg, var(--led-tint), rgba(127,127,127,0.04)); }',
		'.vpn-led-hero-top { display: flex; flex-wrap: wrap; align-items: center; justify-content: space-between; gap: 10px; }',
		'.vpn-led-hero-main { display: flex; align-items: center; gap: 12px; }',
		'.vpn-led-orb { width: 18px; height: 18px; border-radius: 50%; flex-shrink: 0; background: var(--led-hex); box-shadow: 0 0 12px var(--led-hex); }',
		'.vpn-led-orb.is-blinking { animation: vpnLedBlink 0.85s ease-in-out infinite; }',
		'.vpn-led-orb.is-solid { animation: vpnLedPulse 2.6s ease-in-out infinite; }',
		'.vpn-led-title { font-weight: 700; font-size: 14px; }',
		'.vpn-led-sub { font-size: 12px; opacity: 0.78; margin-top: 2px; }',
		'.vpn-led-badges { display: flex; align-items: center; gap: 6px; }',
		'.vpn-led-pill { padding: 4px 10px; border-radius: 999px; font-size: 12px; font-weight: 700; background: var(--led-tint); border: 1px solid var(--led-border); color: var(--led-hex); direction: ltr; }',
		'.vpn-led-vpn { padding: 4px 10px; border-radius: 999px; font-size: 11.5px; font-weight: 600; background: rgba(127,127,127,0.12); }',
		'.vpn-led-spark-row { display: flex; align-items: flex-end; gap: 8px; padding-top: 6px; border-top: 1px dashed rgba(127,127,127,0.2); }',
		'.vpn-led-spark-lbl { font-size: 11px; opacity: 0.7; white-space: nowrap; }',
		'.vpn-led-spark { display: flex; align-items: flex-end; gap: 4px; height: 26px; flex: 1; direction: ltr; }',
		'.vpn-led-bar { flex: 1; max-width: 18px; border-radius: 3px 3px 1px 1px; min-height: 4px; transition: height 0.25s; }',
		'.vpn-led-tools { display: flex; flex-wrap: wrap; align-items: center; justify-content: space-between; gap: 10px; padding: 12px 16px; margin-bottom: 14px; border-radius: 14px; border: 1px solid rgba(127,127,127,0.22); background: rgba(127,127,127,0.05); }',
		'.vpn-led-metrics { display: flex; flex-wrap: wrap; gap: 8px; flex: 1; align-items: center; }',
		'.vpn-led-metric { display: inline-flex; align-items: center; gap: 6px; padding: 5px 10px; border-radius: 10px; background: rgba(127,127,127,0.08); font-size: 12.5px; font-weight: 600; }',
		'.vpn-led-btn { padding: 7px 14px !important; border-radius: 10px !important; font-weight: 600 !important; border: none !important; color: #fff !important; background: linear-gradient(135deg, #2563eb, #4f46e5) !important; box-shadow: 0 2px 8px rgba(37,99,235,0.25); cursor: pointer; }',
		'.vpn-led-btn:disabled { opacity: 0.6; cursor: wait; }',
		'.vpn-led-btn-sec { padding: 6px 12px !important; border-radius: 10px !important; font-weight: 600 !important; border: 1px solid rgba(127,127,127,0.3) !important; background: rgba(127,127,127,0.1) !important; cursor: pointer; }',
		'.vpn-led-prev-sel { padding: 5px 10px; border-radius: 8px; border: 1px solid rgba(127,127,127,0.3); background: transparent; color: inherit; font-size: 12.5px; }',
		'#cbi-pol-led-main, #cbi-pol-led-rule { border-radius: 14px; padding: 14px; margin-bottom: 14px; border: 1px solid rgba(127,127,127,0.18); background: rgba(127,127,127,0.03); }',
		'#cbi-pol-led-rule .cbi-section-node { position: relative; border: 1px solid rgba(127,127,127,0.24); border-radius: 12px; padding: 14px 14px 6px; margin-bottom: 10px; background: rgba(127,127,127,0.04); }',
		'#cbi-pol-led-rule .cbi-section-remove { position: absolute; top: 10px; inset-inline-end: 10px; margin: 0; padding: 0; z-index: 5; }',
		'#cbi-pol-led-rule .cbi-section-remove .cbi-button { padding: 3px 10px; font-size: 12px; border-radius: 8px; color: #dc2626; border: 1px solid rgba(220,38,38,0.4); background: rgba(220,38,38,0.08); }',
		'@media (min-width: 640px) { #cbi-pol-led-rule .cbi-section-node { display: grid; grid-template-columns: 1fr 1fr; gap: 12px; padding-inline-end: 84px; } #cbi-pol-led-rule .cbi-value { margin-bottom: 0; } }'
	].join('\n')));
}

function renderStatus(raw) {
	var parts = (raw || '').trim().split(/\s+/);
	var state = parts[0] || 'unknown';
	var ms = parseInt(parts[1], 10);
	var colKey = parts[2] || 'blue';
	var vpnName = parts[3] || 'None';
	var histStr = parts[4] || '-';
	var col = COLOR_META[colKey] || { hex: '#64748b', fa: 'نامشخص', en: 'Unknown', blink: false };

	var title = t('checking');
	var sub = t('connecting');
	var pill = '---';

	if (state === 'off_vpn') {
		title = colorName(colKey) + ' — ' + t('vpnOff');
		sub = t('idleSub');
		pill = 'OFF';
	} else if (state === 'disabled') {
		title = colorName(colKey) + ' — ' + t('disabled');
		sub = t('disabledSub');
		pill = 'OFF';
	} else if (state.indexOf('on_') === 0) {
		if (!isNaN(ms) && ms > 0 && ms < 9999) {
			title = t('activeColor') + ' ' + colorName(colKey);
			sub = col.blink ? t('blinkingSub') : t('connectedSub');
			pill = ms + ' ms';
		} else {
			title = colorName(colKey) + ' — ' + t('timeoutTitle');
			sub = t('timeoutSub');
			pill = 'TIMEOUT';
		}
	}

	var orbCls = 'vpn-led-orb ' + (col.blink ? 'is-blinking' : (colKey === 'off' ? '' : 'is-solid'));
	var badges = [];
	if (vpnName && vpnName !== 'None') {
		badges.push(E('span', { 'class': 'vpn-led-vpn' }, vpnName));
	}
	badges.push(E('span', { 'class': 'vpn-led-pill' }, pill));

	var children = [
		E('div', { 'class': 'vpn-led-hero-top' }, [
			E('div', { 'class': 'vpn-led-hero-main' }, [
				E('span', { 'class': orbCls }),
				E('div', {}, [
					E('div', { 'class': 'vpn-led-title' }, title),
					E('div', { 'class': 'vpn-led-sub' }, sub)
				])
			]),
			E('div', { 'class': 'vpn-led-badges' }, badges)
		])
	];

	if (histStr && histStr !== '-') {
		var vals = histStr.split(',').map(function(v) { return parseInt(v, 10) || 0; });
		var bars = vals.map(function(v) {
			var capped = v >= 9999 ? 1000 : Math.min(Math.max(v, 40), 1000);
			var pct = Math.max(15, Math.round((capped / 1000) * 100));
			var barColor = v >= 9999 ? '#ef4444' : (v < 200 ? '#16a34a' : (v < 500 ? '#9333ea' : '#dc2626'));
			return E('div', {
				'class': 'vpn-led-bar',
				'title': v >= 9999 ? 'Timeout' : (v + ' ms'),
				'style': 'height:' + pct + '%;background:' + barColor + ';'
			});
		});
		children.push(E('div', { 'class': 'vpn-led-spark-row' }, [
			E('span', { 'class': 'vpn-led-spark-lbl' }, t('historyLabel')),
			E('div', { 'class': 'vpn-led-spark' }, bars)
		]));
	}

	return E('div', {
		'id': 'pol-led-status-box',
		'class': 'vpn-led-hero',
		'style': '--led-hex:' + col.hex + ';--led-glow:' + col.hex + '55;--led-border:' + col.hex + '44;--led-tint:' + col.hex + '14;'
	}, children);
}

function buildToolsBox() {
	var resultEl = E('div', { 'id': 'pol-led-speed-result', 'class': 'vpn-led-metrics' },
		E('span', { 'style': 'font-size:12.5px;opacity:0.8;' }, t('speedHint'))
	);

	var speedBtn = E('button', {
		'type': 'button',
		'class': 'cbi-button vpn-led-btn',
		'click': function() {
			speedBtn.disabled = true;
			speedBtn.textContent = t('speedRunning');
			resultEl.innerHTML = '';
			resultEl.appendChild(E('span', { 'style': 'font-size:12.5px;opacity:0.85;' }, t('speedWait')));

			fs.exec('/usr/bin/pol-led-speedtest.sh').then(function(res) {
				speedBtn.disabled = false;
				speedBtn.textContent = t('speedBtn');
				if (!res || res.code !== 0 || !res.stdout) {
					resultEl.textContent = t('speedErr');
					return;
				}
				try {
					var data = JSON.parse(res.stdout);
					if (data.error) { resultEl.textContent = data.error; return; }
					resultEl.innerHTML = '';
					resultEl.appendChild(E('span', { 'class': 'vpn-led-metric' }, t('ping') + ': ' + data.ping + ' ms'));
					resultEl.appendChild(E('span', { 'class': 'vpn-led-metric', 'style': 'color:#16a34a;' }, t('download') + ': ' + data.download + ' Mbps'));
					resultEl.appendChild(E('span', { 'class': 'vpn-led-metric', 'style': 'color:#2563eb;' }, t('upload') + ': ' + data.upload + ' Mbps'));
				} catch (e) {
					resultEl.textContent = t('speedErr');
				}
			}).catch(function() {
				speedBtn.disabled = false;
				speedBtn.textContent = t('speedBtn');
				resultEl.textContent = t('speedErr');
			});
		}
	}, t('speedBtn'));

	var prevSelect = E('select', { 'class': 'vpn-led-prev-sel' },
		Object.keys(COLOR_META).map(function(k) { return E('option', { 'value': k }, colorName(k)); })
	);

	var prevBtn = E('button', {
		'type': 'button',
		'class': 'cbi-button vpn-led-btn-sec',
		'click': function() {
			var chosen = prevSelect.value;
			prevBtn.disabled = true;
			fs.exec('/usr/bin/pol-led-preview.sh', [chosen]).then(function() {
				prevBtn.textContent = t('previewDone');
				setTimeout(function() {
					prevBtn.disabled = false;
					prevBtn.textContent = t('previewBtn');
				}, 2500);
			}).catch(function() {
				prevBtn.disabled = false;
			});
		}
	}, t('previewBtn'));

	return E('div', { 'class': 'vpn-led-tools' }, [
		resultEl,
		E('div', { 'style': 'display:flex;flex-wrap:wrap;align-items:center;gap:8px;' }, [
			prevSelect, prevBtn, speedBtn
		])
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
			node.classList.add('vpn-led-wrap');

			var topBar = E('div', { 'class': 'vpn-led-topbar' }, [
				E('button', {
					'type': 'button',
					'class': 'vpn-led-langbtn',
					'click': function() {
						if (window.localStorage) {
							localStorage.setItem('ledping_lang', LANG === 'fa' ? 'en' : 'fa');
						}
						window.location.reload();
					}
				}, t('langSwitch'))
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

			var box = renderStatus(statusRaw);
			var toolsBox = buildToolsBox();
			node.insertBefore(topBar, node.firstChild);
			if (topBar.nextSibling && topBar.nextSibling.nextSibling) {
				node.insertBefore(toolsBox, topBar.nextSibling.nextSibling);
				node.insertBefore(box, toolsBox);
			} else {
				node.appendChild(box);
				node.appendChild(toolsBox);
			}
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
