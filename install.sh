#!/bin/sh
# LED Ping (OpenWrt) v1.3 — Lightweight Real-Ping RGB LED Controller & Modern LuCI UI
# Target: OpenWrt 23.x / 24.x / 25.x (tested on Google WiFi Gale / AC-1304)
# Features:
#   - Auto-detects Pol, Passwall / Passwall2, Zirgozar, Xray, sing-box, WireGuard, OpenVPN
#   - Up to 5 custom ping-to-color rules with 13 solid & blinking colors
#   - Synchronized blinking LED orb & responsive mobile-first LuCI UI (Aurora/Bootstrap/Argon)
#   - Built-in Persian (RTL) / English (LTR) UI language switcher
#   - Live 10-check ping mini bar chart matching your custom color rules
#   - Night Mode schedule (dim or turn off LED automatically at night)
#   - Instant color preview on physical router LED + on-demand VPN speed test
#   - Automatic migration from legacy pol-led installations
#
# Install / Upgrade: sh install.sh
# Uninstall:         sh install.sh uninstall

set -eu

APP_VER="1.3"

cleanup_legacy_pol_led() {
    /etc/init.d/pol-led stop 2>/dev/null || true
    /etc/init.d/pol-led disable 2>/dev/null || true
    rm -f /etc/init.d/pol-led \
          /usr/bin/pol-led.sh \
          /usr/bin/pol-led-speedtest.sh \
          /usr/bin/pol-led-preview.sh \
          /usr/bin/pol-led-update.sh \
          /usr/share/luci/menu.d/luci-app-pol-led.json \
          /usr/share/rpcd/acl.d/luci-app-pol-led.json \
          /www/luci-static/resources/view/pol-led/settings.js \
          /tmp/pol-led.status
    rmdir /www/luci-static/resources/view/pol-led 2>/dev/null || true
    if [ -f /etc/sysupgrade.conf ]; then
        sed -i '/pol-led/d' /etc/sysupgrade.conf 2>/dev/null || true
    fi
}

if [ "${1:-}" = "uninstall" ]; then
    /etc/init.d/led-ping stop 2>/dev/null || true
    /etc/init.d/led-ping disable 2>/dev/null || true
    rm -f /etc/init.d/led-ping \
          /usr/bin/led-ping.sh \
          /usr/bin/led-ping-speedtest.sh \
          /usr/bin/led-ping-preview.sh \
          /usr/bin/led-ping-update.sh \
          /etc/config/led-ping \
          /etc/config/pol-led \
          /usr/share/luci/menu.d/luci-app-led-ping.json \
          /usr/share/rpcd/acl.d/luci-app-led-ping.json \
          /www/luci-static/resources/view/led-ping/settings.js \
          /tmp/led-ping.status \
          /tmp/led-ping.pid \
          /tmp/led-ping-preview.pid
    rmdir /www/luci-static/resources/view/led-ping 2>/dev/null || true
    cleanup_legacy_pol_led
    if [ -f /etc/sysupgrade.conf ]; then
        sed -i '/led-ping/d' /etc/sysupgrade.conf 2>/dev/null || true
    fi
    rm -rf /tmp/luci-indexcache* /tmp/luci-modulecache 2>/dev/null || true
    /etc/init.d/rpcd reload 2>/dev/null || true
    echo "LED Ping (OpenWrt) uninstalled."
    exit 0
fi

# 1. Migrate legacy pol-led config (if present) or create/upgrade /etc/config/led-ping
if [ ! -f /etc/config/led-ping ] && [ -f /etc/config/pol-led ]; then
    cp /etc/config/pol-led /etc/config/led-ping
fi

if [ ! -f /etc/config/led-ping ]; then
cat << 'EOF' > /etc/config/led-ping
config settings 'main'
	option enabled '1'
	option brightness '90'
	option interval '30'
	option timeout '2'
	option off_color 'blue'
	option fail_color 'blink_red'
	option high_color 'orange'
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
    uci -q get led-ping.main.enabled >/dev/null          || uci set led-ping.main.enabled='1'
    uci -q get led-ping.main.brightness >/dev/null       || uci set led-ping.main.brightness='90'
    uci -q get led-ping.main.interval >/dev/null         || uci set led-ping.main.interval='30'
    uci -q get led-ping.main.timeout >/dev/null          || uci set led-ping.main.timeout='2'
    uci -q get led-ping.main.off_color >/dev/null        || uci set led-ping.main.off_color='blue'
    uci -q get led-ping.main.fail_color >/dev/null       || uci set led-ping.main.fail_color='blink_red'
    if ! uci -q get led-ping.main.high_color >/dev/null 2>&1; then
        used_cols=" $(uci -q get led-ping.main.off_color || true) $(uci -q get led-ping.main.fail_color || true) "
        ri=0
        while [ "$ri" -lt 5 ]; do
            rc=$(uci -q get "led-ping.@rule[$ri].color" 2>/dev/null) || break
            used_cols="${used_cols}${rc} "
            ri=$((ri + 1))
        done
        pick_high="orange"
        for cand in orange yellow cyan white red purple green blue blink_yellow blink_green blink_blue; do
            case "$used_cols" in
                *" $cand "*) ;;
                *) pick_high="$cand"; break ;;
            esac
        done
        uci set led-ping.main.high_color="$pick_high"
    fi
    uci -q get led-ping.main.night_enabled >/dev/null    || uci set led-ping.main.night_enabled='0'
    uci -q get led-ping.main.night_start >/dev/null      || uci set led-ping.main.night_start='23'
    uci -q get led-ping.main.night_end >/dev/null        || uci set led-ping.main.night_end='7'
    uci -q get led-ping.main.night_brightness >/dev/null || uci set led-ping.main.night_brightness='0'
    uci -q get led-ping.main.test_url >/dev/null         || uci set led-ping.main.test_url='http://www.gstatic.com/generate_204'
    if ! uci -q get led-ping.@rule[0] >/dev/null 2>&1; then
        g_max=$(uci -q get led-ping.main.green_max || echo "200")
        p_max=$(uci -q get led-ping.main.purple_max || echo "500")
        r_max=$(uci -q get led-ping.main.red_max || echo "1000")
        uci add led-ping rule >/dev/null
        uci set led-ping.@rule[-1].color='green'
        uci set led-ping.@rule[-1].max_ms="$g_max"
        uci add led-ping rule >/dev/null
        uci set led-ping.@rule[-1].color='purple'
        uci set led-ping.@rule[-1].max_ms="$p_max"
        uci add led-ping rule >/dev/null
        uci set led-ping.@rule[-1].color='red'
        uci set led-ping.@rule[-1].max_ms="$r_max"
    fi
    # Remove legacy unused v1.0 keys if present
    uci -q delete led-ping.main.green_max  2>/dev/null || true
    uci -q delete led-ping.main.purple_max 2>/dev/null || true
    uci -q delete led-ping.main.red_max    2>/dev/null || true
    uci commit led-ping
fi

# Clean up old pol-led files & service after config migration
cleanup_legacy_pol_led
rm -f /etc/config/pol-led

# 2. Create main lightweight LED daemon (with HTTP validation, Night Mode, active VPN detection & 10-point history)
cat << 'EOF' > /usr/bin/led-ping.sh
#!/bin/sh
# LED Ping (OpenWrt) — Lightweight real-ping RGB LED daemon

STATUS_FILE="/tmp/led-ping.status"
PID_FILE="/tmp/led-ping.pid"

TEST_URL=$(uci -q get led-ping.main.test_url || echo "http://www.gstatic.com/generate_204")
INTERVAL=$(uci -q get led-ping.main.interval || echo "30")
TIMEOUT=$(uci -q get led-ping.main.timeout || echo "2")
BRIGHTNESS=$(uci -q get led-ping.main.brightness || echo "90")
OFF_COLOR=$(uci -q get led-ping.main.off_color || echo "blue")
FAIL_COLOR=$(uci -q get led-ping.main.fail_color || echo "blink_red")
HIGH_COLOR=$(uci -q get led-ping.main.high_color || echo "orange")
NIGHT_ENABLED=$(uci -q get led-ping.main.night_enabled || echo "0")
NIGHT_START=$(uci -q get led-ping.main.night_start || echo "23")
NIGHT_END=$(uci -q get led-ping.main.night_end || echo "7")
NIGHT_BRIGHTNESS=$(uci -q get led-ping.main.night_brightness || echo "0")

[ -n "$TEST_URL" ]         || TEST_URL="http://www.gstatic.com/generate_204"
[ -n "$INTERVAL" ]         || INTERVAL=30
[ -n "$TIMEOUT" ]          || TIMEOUT=2
[ -n "$BRIGHTNESS" ]       || BRIGHTNESS=90
[ -n "$OFF_COLOR" ]        || OFF_COLOR="blue"
[ -n "$FAIL_COLOR" ]       || FAIL_COLOR="blink_red"
[ -n "$HIGH_COLOR" ]       || HIGH_COLOR="orange"
[ -n "$NIGHT_ENABLED" ]    || NIGHT_ENABLED=0
[ -n "$NIGHT_START" ]      || NIGHT_START=23
[ -n "$NIGHT_END" ]        || NIGHT_END=7
[ -n "$NIGHT_BRIGHTNESS" ] || NIGHT_BRIGHTNESS=0

# Load up to 5 dynamic rules and sort ascending by max_ms
RULES=""
i=0
while [ "$i" -lt 5 ]; do
    c=$(uci -q get "led-ping.@rule[$i].color" 2>/dev/null) || break
    m=$(uci -q get "led-ping.@rule[$i].max_ms" 2>/dev/null || echo "")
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

set_blink_timing() {
    led="$1"
    [ -n "$led" ] && [ -w "$led/delay_on" ] && echo 400 > "$led/delay_on" 2>/dev/null || true
    [ -n "$led" ] && [ -w "$led/delay_off" ] && echo 400 > "$led/delay_off" 2>/dev/null || true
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
        if [ "$blink" = "1" ]; then
            set_trigger "$MULTI_LED" "timer"
            set_blink_timing "$MULTI_LED"
        fi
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
        # Reset delay_on/delay_off back-to-back to keep multi-channel blink synced
        [ "$rv" -gt 0 ] && set_blink_timing "$RED_LED"
        [ "$gv" -gt 0 ] && set_blink_timing "$GREEN_LED"
        [ "$bv" -gt 0 ] && set_blink_timing "$BLUE_LED"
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
    if pidof mihomo >/dev/null 2>&1; then
        echo "Mihomo"
        return 0
    fi
    if pidof clash >/dev/null 2>&1; then
        echo "Clash"
        return 0
    fi
    if pidof xray sing-box v2ray hysteria >/dev/null 2>&1; then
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
    if port_listening 24800; then
        echo "socks5h://127.0.0.1:24800"
        return 0
    fi
    for cfg in passwall passwall2; do
        p=$(uci -q get "${cfg}.@global[0].http_port" 2>/dev/null || true)
        if [ -n "$p" ] && [ "$p" -gt 0 ] 2>/dev/null && port_listening "$p"; then
            echo "http://127.0.0.1:${p}"
            return 0
        fi
        sp=$(uci -q get "${cfg}.@global[0].socks_port" 2>/dev/null || true)
        if [ -n "$sp" ] && [ "$sp" -gt 0 ] 2>/dev/null && port_listening "$sp"; then
            echo "socks5h://127.0.0.1:${sp}"
            return 0
        fi
    done
    for hp in 7890 7893 10809; do
        if port_listening "$hp"; then
            echo "http://127.0.0.1:${hp}"
            return 0
        fi
    done
    for sp in 7891 10808; do
        if port_listening "$sp"; then
            echo "socks5h://127.0.0.1:${sp}"
            return 0
        fi
    done
    echo ""
}

measure_ping_ms() {
    proxy_url=$(detect_proxy_url)

    if command -v curl >/dev/null 2>&1; then
        if [ -n "$proxy_url" ]; then
            out=$(curl --max-time "$TIMEOUT" -x "$proxy_url" -o /dev/null -s -w '%{http_code} %{time_total}' "$TEST_URL" 2>/dev/null) || {
                echo 9999
                return
            }
        else
            out=$(curl --max-time "$TIMEOUT" -o /dev/null -s -w '%{http_code} %{time_total}' "$TEST_URL" 2>/dev/null) || {
                echo 9999
                return
            }
        fi
        code=$(printf '%s' "$out" | awk '{print $1}')
        t=$(printf '%s' "$out" | awk '{print $2}')
        case "$code" in
            200|204|301|302|304) ;;
            *)
                echo 9999
                return
                ;;
        esac
        awk -v t="$t" 'BEGIN { v = int(t * 1000 + 0.5); if (v < 1) v = 1; printf "%d\n", v }'
    else
        t1=$(awk '{ printf "%d\n", ($1 * 1000) }' /proc/uptime)
        if [ -n "$proxy_url" ]; then
            case "$proxy_url" in
                http://*|https://*)
                    if ! http_proxy="$proxy_url" wget -q -T "$TIMEOUT" -O /dev/null "$TEST_URL" 2>/dev/null; then
                        echo 9999
                        return
                    fi
                    ;;
                *)
                    if ! wget -q -T "$TIMEOUT" -O /dev/null "$TEST_URL" 2>/dev/null; then
                        echo 9999
                        return
                    fi
                    ;;
            esac
        else
            if ! wget -q -T "$TIMEOUT" -O /dev/null "$TEST_URL" 2>/dev/null; then
                echo 9999
                return
            fi
        fi
        t2=$(awk '{ printf "%d\n", ($1 * 1000) }' /proc/uptime)
        diff=$((t2 - t1))
        [ "$diff" -lt 1 ] && diff=1
        echo "$diff"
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
        echo "$HIGH_COLOR"
    fi
}

detect_leds

if [ "${1:-}" = "--idle" ] || [ "${1:-}" = "--blue-only" ]; then
    br_now=$(current_brightness)
    set_color "$OFF_COLOR" "$br_now"
    echo "disabled 0 $OFF_COLOR None -" > "$STATUS_FILE"
    exit 0
fi

if [ "${1:-}" = "--preview" ]; then
    pcol="${2:-green}"
    pbr="${3:-$BRIGHTNESS}"
    set_color "$pcol" "$pbr"
    exit 0
fi

if [ "${1:-}" = "--restore" ]; then
    cur_col=$(awk '{print $3}' "$STATUS_FILE" 2>/dev/null || true)
    [ -n "$cur_col" ] || cur_col="$OFF_COLOR"
    br_now=$(current_brightness)
    set_color "$cur_col" "$br_now"
    exit 0
fi

LAST_SIG=""
HISTORY=""
SLEEP_PID=""

echo "$$" > "$PID_FILE"
trap '[ -n "$SLEEP_PID" ] && kill "$SLEEP_PID" 2>/dev/null || true' USR1
trap 'rm -f "$PID_FILE"; exit 0' INT TERM

while true; do
    BR=$(current_brightness)
    VPN_NAME=$(detect_active_vpn || true)

    if [ "$VPN_NAME" = "None" ]; then
        STATE="off_vpn"
        COLOR="$OFF_COLOR"
        ms=0
    else
        ms=$(measure_ping_ms)
        # Anti-flicker: confirm disconnect/timeout with one quick retry after 2s
        if [ "$ms" -le 0 ] 2>/dev/null || [ "$ms" -ge 9999 ] 2>/dev/null; then
            sleep 2
            VPN_RETRY=$(detect_active_vpn || true)
            if [ "$VPN_RETRY" != "None" ]; then
                ms=$(measure_ping_ms)
                VPN_NAME="$VPN_RETRY"
            else
                VPN_NAME="None"
            fi
        fi

        if [ "$VPN_NAME" = "None" ]; then
            STATE="off_vpn"
            COLOR="$OFF_COLOR"
            ms=0
        else
            COLOR=$(pick_color_for_ping "$ms")
            STATE="on_${COLOR}"
            if [ -z "$HISTORY" ]; then
                HISTORY="$ms"
            else
                HISTORY="${HISTORY},${ms}"
                HISTORY=$(echo "$HISTORY" | awk -F',' '{ s = (NF > 10 ? NF - 9 : 1); out = ""; for (i = s; i <= NF; i++) out = (out == "" ? $i : out "," $i); print out }')
            fi
        fi
    fi

    HIST_OUT="${HISTORY:--}"
    echo "${STATE} ${ms} ${COLOR} ${VPN_NAME} ${HIST_OUT}" > "$STATUS_FILE"

    SIG="${STATE}_${BR}"
    if [ "$SIG" != "$LAST_SIG" ]; then
        set_color "$COLOR" "$BR"
        LAST_SIG="$SIG"
    fi

    sleep "$INTERVAL" &
    SLEEP_PID=$!
    wait "$SLEEP_PID" 2>/dev/null || true
    SLEEP_PID=""
done
EOF
chmod +x /usr/bin/led-ping.sh

# 3. Create instant LED color preview & immediate ping-check helper
cat << 'EOF' > /usr/bin/led-ping-preview.sh
#!/bin/sh
if [ "${1:-}" = "--now" ]; then
    dpid=$(cat /tmp/led-ping.pid 2>/dev/null || true)
    if [ -n "$dpid" ] && kill -0 "$dpid" 2>/dev/null; then
        kill -USR1 "$dpid" 2>/dev/null || true
        echo "ok"
    else
        echo "not_running"
    fi
    exit 0
fi

PID_FILE="/tmp/led-ping-preview.pid"
col="${1:-green}"
br="${2:-$(uci -q get led-ping.main.brightness || echo 90)}"

if [ -f "$PID_FILE" ]; then
    old_pid=$(cat "$PID_FILE" 2>/dev/null || true)
    [ -n "$old_pid" ] && kill "$old_pid" 2>/dev/null || true
    rm -f "$PID_FILE"
fi

/usr/bin/led-ping.sh --preview "$col" "$br"
(
    sleep 4
    /usr/bin/led-ping.sh --restore
    rm -f "$PID_FILE"
) >/dev/null 2>&1 &
echo "$!" > "$PID_FILE"
echo "ok"
EOF
chmod +x /usr/bin/led-ping-preview.sh

# 3b. Create one-click GitHub updater helper (checks VERSION & installs update safely without breaking rpcd)
cat << EOF > /usr/bin/led-ping-update.sh
#!/bin/sh
CURRENT="${APP_VER}"
EOF
cat << 'EOF' >> /usr/bin/led-ping-update.sh
REPO_RAW="https://raw.githubusercontent.com/reza-1985/LED-Ping-OpenWrt/main"
TS=$(date +%s 2>/dev/null || echo 1)

port_listening() {
    hex=$(printf '%04X' "$1")
    grep -q ":${hex} .* 0A " /proc/net/tcp /proc/net/tcp6 2>/dev/null
}

PROXY_URL=""
if port_listening 24801; then
    PROXY_URL="http://127.0.0.1:24801"
elif port_listening 24800; then
    PROXY_URL="socks5h://127.0.0.1:24800"
else
    for cfg in passwall passwall2; do
        p=$(uci -q get "${cfg}.@global[0].http_port" 2>/dev/null || true)
        if [ -n "$p" ] && [ "$p" -gt 0 ] 2>/dev/null && port_listening "$p"; then
            PROXY_URL="http://127.0.0.1:${p}"
            break
        fi
        sp=$(uci -q get "${cfg}.@global[0].socks_port" 2>/dev/null || true)
        if [ -n "$sp" ] && [ "$sp" -gt 0 ] 2>/dev/null && port_listening "$sp"; then
            PROXY_URL="socks5h://127.0.0.1:${sp}"
            break
        fi
    done
    if [ -z "$PROXY_URL" ]; then
        for hp in 7890 7893 10809; do
            if port_listening "$hp"; then
                PROXY_URL="http://127.0.0.1:${hp}"
                break
            fi
        done
    fi
    if [ -z "$PROXY_URL" ]; then
        for sp in 7891 10808; do
            if port_listening "$sp"; then
                PROXY_URL="socks5h://127.0.0.1:${sp}"
                break
            fi
        done
    fi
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
    case "$PROXY_URL" in
        http://*|https://*)
            http_proxy="$PROXY_URL" https_proxy="$PROXY_URL" wget -q -T 12 -O "$out" "$url" 2>/dev/null && return 0
            ;;
    esac
    wget -q -T 12 -O "$out" "$url" 2>/dev/null
}

is_newer() {
    awk -v a="$1" -v b="$2" 'BEGIN {
        na = split(a, va, "."); nb = split(b, vb, ".");
        n = (na > nb ? na : nb);
        for (i = 1; i <= n; i++) {
            ia = (i <= na ? va[i] + 0 : 0);
            ib = (i <= nb ? vb[i] + 0 : 0);
            if (ia > ib) exit 0;
            if (ia < ib) exit 1;
        }
        exit 1;
    }'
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
        if is_newer "$LATEST" "$CURRENT"; then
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
        if LED_PING_FROM_WEB=1 sh "$tmps" >/dev/null 2>&1; then
            rm -f "$tmps"
            echo '{"ok":true}'
        else
            rm -f "$tmps"
            echo '{"ok":false,"error":"install"}'
        fi
        ;;
esac
EOF
chmod +x /usr/bin/led-ping-update.sh

# 4. Create on-demand speed test helper (runs only when user clicks in LuCI)
cat << 'EOF' > /usr/bin/led-ping-speedtest.sh
#!/bin/sh
port_listening() {
    hex=$(printf '%04X' "$1")
    grep -q ":${hex} .* 0A " /proc/net/tcp /proc/net/tcp6 2>/dev/null
}

PROXY_ARG=""
if port_listening 24801; then
    PROXY_ARG="-x http://127.0.0.1:24801"
elif port_listening 24800; then
    PROXY_ARG="-x socks5h://127.0.0.1:24800"
else
    for cfg in passwall passwall2; do
        p=$(uci -q get "${cfg}.@global[0].http_port" 2>/dev/null || true)
        if [ -n "$p" ] && [ "$p" -gt 0 ] 2>/dev/null && port_listening "$p"; then
            PROXY_ARG="-x http://127.0.0.1:${p}"
            break
        fi
        sp=$(uci -q get "${cfg}.@global[0].socks_port" 2>/dev/null || true)
        if [ -n "$sp" ] && [ "$sp" -gt 0 ] 2>/dev/null && port_listening "$sp"; then
            PROXY_ARG="-x socks5h://127.0.0.1:${sp}"
            break
        fi
    done
    if [ -z "$PROXY_ARG" ]; then
        for hp in 7890 7893 10809; do
            if port_listening "$hp"; then
                PROXY_ARG="-x http://127.0.0.1:${hp}"
                break
            fi
        done
    fi
    if [ -z "$PROXY_ARG" ]; then
        for sp in 7891 10808; do
            if port_listening "$sp"; then
                PROXY_ARG="-x socks5h://127.0.0.1:${sp}"
                break
            fi
        done
    fi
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
chmod +x /usr/bin/led-ping-speedtest.sh

# 5. Create procd init service with UCI reload trigger
cat << 'EOF' > /etc/init.d/led-ping
#!/bin/sh /etc/rc.common

START=99
STOP=10
USE_PROCD=1

start_service() {
    local enabled
    enabled=$(uci -q get led-ping.main.enabled || echo "1")
    if [ "$enabled" != "1" ]; then
        /usr/bin/led-ping.sh --idle
        return 0
    fi

    procd_open_instance
    procd_set_param command /usr/bin/led-ping.sh
    procd_set_param respawn
    procd_close_instance
}

service_triggers() {
    procd_add_reload_trigger "led-ping"
}

reload_service() {
    stop
    start
}
EOF
chmod +x /etc/init.d/led-ping

# 6. Create LuCI menu registration (Services -> LED Ping)
mkdir -p /usr/share/luci/menu.d /usr/share/rpcd/acl.d /www/luci-static/resources/view/led-ping

cat << 'EOF' > /usr/share/luci/menu.d/luci-app-led-ping.json
{
	"admin/services/led-ping": {
		"title": "LED Ping",
		"order": 90,
		"action": {
			"type": "view",
			"path": "led-ping/settings"
		},
		"depends": {
			"acl": [ "luci-app-led-ping" ]
		}
	}
}
EOF

# 7. Create rpcd ACL permissions for LuCI
cat << 'EOF' > /usr/share/rpcd/acl.d/luci-app-led-ping.json
{
	"luci-app-led-ping": {
		"description": "Grant access to LED Ping settings, status, preview and speed test",
		"read": {
			"uci": [ "led-ping" ],
			"file": {
				"/tmp/led-ping.status": [ "read" ],
				"/usr/bin/led-ping-speedtest.sh": [ "exec" ],
				"/usr/bin/led-ping-preview.sh": [ "exec" ],
				"/usr/bin/led-ping-update.sh": [ "exec" ]
			}
		},
		"write": {
			"uci": [ "led-ping" ]
		}
	}
}
EOF

# 8. Create modern bilingual (FA/EN) mobile-friendly LuCI UI (Aurora/Bootstrap/Argon compatible)
cat << 'EOF' > /www/luci-static/resources/view/led-ping/settings.js
'use strict';
'require view';
'require form';
'require fs';
'require poll';
'require uci';

var APP_VER = '1.3';
var LANG = (window.localStorage && localStorage.getItem('ledping_lang')) || 'fa';

var I18N = {
	fa: {
		pageTitle: 'چراغ وضعیت پینگ',
		pageDesc: 'پایش زنده پینگ تونل و کنترل هوشمند رنگ چراغ روتر',
		mainSec: 'تنظیمات اصلی',
		enabled: 'فعال‌سازی سرویس',
		brightness: 'شدت نور چراغ (1 تا 255)',
		interval: 'بازه زمانی بررسی (ثانیه)',
		timeout: 'مهلت پاسخ تست پینگ (ثانیه)',
		offColor: 'رنگ وقتی وی‌پی‌ان خاموش است',
		failColor: 'رنگ هنگام قطعی',
		highColor: 'رنگ بالاتر از آخرین سقف پینگ',
		inUseTag: ' (انتخاب‌شده)',
		dupColorMsg: 'رنگ «%1» قبلاً در «%2» انتخاب شده است. لطفاً رنگ دیگری انتخاب کنید.',
		testUrl: 'نشانی تست پینگ',
		nightEnabled: 'فعال‌سازی حالت شب (برنامه زمانی نور)',
		nightStart: 'ساعت شروع حالت شب (0 تا 23)',
		nightEnd: 'ساعت پایان حالت شب (0 تا 23)',
		nightBrightness: 'شدت نور در شب (0 = خاموش)',
		rulesSec: 'بازه رنگ‌های پینگ (حداکثر ۵ سطر)',
		rulesDesc: 'برای هر سطر رنگ و سقف پینگ (میلی‌ثانیه) را مشخص کنید. می‌توانید تا ۵ بازه دلخواه بسازید.',
		addBtn: '+ افزودن رنگ و سقف جدید',
		ruleBadge: 'بازه',
		deleteBtn: 'حذف',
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
		timeoutTitle: 'قطعی یا عدم پاسخ',
		timeoutSub: 'پاسخی از تونل دریافت نشد',
		historyLabel: 'نمودار ۱۰ تست آخر پینگ',
		checkNowTitle: 'تست پینگ همین الان',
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
		timeout: 'Ping Timeout (seconds)',
		offColor: 'Idle Color (VPN Off)',
		failColor: 'Disconnected / Timeout Color',
		highColor: 'Above Max Ping Color',
		inUseTag: ' (In use)',
		dupColorMsg: 'Color "%1" is already used in "%2". Please choose another color.',
		testUrl: 'Ping Test URL',
		nightEnabled: 'Enable Night Mode Schedule',
		nightStart: 'Night Start Hour (0–23)',
		nightEnd: 'Night End Hour (0–23)',
		nightBrightness: 'Night Brightness (0 = Off)',
		rulesSec: 'Ping Color Rules (Max 5 Rows)',
		rulesDesc: 'Choose a color and millisecond ceiling for each rule (up to 5 rules).',
		addBtn: '+ Add Color Rule',
		ruleBadge: 'Rule',
		deleteBtn: 'Delete',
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
		checkNowTitle: 'Check ping now',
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

function getConfiguredRules() {
	var rules = [];
	try {
		uci.sections('led-ping', 'rule', function(sec) {
			var ms = parseInt(sec.max_ms, 10);
			if (sec.color && !isNaN(ms) && ms > 0) {
				rules.push({ color: sec.color, max_ms: ms });
			}
		});
	} catch (e) {}
	rules.sort(function(a, b) { return a.max_ms - b.max_ms; });
	var failKey = 'blink_red';
	var highKey = 'orange';
	try {
		failKey = uci.get('led-ping', 'main', 'fail_color') || 'blink_red';
		highKey = uci.get('led-ping', 'main', 'high_color') || 'orange';
	} catch (e) {}
	return { rules: rules, failColor: failKey, highColor: highKey };
}

function pickBarHex(v, cfg) {
	var failMeta = COLOR_META[cfg.failColor] || COLOR_META.red;
	var highMeta = COLOR_META[cfg.highColor] || COLOR_META.orange;
	if (!v || v >= 9999) return failMeta.hex;
	for (var i = 0; i < cfg.rules.length; i++) {
		if (v < cfg.rules[i].max_ms) {
			var m = COLOR_META[cfg.rules[i].color];
			return m ? m.hex : '#22c55e';
		}
	}
	return highMeta.hex;
}

function injectTheme() {
	if (!document.getElementById('vpn-led-font')) {
		document.head.appendChild(E('link', {
			'id': 'vpn-led-font',
			'rel': 'stylesheet',
			'href': 'https://fonts.googleapis.com/css2?family=Vazirmatn:wght@400;500;600;700;800&display=swap'
		}));
	}
	if (document.getElementById('vpn-led-theme')) return;
	document.head.appendChild(E('style', { 'id': 'vpn-led-theme' }, [
		'@keyframes lpBlink { 0%, 100% { opacity: 1; filter: drop-shadow(0 0 8px var(--led-hex)); } 50% { opacity: 0.14; filter: drop-shadow(0 0 1px var(--led-hex)); } }',
		'@keyframes lpGlow { 0%, 100% { opacity: 0.92; filter: drop-shadow(0 0 6px var(--led-hex)); } 50% { opacity: 1; filter: drop-shadow(0 0 14px var(--led-hex)); } }',
		'.lp-wrap, .lp-wrap button, .lp-wrap input, .lp-wrap select, .lp-toast { font-family: "Vazirmatn", "IRANSansX", "Segoe UI", Tahoma, system-ui, -apple-system, sans-serif !important; -webkit-font-smoothing: antialiased; }',
		'.lp-ping-big, .lp-mval, .lp-spark-top { font-variant-numeric: tabular-nums; }',
		'.lp-wrap { max-width: 820px; margin: 0 auto; --led-hex: #22c55e; --led-ambient: #22c55e44; }',
		'.lp-wrap > h2, .lp-wrap > .cbi-map-descr { display: none !important; }',
		'.lp-hero, .lp-card { position: relative; overflow: hidden; border-radius: 20px; padding: 16px 18px; margin-bottom: 14px; color: #f8fafc; background: radial-gradient(circle at 20% 20%, var(--led-ambient), transparent 58%), linear-gradient(145deg, #0f172a 0%, #1e293b 100%); box-shadow: 0 12px 28px rgba(15,23,42,0.22); border: 1px solid rgba(255,255,255,0.08); }',
		'.lp-hero-head { display: flex; flex-wrap: wrap; align-items: center; justify-content: space-between; gap: 8px; margin-bottom: 14px; }',
		'.lp-brand { display: flex; flex-wrap: wrap; align-items: center; gap: 8px; font-weight: 800; font-size: 15px; letter-spacing: -0.2px; }',
		'.lp-upd-btn { font-size: 11px; font-weight: 700; padding: 3px 9px; border-radius: 999px; cursor: pointer; border: 1px solid rgba(255,255,255,0.18); background: rgba(255,255,255,0.08); color: #e2e8f0; white-space: nowrap; flex-shrink: 0; line-height: 1.4; }',
		'.lp-upd-btn.has-upd { border-color: #22c55e; background: rgba(34,197,94,0.22); color: #4ade80; }',
		'.lp-head-right { display: flex; align-items: center; gap: 6px; flex-shrink: 0; }',
		'.lp-vpn-chip { display: inline-flex; align-items: center; gap: 5px; padding: 3px 9px; border-radius: 999px; font-size: 11.5px; font-weight: 700; background: rgba(255,255,255,0.1); border: 1px solid rgba(255,255,255,0.14); color: #e2e8f0; white-space: nowrap; flex-shrink: 0; }',
		'.lp-vpn-dot { width: 7px; height: 7px; border-radius: 50%; background: var(--led-hex); box-shadow: 0 0 8px var(--led-hex); }',
		'.lp-lang { padding: 3px 9px; border-radius: 999px; font-size: 11.5px; font-weight: 700; cursor: pointer; border: 1px solid rgba(255,255,255,0.18); background: rgba(255,255,255,0.08); color: #f8fafc; white-space: nowrap; flex-shrink: 0; line-height: 1.4; }',
		'.lp-hero-body { display: flex; align-items: center; justify-content: space-between; gap: 14px; margin-bottom: 14px; }',
		'.lp-puck-box { flex-shrink: 0; width: 74px; height: 74px; display: flex; align-items: center; justify-content: center; border-radius: 18px; background: rgba(255,255,255,0.05); border: 1px solid rgba(255,255,255,0.08); }',
		'.lp-ring-solid { animation: lpGlow 2.4s ease-in-out infinite; }',
		'.lp-ring-blink { animation: lpBlink 0.8s ease-in-out infinite; }',
		'.lp-stat-col { flex: 1; min-width: 0; }',
		'.lp-ping-big { font-size: 28px; font-weight: 800; line-height: 1.1; color: #ffffff; direction: ltr; display: inline-block; }',
		'.lp-ping-unit { font-size: 13px; font-weight: 600; color: #94a3b8; margin-inline-start: 4px; }',
		'.lp-ping-row { display: inline-flex; align-items: center; gap: 8px; }',
		'.lp-now-btn { display: inline-flex; align-items: center; justify-content: center; width: 26px; height: 26px; border-radius: 50%; border: 1px solid rgba(255,255,255,0.16); background: rgba(255,255,255,0.08); color: #cbd5e1; font-size: 13px; cursor: pointer; padding: 0; line-height: 1; transition: transform 0.25s, background 0.15s; }',
		'.lp-now-btn:hover { background: rgba(255,255,255,0.16); color: #ffffff; }',
		'.lp-now-btn.spin { animation: lpSpin 0.7s linear infinite; pointer-events: none; opacity: 0.7; }',
		'@keyframes lpSpin { to { transform: rotate(360deg); } }',
		'.lp-status-txt { font-size: 13px; font-weight: 700; color: var(--led-hex); margin-top: 4px; }',
		'.lp-status-sub { font-size: 11.5px; color: #94a3b8; margin-top: 2px; }',
		'.lp-spark-wrap { background: rgba(255,255,255,0.04); border: 1px solid rgba(255,255,255,0.07); border-radius: 12px; padding: 8px 12px; }',
		'.lp-spark-top { display: flex; justify-content: space-between; gap: 8px; font-size: 11px; color: #94a3b8; margin-bottom: 6px; }',
		'.lp-spark { display: flex; align-items: flex-end; gap: 6px; height: 34px; direction: ltr; }',
		'.lp-bar { flex: 1; max-width: 24px; border-radius: 5px 5px 2px 2px; min-height: 5px; transition: height 0.25s; opacity: 0.92; }',
		'.lp-card-head { display: flex; flex-wrap: wrap; align-items: center; justify-content: space-between; gap: 10px; margin-bottom: 10px; }',
		'.lp-card-title { font-weight: 700; font-size: 13.5px; }',
		'.lp-card-hint { font-size: 11.5px; color: #94a3b8; margin-top: 2px; }',
		'.lp-metrics { display: grid; grid-template-columns: repeat(3, minmax(0, 1fr)); gap: 8px; }',
		'.lp-mbox { border-radius: 12px; padding: 8px 6px; background: rgba(255,255,255,0.05); border: 1px solid rgba(255,255,255,0.08); text-align: center; min-width: 0; }',
		'.lp-mlbl { font-size: 11px; color: #94a3b8; }',
		'.lp-mval { font-size: 13.5px; font-weight: 800; margin-top: 2px; direction: ltr; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }',
		'.lp-btn-grad { padding: 7px 16px !important; border-radius: 11px !important; font-weight: 700 !important; font-size: 12.5px !important; border: none !important; color: #fff !important; background: linear-gradient(135deg, #2563eb, #7c3aed) !important; box-shadow: 0 4px 12px rgba(79,70,229,0.28); cursor: pointer; flex-shrink: 0; }',
		'.lp-btn-grad:disabled { opacity: 0.6; cursor: wait; }',
		'.lp-swatches { display: flex; flex-wrap: wrap; gap: 8px; margin-top: 8px; }',
		'.lp-swatch { display: inline-flex; align-items: center; gap: 6px; padding: 6px 11px; border-radius: 999px; border: 1px solid rgba(255,255,255,0.12); background: rgba(255,255,255,0.06); cursor: pointer; font-size: 11.5px; font-weight: 600; color: #f8fafc; transition: transform 0.15s; line-height: 1.3; }',
		'.lp-swatch:active { transform: scale(0.94); }',
		'.lp-sdot { width: 11px; height: 11px; border-radius: 50%; flex-shrink: 0; }',

		/* Form sections (cross-theme overrides for Aurora, Bootstrap, Argon) */
		'#cbi-led-ping-main, #cbi-led-ping-rule { border-radius: 20px !important; padding: 16px 18px !important; margin-bottom: 14px !important; color: #f8fafc !important; background: radial-gradient(circle at 20% 20%, var(--led-ambient), transparent 58%), linear-gradient(145deg, #0f172a 0%, #1e293b 100%) !important; box-shadow: 0 12px 28px rgba(15,23,42,0.22) !important; border: 1px solid rgba(255,255,255,0.08) !important; }',
		'#cbi-led-ping-main > h3, #cbi-led-ping-rule > h3 { color: #f8fafc !important; font-size: 15px !important; font-weight: 800 !important; margin: 0 0 8px 0 !important; text-align: start !important; border: none !important; padding: 0 !important; }',
		'.lp-wrap .cbi-section-descr { color: #94a3b8 !important; font-size: 12px !important; margin: 0 0 14px 0 !important; text-align: start !important; line-height: 1.6 !important; }',
		'.lp-wrap .cbi-section-node { background: transparent !important; border: none !important; box-shadow: none !important; padding: 0 !important; margin: 0 !important; }',

		/* Fix Aurora & Bootstrap RTL/LTR misalignment on .cbi-value */
		'.lp-wrap .cbi-value { display: flex !important; flex-direction: column !important; align-items: stretch !important; gap: 6px !important; padding: 8px 0 !important; margin: 0 !important; border: none !important; text-align: start !important; }',
		'.lp-wrap .cbi-value.hidden { display: none !important; }',
		'.lp-wrap .cbi-value + .cbi-value { margin-top: 6px !important; border-top: 1px solid rgba(255,255,255,0.06) !important; padding-top: 12px !important; }',
		'.lp-wrap .cbi-value > .cbi-value-title { flex: none !important; width: auto !important; max-width: 100% !important; padding: 0 !important; margin: 0 !important; text-align: start !important; color: #e2e8f0 !important; font-size: 12.5px !important; font-weight: 600 !important; line-height: 1.4 !important; float: none !important; }',
		'.lp-wrap .cbi-value > .cbi-value-field { flex: 1 1 auto !important; width: 100% !important; max-width: 100% !important; margin: 0 !important; padding: 0 !important; text-align: start !important; }',

		/* Full-width, crisp dark inputs/selects/dropdowns inside cards */
		'.lp-wrap input[type="text"], .lp-wrap input[type="number"], .lp-wrap select, .lp-wrap .cbi-dropdown:not(.btn):not(.cbi-button) { width: 100% !important; max-width: 100% !important; min-width: 0 !important; box-sizing: border-box !important; min-height: 40px !important; padding: 8px 12px !important; background: rgba(15,23,42,0.78) !important; color: #f8fafc !important; border: 1px solid rgba(255,255,255,0.16) !important; border-radius: 10px !important; font-size: 13px !important; }',
		'.lp-wrap .cbi-dropdown:not(.btn):not(.cbi-button) { padding: 0 !important; }',
		'.lp-wrap .cbi-dropdown > ul { padding: 6px 10px !important; color: #f8fafc !important; }',
		'.lp-wrap .cbi-dropdown[open] > ul.dropdown { background: #0f172a !important; color: #f8fafc !important; border: 1px solid rgba(255,255,255,0.18) !important; }',
		'.lp-wrap select option { background: #0f172a !important; color: #f8fafc !important; }',
		'.lp-wrap input[type="text"]:focus, .lp-wrap select:focus { outline: none !important; border-color: var(--led-hex) !important; box-shadow: 0 0 0 2px var(--led-ambient) !important; }',
		'.lp-wrap .cbi-checkbox { direction: ltr !important; display: inline-flex !important; align-items: center !important; }',

		/* Desktop horizontal form layout for General Settings */
		'@media (min-width: 640px) { #cbi-led-ping-main .cbi-value { flex-direction: row !important; align-items: center !important; gap: 16px !important; } #cbi-led-ping-main .cbi-value > .cbi-value-title { flex: 0 0 210px !important; width: 210px !important; } }',

		/* Rule cards with dedicated top header bar (zero Delete overlap on mobile/Aurora/RTL) */
		'#cbi-led-ping-rule .cbi-section-node { border: 1px solid rgba(255,255,255,0.1) !important; border-radius: 14px !important; padding: 12px 14px 14px !important; margin-bottom: 12px !important; background: rgba(255,255,255,0.04) !important; }',
		'#cbi-led-ping-rule .cbi-value { padding: 0 !important; border-top: none !important; margin-top: 0 !important; }',
		'#cbi-led-ping-rule .lp-rule-head { display: flex; align-items: center; justify-content: space-between; gap: 10px; padding-bottom: 10px; margin-bottom: 10px; border-bottom: 1px solid rgba(255,255,255,0.08); }',
		'#cbi-led-ping-rule .lp-rule-badge { font-size: 11.5px; font-weight: 700; color: #cbd5e1; padding: 3px 10px; border-radius: 999px; background: rgba(255,255,255,0.08); border: 1px solid rgba(255,255,255,0.1); }',
		'#cbi-led-ping-rule .cbi-section-remove { position: static !important; margin: 0 !important; padding: 0 !important; flex-shrink: 0; }',
		'#cbi-led-ping-rule .cbi-section-remove .cbi-button { padding: 4px 12px !important; font-size: 12px !important; font-weight: 700 !important; border-radius: 8px !important; color: #fca5a5 !important; border: 1px solid rgba(248,113,113,0.42) !important; background: rgba(239,68,68,0.16) !important; line-height: 1.4 !important; min-height: 0 !important; }',
		'#cbi-led-ping-rule .lp-rule-fields { display: grid; grid-template-columns: 1fr; gap: 12px; }',
		'@media (min-width: 640px) { #cbi-led-ping-rule .lp-rule-fields { grid-template-columns: 1fr 1fr; gap: 14px; } }',
		'.lp-wrap .cbi-section-create { margin-top: 8px !important; text-align: start !important; }',
		'.lp-wrap .cbi-section-create .cbi-button { color: #ffffff !important; border: none !important; background: linear-gradient(135deg, #2563eb, #7c3aed) !important; border-radius: 11px !important; padding: 8px 16px !important; font-weight: 700 !important; font-size: 12.5px !important; }',
		'.lp-toast { position: fixed; bottom: 22px; left: 50%; transform: translateX(-50%) translateY(16px); z-index: 99999; max-width: calc(100vw - 28px); padding: 11px 16px; border-radius: 14px; background: rgba(127,29,29,0.96); color: #fef2f2; border: 1px solid rgba(248,113,113,0.55); box-shadow: 0 12px 30px rgba(0,0,0,0.45); font-size: 12.5px; font-weight: 700; line-height: 1.5; text-align: center; opacity: 0; pointer-events: none; transition: opacity 0.2s ease, transform 0.2s ease; }',
		'.lp-toast.show { opacity: 1; transform: translateX(-50%) translateY(0); pointer-events: auto; }'
	].join('\n')));
}

var _toastEl = null;
var _toastTimer = null;
function showToast(msg) {
	if (!_toastEl) {
		_toastEl = E('div', {
			'class': 'lp-toast',
			'dir': LANG === 'fa' ? 'rtl' : 'ltr',
			'click': function() { _toastEl.classList.remove('show'); }
		}, '');
		document.body.appendChild(_toastEl);
	}
	_toastEl.textContent = '⚠ ' + msg;
	_toastEl.classList.add('show');
	if (_toastTimer) clearTimeout(_toastTimer);
	_toastTimer = setTimeout(function() {
		if (_toastEl) _toastEl.classList.remove('show');
	}, 3800);
}

function buildRouterSvgHtml(hex, isBlink, isOff) {
	var ringCls = isOff ? '' : (isBlink ? 'lp-ring-blink' : 'lp-ring-solid');
	var ringCol = isOff ? '#334155' : hex;
	return '<svg width="56" height="56" viewBox="0 0 64 64" fill="none" xmlns="http://www.w3.org/2000/svg">' +
		'<ellipse cx="32" cy="18" rx="22" ry="7" fill="#e2e8f0"/>' +
		'<path d="M10 18v12c0 3.9 9.8 7 22 7s22-3.1 22-7V18c0 3.9-9.8 7-22 7s-22-3.1-22-7z" fill="#cbd5e1"/>' +
		'<path d="M10 33v13c0 3.9 9.8 7 22 7s22-3.1 22-7V33c0 3.9-9.8 7-22 7s-22-3.1-22-7z" fill="#94a3b8"/>' +
		'<path class="' + ringCls + '" d="M10 31.5c0 3.9 9.8 7 22 7s22-3.1 22-7" stroke="' + ringCol + '" stroke-width="3.6" stroke-linecap="round"/>' +
		'</svg>';
}

function createHeroCard(initialRaw) {
	var updBtn = E('button', {
		'type': 'button',
		'class': 'lp-upd-btn',
		'title': t('updCheck'),
		'click': function() {
			if (updBtn.dataset.ready === '1') {
				updBtn.disabled = true;
				updBtn.textContent = t('updInstalling');
				fs.exec('/usr/bin/led-ping-update.sh', ['apply']).then(function(r) {
					try {
						var d = JSON.parse((r && r.stdout) || '{}');
						if (d.ok) {
							updBtn.textContent = t('updDone');
							setTimeout(function() { window.location.reload(); }, 1800);
							return;
						}
					} catch (e) {}
					updBtn.disabled = false;
					updBtn.textContent = t('updErr');
				}).catch(function() {
					updBtn.disabled = false;
					updBtn.textContent = t('updErr');
				});
				return;
			}
			updBtn.disabled = true;
			updBtn.textContent = t('updChecking');
			fs.exec('/usr/bin/led-ping-update.sh', ['check']).then(function(r) {
				updBtn.disabled = false;
				try {
					var d = JSON.parse((r && r.stdout) || '{}');
					if (d.has_update && d.latest) {
						updBtn.dataset.ready = '1';
						updBtn.classList.add('has-upd');
						updBtn.textContent = t('updAvail') + d.latest + ' ⬇';
					} else if (d.latest) {
						updBtn.textContent = t('updLatest');
						setTimeout(function() {
							if (updBtn.dataset.ready !== '1') updBtn.textContent = 'v' + APP_VER + ' ↻';
						}, 3000);
					} else {
						updBtn.textContent = t('updErr');
						setTimeout(function() {
							if (updBtn.dataset.ready !== '1') updBtn.textContent = 'v' + APP_VER + ' ↻';
						}, 3000);
					}
				} catch (e) {
					updBtn.textContent = t('updErr');
					setTimeout(function() {
						if (updBtn.dataset.ready !== '1') updBtn.textContent = 'v' + APP_VER + ' ↻';
					}, 3000);
				}
			}).catch(function() {
				updBtn.disabled = false;
				updBtn.textContent = t('updErr');
			});
		}
	}, 'v' + APP_VER + ' ↻');

	var vpnNameEl = E('span', {}, '');
	var vpnChip = E('span', { 'class': 'lp-vpn-chip', 'style': 'display:none;' }, [
		E('span', { 'class': 'lp-vpn-dot' }),
		vpnNameEl
	]);

	var langBtn = E('button', {
		'type': 'button',
		'class': 'lp-lang',
		'click': function() {
			if (window.localStorage) {
				localStorage.setItem('ledping_lang', LANG === 'fa' ? 'en' : 'fa');
			}
			window.location.reload();
		}
	}, t('langSwitch'));

	var pingBigEl = E('span', { 'class': 'lp-ping-big' }, '---');
	var pingUnitEl = E('span', { 'class': 'lp-ping-unit' }, '');
	var nowBtn = E('button', {
		'type': 'button',
		'class': 'lp-now-btn',
		'title': t('checkNowTitle'),
		'click': function() {
			if (nowBtn.classList.contains('spin')) return;
			nowBtn.classList.add('spin');
			fs.exec('/usr/bin/led-ping-preview.sh', ['--now']).then(function() {
				setTimeout(function() {
					fs.read('/tmp/led-ping.status').catch(function() { return ''; }).then(function(raw) {
						update(raw);
						nowBtn.classList.remove('spin');
					});
				}, 1400);
			}).catch(function() {
				nowBtn.classList.remove('spin');
			});
		}
	}, '↻');
	var statusTxtEl = E('div', { 'class': 'lp-status-txt' }, t('checking'));
	var statusSubEl = E('div', { 'class': 'lp-status-sub' }, t('connecting'));
	var puckBox = E('div', { 'class': 'lp-puck-box' });
	var sparkMaxEl = E('span', { 'style': 'direction:ltr;' }, '');
	var sparkBarsEl = E('div', { 'class': 'lp-spark' });
	var sparkWrap = E('div', { 'class': 'lp-spark-wrap', 'style': 'display:none;' }, [
		E('div', { 'class': 'lp-spark-top' }, [
			E('span', {}, t('historyLabel')),
			sparkMaxEl
		]),
		sparkBarsEl
	]);

	var heroEl = E('div', { 'id': 'led-ping-status-box', 'class': 'lp-hero' }, [
		E('div', { 'class': 'lp-hero-head' }, [
			E('div', { 'class': 'lp-brand' }, [
				E('span', {}, t('pageTitle')),
				updBtn
			]),
			E('div', { 'class': 'lp-head-right' }, [
				vpnChip,
				langBtn
			])
		]),
		E('div', { 'class': 'lp-hero-body' }, [
			E('div', { 'class': 'lp-stat-col' }, [
				E('div', { 'class': 'lp-ping-row' }, [
					E('span', {}, [ pingBigEl, pingUnitEl ]),
					nowBtn
				]),
				statusTxtEl,
				statusSubEl
			]),
			puckBox
		]),
		sparkWrap
	]);

	var lastSvgSig = '';

	function update(raw) {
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

		if (vpnName && vpnName !== 'None') {
			vpnNameEl.textContent = vpnName;
			vpnChip.style.display = '';
		} else {
			vpnChip.style.display = 'none';
		}

		pingBigEl.textContent = bigVal;
		pingUnitEl.textContent = bigUnit;
		statusTxtEl.textContent = stTxt;
		statusSubEl.textContent = stSub;

		var svgSig = col.hex + '|' + (col.blink ? '1' : '0') + '|' + (colKey === 'off' ? '1' : '0');
		if (svgSig !== lastSvgSig) {
			puckBox.innerHTML = buildRouterSvgHtml(col.hex, col.blink, colKey === 'off');
			lastSvgSig = svgSig;
		}

		if (histStr && histStr !== '-') {
			var cfg = getConfiguredRules();
			var vals = histStr.split(',').map(function(v) { return parseInt(v, 10) || 0; });
			var maxV = Math.max.apply(null, vals.map(function(v) { return v >= 9999 ? 1000 : v; }).concat([300]));
			var okVals = vals.filter(function(v) { return v > 0 && v < 9999; });
			var uptimePct = vals.length ? Math.round((okVals.length / vals.length) * 100) : 0;
			if (okVals.length) {
				var sumV = okVals.reduce(function(a, b) { return a + b; }, 0);
				var avgV = Math.round(sumV / okVals.length);
				sparkMaxEl.textContent = 'avg ' + avgV + ' ms · max ' + maxV + ' ms · ' + uptimePct + '%';
			} else {
				sparkMaxEl.textContent = '0% · Timeout';
			}
			sparkBarsEl.innerHTML = '';
			vals.forEach(function(v) {
				var norm = v >= 9999 ? maxV : v;
				var pct = Math.max(18, Math.round((norm / maxV) * 100));
				var bCol = pickBarHex(v, cfg);
				sparkBarsEl.appendChild(E('div', {
					'class': 'lp-bar',
					'title': v >= 9999 ? 'Timeout' : (v + ' ms'),
					'style': 'height:' + pct + '%;background:' + bCol + ';box-shadow:0 0 8px ' + bCol + '66;'
				}));
			});
			sparkWrap.style.display = '';
		} else {
			sparkWrap.style.display = 'none';
		}

		heroEl.style.setProperty('--led-hex', col.hex);
		heroEl.style.setProperty('--led-ambient', col.hex + '44');
		var wrapEl = document.querySelector('.lp-wrap');
		if (wrapEl) {
			wrapEl.style.setProperty('--led-hex', col.hex);
			wrapEl.style.setProperty('--led-ambient', col.hex + '44');
		}
	}

	update(initialRaw);
	return { el: heroEl, update: update };
}

function buildSpeedCard() {
	var pVal = E('div', { 'class': 'lp-mval' }, '—');
	var dVal = E('div', { 'class': 'lp-mval', 'style': 'color:#4ade80;' }, '—');
	var uVal = E('div', { 'class': 'lp-mval', 'style': 'color:#60a5fa;' }, '—');
	var hintEl = E('div', { 'class': 'lp-card-hint' }, t('speedHint'));

	var btn = E('button', {
		'type': 'button',
		'class': 'cbi-button lp-btn-grad',
		'click': function() {
			btn.disabled = true;
			btn.textContent = t('speedRunning');
			hintEl.textContent = t('speedWait');
			fs.exec('/usr/bin/led-ping-speedtest.sh').then(function(res) {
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
			E('div', { 'style': 'min-width:0;flex:1;' }, [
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
	var timerId = null;
	var swatches = PREVIEW_KEYS.map(function(k) {
		var c = COLOR_META[k];
		return E('button', {
			'type': 'button',
			'class': 'lp-swatch',
			'click': function() {
				hintEl.textContent = t('previewDone');
				if (timerId) clearTimeout(timerId);
				fs.exec('/usr/bin/led-ping-preview.sh', [k]).then(function() {
					timerId = setTimeout(function() { hintEl.textContent = t('previewHint'); }, 4000);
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
		return Promise.all([
			fs.read('/tmp/led-ping.status').catch(function() { return ''; }),
			uci.load('led-ping').catch(function() { return null; })
		]);
	},

	render: function(loadRes) {
		var statusRaw = (loadRes && loadRes[0]) || '';
		var m, s, s2, o;

		injectTheme();

		m = new form.Map('led-ping', t('pageTitle'), t('pageDesc'));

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

		o = s.option(form.Value, 'timeout', t('timeout'));
		o.datatype = 'range(1,10)';
		o.default = '2';
		o.rmempty = false;

		var _rootNode = null;
		function getColorSelects() {
			if (!_rootNode) return [];
			return Array.prototype.slice.call(_rootNode.querySelectorAll('select')).filter(function(sel) {
				return sel.id && /\.(off_color|fail_color|high_color|color)$/.test(sel.id);
			});
		}

		function getSelectLabel(sel) {
			if (/\.off_color$/.test(sel.id)) return t('offColor');
			if (/\.fail_color$/.test(sel.id)) return t('failColor');
			if (/\.high_color$/.test(sel.id)) return t('highColor');
			var card = sel.closest('.cbi-section-node');
			if (card) {
				var badge = card.querySelector('.lp-rule-badge');
				if (badge && badge.textContent) return badge.textContent;
			}
			return t('colorLabel');
		}

		function findConflictSelect(targetSel, val) {
			var sels = getColorSelects();
			for (var i = 0; i < sels.length; i++) {
				if (sels[i] !== targetSel && sels[i].value === val) {
					return sels[i];
				}
			}
			return null;
		}

		function firstUnusedColor(excludeSel) {
			var used = {};
			getColorSelects().forEach(function(sel) {
				if (sel !== excludeSel && sel.value) used[sel.value] = true;
			});
			var keys = Object.keys(COLOR_META);
			for (var i = 0; i < keys.length; i++) {
				if (!used[keys[i]]) return keys[i];
			}
			return null;
		}

		function validateUniqueColor(section_id, value) {
			if (!value || !_rootNode) return true;
			var myId = 'widget.cbid.led-ping.' + section_id + '.' + this.option;
			var sels = getColorSelects();
			for (var i = 0; i < sels.length; i++) {
				if (sels[i].id !== myId && sels[i].value === value) {
					return t('dupColorMsg').replace('%1', colorName(value)).replace('%2', getSelectLabel(sels[i]));
				}
			}
			return true;
		}

		o = s.option(form.ListValue, 'off_color', t('offColor'));
		addColorChoices(o);
		o.default = 'blue';
		o.rmempty = false;
		o.validate = validateUniqueColor;

		o = s.option(form.ListValue, 'fail_color', t('failColor'));
		addColorChoices(o);
		o.default = 'blink_red';
		o.rmempty = false;
		o.validate = validateUniqueColor;

		o = s.option(form.ListValue, 'high_color', t('highColor'));
		addColorChoices(o);
		o.default = 'orange';
		o.rmempty = false;
		o.validate = validateUniqueColor;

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
		o.rmempty = false;
		o.validate = validateUniqueColor;

		o = s2.option(form.Value, 'max_ms', t('maxMsLabel'));
		o.datatype = 'uinteger';
		o.default = '200';
		o.rmempty = false;

		var heroCtrl = createHeroCard(statusRaw);

		poll.add(function() {
			return fs.read('/tmp/led-ping.status').catch(function() { return ''; }).then(function(raw) {
				heroCtrl.update(raw);
			});
		}, 5);

		return m.render().then(function(node) {
			_rootNode = node;
			var isRtl = (LANG === 'fa');
			node.setAttribute('dir', isRtl ? 'rtl' : 'ltr');
			node.style.textAlign = isRtl ? 'right' : 'left';
			node.classList.add('lp-wrap');

			var initColKey = ((statusRaw || '').trim().split(/\s+/)[2]) || 'blue';
			var initCol = COLOR_META[initColKey] || COLOR_META.blue;
			node.style.setProperty('--led-hex', initCol.hex);
			node.style.setProperty('--led-ambient', initCol.hex + '44');

			var _syncingColors = false;
			function syncColorSelects() {
				if (_syncingColors) return;
				_syncingColors = true;
				try {
					var sels = getColorSelects();
					sels.forEach(function(sel) {
						if (!sel.dataset.lpInit) {
							if (findConflictSelect(sel, sel.value)) {
								var freeCol = firstUnusedColor(sel);
								if (freeCol) {
									sel.value = freeCol;
								}
							}
							sel.dataset.lpInit = '1';
							sel.dataset.prevVal = sel.value;
						}
					});

					sels.forEach(function(sel) {
						var usedElsewhere = {};
						sels.forEach(function(other) {
							if (other !== sel && other.value) usedElsewhere[other.value] = true;
						});
						for (var i = 0; i < sel.options.length; i++) {
							var opt = sel.options[i];
							var base = colorName(opt.value);
							var wantTxt = usedElsewhere[opt.value] ? (base + t('inUseTag')) : base;
							if (opt.textContent !== wantTxt) {
								opt.textContent = wantTxt;
							}
						}
					});
				} finally {
					_syncingColors = false;
				}
			}

			node.addEventListener('change', function(e) {
				if (_syncingColors) return;
				var sel = e.target;
				if (!sel || sel.tagName !== 'SELECT' || !sel.id || !/\.(off_color|fail_color|high_color|color)$/.test(sel.id)) {
					return;
				}
				var conflict = findConflictSelect(sel, sel.value);
				if (conflict) {
					var badCol = sel.value;
					var prev = sel.dataset.prevVal;
					if (!prev || findConflictSelect(sel, prev)) {
						prev = firstUnusedColor(sel) || prev;
					}
					if (prev) sel.value = prev;
					e.stopPropagation();
					var msg = t('dupColorMsg').replace('%1', colorName(badCol)).replace('%2', getSelectLabel(conflict));
					showToast(msg);
					syncColorSelects();
					return;
				}
				sel.dataset.prevVal = sel.value;
				syncColorSelects();
			}, true);

			function layoutRuleCards() {
				var ruleSec = node.querySelector('#cbi-led-ping-rule');
				if (!ruleSec) return;

				ruleSec.querySelectorAll('.cbi-section-remove').forEach(function(rem) {
					var next = rem.nextElementSibling;
					if (next && next.classList.contains('cbi-section-node')) {
						next.insertBefore(rem, next.firstChild);
					}
				});

				var cards = ruleSec.querySelectorAll('.cbi-section-node');
				cards.forEach(function(card, idx) {
					var wantBadge = t('ruleBadge') + ' ' + (idx + 1);
					var head = card.querySelector('.lp-rule-head');
					var badge;
					if (!head) {
						badge = E('span', { 'class': 'lp-rule-badge' }, wantBadge);
						head = E('div', { 'class': 'lp-rule-head' }, [ badge ]);
						card.insertBefore(head, card.firstChild);
					} else {
						badge = head.querySelector('.lp-rule-badge');
						if (badge && badge.textContent !== wantBadge) badge.textContent = wantBadge;
					}

					var rem = card.querySelector('.cbi-section-remove');
					if (rem && rem.parentNode !== head) {
						head.appendChild(rem);
					}
					if (rem) {
						var delBtn = rem.querySelector('.cbi-button');
						if (delBtn) {
							if (delBtn.tagName === 'INPUT') {
								if (delBtn.value !== t('deleteBtn')) delBtn.value = t('deleteBtn');
							} else if (delBtn.textContent !== t('deleteBtn')) {
								delBtn.textContent = t('deleteBtn');
							}
						}
					}

					var fields = card.querySelector('.lp-rule-fields');
					if (!fields) {
						fields = E('div', { 'class': 'lp-rule-fields' });
						card.appendChild(fields);
					}
					Array.prototype.slice.call(card.children).forEach(function(ch) {
						if (ch.classList && ch.classList.contains('cbi-value')) {
							fields.appendChild(ch);
						}
					});
				});

				syncColorSelects();
			}

			layoutRuleCards();
			var ruleSecEl = node.querySelector('#cbi-led-ping-rule');
			if (ruleSecEl) {
				new MutationObserver(layoutRuleCards).observe(ruleSecEl, { childList: true, subtree: true });
			}

			node.addEventListener('click', function(e) {
				if (e.target && e.target.closest('#cbi-led-ping-rule .cbi-section-create')) {
					if (node.querySelectorAll('#cbi-led-ping-rule .cbi-section-node').length >= 5) {
						e.preventDefault();
						e.stopPropagation();
						e.stopImmediatePropagation();
						alert(t('maxAlert'));
						return false;
					}
				}
			}, true);

			var speedCard = buildSpeedCard();
			var previewCard = buildPreviewCard();
			node.insertBefore(previewCard, node.firstChild);
			node.insertBefore(speedCard, previewCard);
			node.insertBefore(heroCtrl.el, speedCard);
			return node;
		});
	}
});
EOF

# 9. Preserve files across OpenWrt sysupgrade (when "Keep settings" is checked)
for f in /usr/bin/led-ping.sh /usr/bin/led-ping-speedtest.sh /usr/bin/led-ping-preview.sh /usr/bin/led-ping-update.sh /etc/init.d/led-ping /etc/config/led-ping /usr/share/luci/menu.d/luci-app-led-ping.json /usr/share/rpcd/acl.d/luci-app-led-ping.json /www/luci-static/resources/view/led-ping/settings.js; do
    grep -qxF "$f" /etc/sysupgrade.conf 2>/dev/null || echo "$f" >> /etc/sysupgrade.conf
done

# 10. Clear LuCI cache, reload rpcd safely, enable and restart led-ping
rm -rf /tmp/luci-indexcache* /tmp/luci-modulecache 2>/dev/null || true
/etc/init.d/led-ping enable
/etc/init.d/led-ping restart

parent_cmd=$(tr '\0' ' ' < "/proc/${PPID:-0}/cmdline" 2>/dev/null || true)
case "${LED_PING_FROM_WEB:-0}:$parent_cmd" in
    1:*|*update.sh*|*rpcd*)
        (sleep 2; /etc/init.d/rpcd reload 2>/dev/null || true) >/dev/null 2>&1 &
        ;;
    *)
        /etc/init.d/rpcd reload 2>/dev/null || true
        ;;
esac

echo "LED Ping (OpenWrt) v${APP_VER} installed! Refresh LuCI -> Services -> LED Ping."
