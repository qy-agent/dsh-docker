#!/usr/bin/env bash
set -Eeuo pipefail
umask 077

desktop="${DSH_DESKTOP_ENABLED:-0}"
novnc="${DSH_NOVNC_ENABLED:-0}"
resolution="${DSH_DESKTOP_RESOLUTION:-1440x900}"
depth="${DSH_DESKTOP_DEPTH:-24}"
password="${DSH_NOVNC_PASSWORD:-}"
unset DSH_NOVNC_PASSWORD

fail() {
    printf 'dsh-docker: %s\n' "$1" >&2
    exit 1
}

[[ "$desktop" =~ ^[01]$ && "$novnc" =~ ^[01]$ ]] || fail 'Desktop switches must be 0 or 1.'
if [[ "$novnc" == 1 ]]; then
    [[ "$desktop" == 1 ]] || fail 'DSH_NOVNC_ENABLED requires DSH_DESKTOP_ENABLED=1.'
    [[ "$password" =~ ^[a-zA-Z0-9]{8}$ ]] || fail 'DSH_NOVNC_PASSWORD must contain exactly 8 ASCII letters or digits.'
fi

services=()
web_pid=''
password_file=''

shutdown() {
    trap '' TERM INT
    if [[ -n "$web_pid" ]]; then
        kill -TERM "$web_pid" 2>/dev/null || true
        if [[ -S "${AGENT_BROWSER_SOCKET_DIR:-$HOME/.agent-browser}/main.sock" ]]; then
            timeout -k 2 8 agent-browser --session main close >/dev/null || \
                printf 'dsh-docker: could not close the main browser cleanly.\n' >&2
        fi
        wait "$web_pid" 2>/dev/null || true
    fi
    if [[ -n "$password_file" ]]; then
        rm -f -- "$password_file"
    fi
    for (( index=${#services[@]}-1; index>=0; index-- )); do
        kill -TERM "${services[index]}" 2>/dev/null || true
        wait "${services[index]}" 2>/dev/null || true
    done
}

start_service() {
    setsid env -u DEEPSEEK_API_KEY "$@" &
    services+=("$!")
}

wait_ready() {
    for attempt in {1..100}; do
        if "$@" >/dev/null 2>&1; then return; fi
        kill -0 "${services[-1]}" 2>/dev/null || break
        sleep 0.1
    done
    fail "Desktop startup failed waiting for $1."
}

trap shutdown EXIT
trap 'exit 0' TERM INT
if [[ "$desktop" == 1 ]]; then
    [[ "$resolution" =~ ^([1-9][0-9]{2,3})x([1-9][0-9]{2,3})$ ]] \
        && (( BASH_REMATCH[1] <= 4096 && BASH_REMATCH[2] <= 4096 )) \
        || fail 'DSH_DESKTOP_RESOLUTION must be WIDTHxHEIGHT (100 to 4096 each).'
    [[ "$depth" == 16 || "$depth" == 24 ]] || fail 'DSH_DESKTOP_DEPTH must be 16 or 24.'
    export DISPLAY=:99
    export XAUTHORITY=/run/dsh-desktop/Xauthority
    : > "$XAUTHORITY"
    printf 'add %s . %s\n' "$DISPLAY" "$(mcookie)" | xauth -q
    start_service Xvfb "$DISPLAY" -screen 0 "${resolution}x${depth}" -s 0 -nolisten tcp -noreset -auth "$XAUTHORITY"
    wait_ready xdotool getdisplaygeometry
    start_service openbox
    wait_ready wmctrl -m
    hsetroot -cover /etc/xdg/openbox/desktop.svg
    printf 'dsh-docker: Openbox ready on %s (%sx%s).\n' "$DISPLAY" "$resolution" "$depth"
    if [[ "$novnc" == 1 ]]; then
        password_file="$(mktemp /run/dsh-desktop/passwd.XXXXXX)"
        printf '%s\n' "$password" > "$password_file"
        start_service x11vnc -display "$DISPLAY" -localhost -no6 -rfbport 5900 -forever -shared \
            -noremote -quiet -passwdfile "rm:$password_file"
        wait_ready test ! -e "$password_file"
        start_service websockify --web /usr/share/novnc 0.0.0.0:6080 127.0.0.1:5900
        wait_ready curl --noproxy '*' -fsS --max-time 1 http://127.0.0.1:6080/vnc.html
        printf 'dsh-docker: noVNC ready on port 6080 (/vnc.html).\n'
    fi
fi
unset password

for service in "${services[@]}"; do
    kill -0 "$service" 2>/dev/null || fail 'A desktop service failed during startup.'
done
dsh "$@" &
web_pid=$!
status=0
wait -n -p finished || status=$?
[[ "${finished:-}" == "$web_pid" ]] || fail 'A desktop service exited unexpectedly.'
exit "$status"
