#!/usr/bin/env fish
# keep-awake
# Server mode: keep the machine running (no suspend, lid close ignored) so
# user services such as personal-os stay reachable with the screen off or the
# lid closed. Usage: keep-awake.fish [toggle|status|lid-closed|lid-opened]
#
# How it works: a `systemd-inhibit` block on sleep + lid switch, held by a
# `sleep infinity` child. Logind only honors the lid-switch inhibitor for
# processes inside the active session, so this must be launched from sway
# (bindsym), not from a systemd --user unit.
#
# Security invariant (see CLAUDE.md): normally a lid close suspends and
# swayidle's before-sleep locks the session + vault. With suspend inhibited
# that never happens, so `lid-closed` locks the session explicitly.

set -l state_dir $XDG_RUNTIME_DIR/keep-awake
set -l pid_file $state_dir/inhibitor.pid
set -l internal_output eDP-1

function is_active -a pid_file
    test -f $pid_file; and kill -0 (cat $pid_file) 2>/dev/null
end

function refresh_bar
    pkill -RTMIN+9 waybar
end

switch "$argv[1]"
    case toggle ''
        if is_active $pid_file
            kill (cat $pid_file)
            rm -f $pid_file
            notify-send -a "Keep awake" "Keep awake OFF" "Normal power behavior restored (lid close suspends)."
        else
            mkdir -p $state_dir
            setsid systemd-inhibit \
                --what=sleep:handle-lid-switch \
                --who="keep-awake" \
                --why="Server mode: keep user services running" \
                --mode=block \
                sleep infinity >/dev/null 2>&1 &
            echo $last_pid >$pid_file
            disown
            sleep 0.3
            if is_active $pid_file
                notify-send -a "Keep awake" "Keep awake ON" "No suspend; closing the lid locks the session and turns the screen off."
            else
                rm -f $pid_file
                notify-send -a "Keep awake" -u critical "Keep awake failed" "systemd-inhibit could not take the lock."
            end
        end
        refresh_bar

    case status
        # Waybar custom module output (JSON).
        if is_active $pid_file
            echo '{"text": "☕", "tooltip": "Keep awake ON: no suspend, lid close ignored", "class": "active"}'
        else
            echo '{"text": "", "class": "inactive"}'
        end

    case lid-closed
        is_active $pid_file; or exit 0
        swaymsg "output $internal_output power off" >/dev/null
        ~/.config/sway/scripts/lock-session.fish

    case lid-opened
        swaymsg "output $internal_output power on" >/dev/null

    case '*'
        echo "usage: keep-awake.fish [toggle|status|lid-closed|lid-opened]" >&2
        exit 2
end
