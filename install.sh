#!/bin/sh
# OpenWrt VPN LED — Lightweight Real-Ping RGB LED Controller & Modern LuCI UI
# Target: OpenWrt 23.x / 24.x / 25.x (tested on Google WiFi Gale / AC-1304)
# Supports Pol, Passwall / Passwall2, Zirgozar, Xray, sing-box, WireGuard, OpenVPN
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
    echo "VPN LED uninstalled."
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
    uci -q get pol-led.main.off_color >/dev/null || uci set pol-led.main.off_color='blue'
    uci -q get pol-led.main.fail_color >/dev/null || uci set pol-led.main.fail_color='blink_red'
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

# 2. Create main lightweight LED daemon with dynamic multi-color rules
cat << 'EOF' > /usr/bin/pol-led.sh
#!/bin/sh
# Lightweight VPN real-ping LED daemon for OpenWrt

STATUS_FILE="/tmp/pol-led.status"

TEST_URL=$(uci -q get pol-led.main.test_url || echo "http://www.gstatic.com/generate_204")
INTERVAL=$(uci -q get pol-led.main.interval || echo "30")
TIMEOUT=$(uci -q get pol-led.main.timeout || echo "2")
BRIGHTNESS=$(uci -q get pol-led.main.brightness || echo "90")
OFF_COLOR=$(uci -q get pol-led.main.off_color || echo "blue")
FAIL_COLOR=$(uci -q get pol-led.main.fail_color || echo "blink_red")

[ -n "$TEST_URL" ]   || TEST_URL="http://www.gstatic.com/generate_204"
[ -n "$INTERVAL" ]   || INTERVAL=30
[ -n "$TIMEOUT" ]    || TIMEOUT=2
[ -n "$BRIGHTNESS" ] || BRIGHTNESS=90
[ -n "$OFF_COLOR" ]  || OFF_COLOR="blue"
[ -n "$FAIL_COLOR" ] || FAIL_COLOR="blink_red"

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

apply_rgb() {
    r="$1" g="$2" b="$3" blink="$4"

    if [ -n "$MULTI_LED" ]; then
        set_trigger "$MULTI_LED" "none"
        if [ "$r" -eq 0 ] && [ "$g" -eq 0 ] && [ "$b" -eq 0 ]; then
            set_val "$MULTI_LED" 0
            return 0
        fi
        set_val "$MULTI_LED" "$BRIGHTNESS"
        echo "$r $g $b" > "$MULTI_LED/multi_intensity" 2>/dev/null || true
        [ "$blink" = "1" ] && set_trigger "$MULTI_LED" "timer"
        return 0
    fi

    set_trigger "$RED_LED" "none"
    set_trigger "$GREEN_LED" "none"
    set_trigger "$BLUE_LED" "none"

    rv=$((BRIGHTNESS * r / 255))
    gv=$((BRIGHTNESS * g / 255))
    bv=$((BRIGHTNESS * b / 255))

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
    case "$1" in
        green)        apply_rgb 0   255 0   0 ;;
        cyan)         apply_rgb 0   255 255 0 ;;
        blue)         apply_rgb 0   0   255 0 ;;
        purple)       apply_rgb 255 0   255 0 ;;
        yellow)       apply_rgb 255 255 0   0 ;;
        orange)       apply_rgb 255 85  0   0 ;;
        red)          apply_rgb 255 0   0   0 ;;
        white)        apply_rgb 255 255 255 0 ;;
        blink_red)    apply_rgb 255 0   0   1 ;;
        blink_yellow) apply_rgb 255 255 0   1 ;;
        blink_green)  apply_rgb 0   255 0   1 ;;
        blink_blue)   apply_rgb 0   0   255 1 ;;
        off)          apply_rgb 0   0   0   0 ;;
        *)            apply_rgb 0   0   255 0 ;;
    esac
}

port_listening() {
    hex=$(printf '%04X' "$1")
    grep -q ":${hex} .* 0A " /proc/net/tcp /proc/net/tcp6 2>/dev/null
}

is_vpn_active() {
    if port_listening 24801 || port_listening 24800; then
        return 0
    fi
    if pidof xray sing-box v2ray hysteria mihomo clash >/dev/null 2>&1; then
        return 0
    fi
    if ip link show up 2>/dev/null | grep -Eq ': (tun|utun|singtun|wg|pol)[0-9a-zA-Z_-]*:'; then
        return 0
    fi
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
    set_color "$OFF_COLOR"
    echo "disabled 0 $OFF_COLOR" > "$STATUS_FILE"
    exit 0
fi

LAST_STATE=""

while true; do
    if ! is_vpn_active; then
        STATE="off_vpn"
        COLOR="$OFF_COLOR"
        ms=0
    else
        ms=$(measure_ping_ms)
        COLOR=$(pick_color_for_ping "$ms")
        STATE="on_${COLOR}"
    fi

    echo "${STATE} ${ms} ${COLOR}" > "$STATUS_FILE"

    if [ "$STATE" != "$LAST_STATE" ]; then
        set_color "$COLOR"
        LAST_STATE="$STATE"
    fi

    sleep "$INTERVAL"
done
EOF
chmod +x /usr/bin/pol-led.sh

# 3. Create on-demand speed test helper (runs only when user clicks in LuCI)
cat << 'EOF' > /usr/bin/pol-led-speedtest.sh
#!/bin/sh
# On-demand speed test through active VPN proxy (outputs JSON)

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

# 4. Create procd init service with UCI reload trigger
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

# 5. Create LuCI menu registration (Services -> VPN LED)
mkdir -p /usr/share/luci/menu.d /usr/share/rpcd/acl.d /www/luci-static/resources/view/pol-led

cat << 'EOF' > /usr/share/luci/menu.d/luci-app-pol-led.json
{
	"admin/services/pol-led": {
		"title": "VPN LED",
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

# 6. Create rpcd ACL permissions for LuCI
cat << 'EOF' > /usr/share/rpcd/acl.d/luci-app-pol-led.json
{
	"luci-app-pol-led": {
		"description": "Grant access to VPN LED settings, status and speed test",
		"read": {
			"uci": [ "pol-led" ],
			"file": {
				"/tmp/pol-led.status": [ "read" ],
				"/usr/bin/pol-led-speedtest.sh": [ "exec" ]
			}
		},
		"write": {
			"uci": [ "pol-led" ]
		}
	}
}
EOF

# 7. Create modern, lightweight RTL LuCI view with blinking LED indicator
cat << 'EOF' > /www/luci-static/resources/view/pol-led/settings.js
'use strict';
'require view';
'require form';
'require fs';
'require poll';

var COLOR_META = {
	green:        { hex: '#16a34a', label: 'سبز',          blink: false },
	cyan:         { hex: '#06b6d4', label: 'فیروزه‌ای',    blink: false },
	blue:         { hex: '#2563eb', label: 'آبی',          blink: false },
	purple:       { hex: '#9333ea', label: 'بنفش',         blink: false },
	yellow:       { hex: '#eab308', label: 'زرد',          blink: false },
	orange:       { hex: '#f97316', label: 'نارنجی',       blink: false },
	red:          { hex: '#dc2626', label: 'قرمز',         blink: false },
	white:        { hex: '#cbd5e1', label: 'سفید',         blink: false },
	blink_red:    { hex: '#ef4444', label: 'قرمز چشمک‌زن', blink: true  },
	blink_yellow: { hex: '#eab308', label: 'زرد چشمک‌زن',  blink: true  },
	blink_green:  { hex: '#22c55e', label: 'سبز چشمک‌زن',  blink: true  },
	blink_blue:   { hex: '#3b82f6', label: 'آبی چشمک‌زن',  blink: true  },
	off:          { hex: '#475569', label: 'خاموش',        blink: false }
};

function addColorChoices(opt) {
	Object.keys(COLOR_META).forEach(function(key) {
		opt.value(key, COLOR_META[key].label);
	});
}

function injectTheme() {
	if (document.getElementById('vpn-led-theme')) return;
	document.head.appendChild(E('style', { 'id': 'vpn-led-theme' }, [
		'@keyframes vpnLedBlink { 0%, 100% { opacity: 1; transform: scale(1); } 50% { opacity: 0.12; transform: scale(0.84); } }',
		'@keyframes vpnLedPulse { 0%, 100% { box-shadow: 0 0 0 0 var(--led-glow), 0 0 14px var(--led-hex); } 50% { box-shadow: 0 0 0 8px transparent, 0 0 22px var(--led-hex); } }',
		'.vpn-led-wrap { max-width: 820px; margin: 0 auto; }',
		'.vpn-led-hero { display: flex; flex-wrap: wrap; align-items: center; justify-content: space-between; gap: 12px; padding: 14px 16px; margin-bottom: 12px; border-radius: 14px; border: 1px solid var(--led-border); background: linear-gradient(135deg, var(--led-tint), rgba(127,127,127,0.05)); backdrop-filter: blur(6px); }',
		'.vpn-led-hero-main { display: flex; align-items: center; gap: 12px; }',
		'.vpn-led-orb { width: 18px; height: 18px; border-radius: 50%; flex-shrink: 0; background: var(--led-hex); box-shadow: 0 0 12px var(--led-hex); }',
		'.vpn-led-orb.is-blinking { animation: vpnLedBlink 0.9s ease-in-out infinite; }',
		'.vpn-led-orb.is-solid { animation: vpnLedPulse 2.6s ease-in-out infinite; }',
		'.vpn-led-title { font-weight: 700; font-size: 14px; }',
		'.vpn-led-sub { font-size: 12px; opacity: 0.78; margin-top: 2px; }',
		'.vpn-led-pill { padding: 4px 11px; border-radius: 999px; font-size: 12px; font-weight: 700; background: var(--led-tint); border: 1px solid var(--led-border); color: var(--led-hex); direction: ltr; }',
		'.vpn-led-speed { display: flex; flex-wrap: wrap; align-items: center; justify-content: space-between; gap: 12px; padding: 12px 16px; margin-bottom: 16px; border-radius: 14px; border: 1px solid rgba(127,127,127,0.22); background: rgba(127,127,127,0.05); }',
		'.vpn-led-metrics { display: flex; flex-wrap: wrap; gap: 8px; flex: 1; }',
		'.vpn-led-metric { display: inline-flex; align-items: center; gap: 6px; padding: 5px 10px; border-radius: 10px; background: rgba(127,127,127,0.08); font-size: 12.5px; font-weight: 600; }',
		'.vpn-led-btn { padding: 7px 16px !important; border-radius: 10px !important; font-weight: 600 !important; border: none !important; color: #fff !important; background: linear-gradient(135deg, #2563eb, #4f46e5) !important; box-shadow: 0 2px 8px rgba(37,99,235,0.28); cursor: pointer; }',
		'.vpn-led-btn:disabled { opacity: 0.6; cursor: wait; }',
		'#cbi-pol-led-main, #cbi-pol-led-rule { border-radius: 14px; padding: 14px; margin-bottom: 14px; border: 1px solid rgba(127,127,127,0.18); background: rgba(127,127,127,0.03); }',
		'#cbi-pol-led-rule .cbi-section-node { position: relative; border: 1px solid rgba(127,127,127,0.24); border-radius: 12px; padding: 14px 14px 6px; margin-bottom: 10px; background: rgba(127,127,127,0.04); }',
		'#cbi-pol-led-rule .cbi-section-remove { position: absolute; top: 10px; left: 10px; margin: 0; padding: 0; z-index: 5; }',
		'#cbi-pol-led-rule .cbi-section-remove .cbi-button { padding: 3px 10px; font-size: 12px; border-radius: 8px; color: #dc2626; border: 1px solid rgba(220,38,38,0.4); background: rgba(220,38,38,0.08); }',
		'#cbi-pol-led-rule .cbi-value-title { width: auto; min-width: 130px; text-align: right; }',
		'@media (min-width: 640px) { #cbi-pol-led-rule .cbi-section-node { display: grid; grid-template-columns: 1fr 1fr; gap: 12px; padding-left: 84px; } #cbi-pol-led-rule .cbi-value { margin-bottom: 0; } }'
	].join('\n')));
}

function renderStatus(raw) {
	var parts = (raw || '').trim().split(/\s+/);
	var state = parts[0] || 'unknown';
	var ms = parseInt(parts[1], 10);
	var colKey = parts[2] || 'blue';
	var col = COLOR_META[colKey] || { hex: '#64748b', label: 'نامشخص', blink: false };

	var title = 'در حال بررسی وضعیت...';
	var sub = 'اتصال به سرویس پایش چراغ';
	var pill = '---';

	if (state === 'off_vpn') {
		title = col.label + ' — وی‌پی‌ان خاموش است';
		sub = 'حالت پیش‌فرض روتر';
		pill = 'OFF';
	} else if (state === 'disabled') {
		title = col.label + ' — سرویس غیرفعال است';
		sub = 'کنترل خودکار چراغ متوقف شده';
		pill = 'OFF';
	} else if (state.indexOf('on_') === 0) {
		if (!isNaN(ms) && ms > 0 && ms < 9999) {
			title = 'رنگ فعال: ' + col.label;
			sub = col.blink ? 'هشدار وضعیت — چشمک‌زن فعال' : 'اتصال وی‌پی‌ان برقرار است';
			pill = ms + ' ms';
		} else {
			title = col.label + ' — قطعی یا تأخیر بسیار بالا';
			sub = 'پاسخی از تونل دریافت نشد';
			pill = 'TIMEOUT';
		}
	}

	var orbCls = 'vpn-led-orb ' + (col.blink ? 'is-blinking' : (colKey === 'off' ? '' : 'is-solid'));

	return E('div', {
		'id': 'pol-led-status-box',
		'class': 'vpn-led-hero',
		'style': '--led-hex:' + col.hex + ';--led-glow:' + col.hex + '55;--led-border:' + col.hex + '44;--led-tint:' + col.hex + '14;'
	}, [
		E('div', { 'class': 'vpn-led-hero-main' }, [
			E('span', { 'class': orbCls }),
			E('div', {}, [
				E('div', { 'class': 'vpn-led-title' }, title),
				E('div', { 'class': 'vpn-led-sub' }, sub)
			])
		]),
		E('span', { 'class': 'vpn-led-pill' }, pill)
	]);
}

function buildSpeedTestBox() {
	var resultEl = E('div', { 'id': 'pol-led-speed-result', 'class': 'vpn-led-metrics' },
		E('span', { 'style': 'font-size:12.5px;opacity:0.8;' }, 'برای سنجش سرعت واقعی تونل روی دکمه بزنید.')
	);

	var btn = E('button', {
		'type': 'button',
		'class': 'cbi-button vpn-led-btn',
		'click': function() {
			btn.disabled = true;
			btn.textContent = 'در حال تست...';
			resultEl.innerHTML = '';
			resultEl.appendChild(E('span', { 'style': 'font-size:12.5px;opacity:0.85;' }, 'در حال اندازه‌گیری پینگ، دانلود و آپلود...'));

			fs.exec('/usr/bin/pol-led-speedtest.sh').then(function(res) {
				btn.disabled = false;
				btn.textContent = 'تست سرعت';
				if (!res || res.code !== 0 || !res.stdout) {
					resultEl.textContent = 'خطا در اجرای تست سرعت.';
					return;
				}
				try {
					var data = JSON.parse(res.stdout);
					if (data.error) {
						resultEl.textContent = 'خطا: ' + data.error;
						return;
					}
					resultEl.innerHTML = '';
					resultEl.appendChild(E('span', { 'class': 'vpn-led-metric' }, 'پینگ: ' + data.ping + ' ms'));
					resultEl.appendChild(E('span', { 'class': 'vpn-led-metric', 'style': 'color:#16a34a;' }, 'دانلود: ' + data.download + ' Mbps'));
					resultEl.appendChild(E('span', { 'class': 'vpn-led-metric', 'style': 'color:#2563eb;' }, 'آپلود: ' + data.upload + ' Mbps'));
				} catch (e) {
					resultEl.textContent = 'خطا در خواندن نتیجه تست.';
				}
			}).catch(function() {
				btn.disabled = false;
				btn.textContent = 'تست سرعت';
				resultEl.textContent = 'خطا در ارتباط با روتر.';
			});
		}
	}, 'تست سرعت');

	return E('div', { 'id': 'pol-led-speed-box', 'class': 'vpn-led-speed' }, [ resultEl, btn ]);
}

return view.extend({
	load: function() {
		return fs.read('/tmp/pol-led.status').catch(function() { return ''; });
	},

	render: function(statusRaw) {
		var m, s, s2, o;

		injectTheme();

		m = new form.Map('pol-led', 'چراغ وضعیت وی‌پی‌ان (VPN LED)',
			'کنترل خودکار رنگ ال‌ای‌دی روتر بر اساس پینگ واقعی سرویس‌های پُل، پس‌وال، زیرگذر و سایر وی‌پی‌ان‌ها.');

		s = m.section(form.NamedSection, 'main', 'settings', 'تنظیمات اصلی');
		s.anonymous = true;
		s.addremove = false;

		o = s.option(form.Flag, 'enabled', 'فعال‌سازی سرویس');
		o.default = '1';
		o.rmempty = false;

		o = s.option(form.Value, 'brightness', 'شدت نور چراغ (1 تا 255)');
		o.datatype = 'range(1,255)';
		o.default = '90';
		o.rmempty = false;

		o = s.option(form.Value, 'interval', 'بازه زمانی بررسی (ثانیه)');
		o.datatype = 'range(3,300)';
		o.default = '30';
		o.rmempty = false;

		o = s.option(form.ListValue, 'off_color', 'رنگ وقتی وی‌پی‌ان خاموش است');
		addColorChoices(o);
		o.default = 'blue';

		o = s.option(form.ListValue, 'fail_color', 'رنگ در قطعی یا بالاتر از آخرین سقف');
		addColorChoices(o);
		o.default = 'blink_red';

		o = s.option(form.Value, 'test_url', 'نشانی تست پینگ');
		o.default = 'http://www.gstatic.com/generate_204';
		o.rmempty = false;

		s2 = m.section(form.TypedSection, 'rule', 'بازه رنگ‌های پینگ (حداکثر ۵ سطر)',
			'برای هر سطر، اول رنگ و زیر آن سقف پینگ (میلی‌ثانیه) را مشخص کنید. با دکمه افزودن می‌توانید تا ۵ بازه دلخواه بسازید.');
		s2.anonymous = true;
		s2.addremove = true;
		s2.maxrows = 5;
		s2.addbtntitle = '+ افزودن رنگ و سقف جدید';

		o = s2.option(form.ListValue, 'color', 'رنگ چراغ');
		addColorChoices(o);
		o.default = 'green';

		o = s2.option(form.Value, 'max_ms', 'سقف پینگ (میلی‌ثانیه)');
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
			node.setAttribute('dir', 'rtl');
			node.style.textAlign = 'right';
			node.classList.add('vpn-led-wrap');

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
						alert('حداکثر ۵ سطر رنگ می‌توانید اضافه کنید.');
						return false;
					}
				}
			}, true);

			var box = renderStatus(statusRaw);
			var speedBox = buildSpeedTestBox();
			if (node.firstChild) {
				node.insertBefore(speedBox, node.firstChild.nextSibling);
				node.insertBefore(box, speedBox);
			} else {
				node.appendChild(box);
				node.appendChild(speedBox);
			}
			return node;
		});
	}
});
EOF

# 8. Preserve files across OpenWrt sysupgrade (when "Keep settings" is checked)
for f in /usr/bin/pol-led.sh /usr/bin/pol-led-speedtest.sh /etc/init.d/pol-led /etc/config/pol-led /usr/share/luci/menu.d/luci-app-pol-led.json /usr/share/rpcd/acl.d/luci-app-pol-led.json /www/luci-static/resources/view/pol-led/settings.js; do
    grep -qxF "$f" /etc/sysupgrade.conf 2>/dev/null || echo "$f" >> /etc/sysupgrade.conf
done

# 9. Clear LuCI cache, reload rpcd, enable and restart pol-led
rm -rf /tmp/luci-indexcache* /tmp/luci-modulecache 2>/dev/null || true
/etc/init.d/rpcd reload 2>/dev/null || true
/etc/init.d/pol-led enable
/etc/init.d/pol-led restart

echo "OpenWrt VPN LED installed! Refresh LuCI -> Services -> VPN LED."
