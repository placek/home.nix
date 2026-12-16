{ pkgs
, config
, ...
}:
let
  evenMfact = 0.5;
  wideMfact = config.gui.master.mfact;

  # Hyprland has no "toggle mfact" dispatcher, and the live per-workspace mfact
  # is absent from every hyprctl query -- so keep our own state, keyed by
  # workspace id (mfact is per-workspace; one global value would desync).
  # State lives in XDG_RUNTIME_DIR, so a reboot returns every workspace to
  # wideMfact, matching master.mfact in the generated config.
  mfactToggle = pkgs.writeShellScript "hypr-mfact-toggle" ''
    set -euo pipefail

    even=${toString evenMfact}
    wide=${toString wideMfact}

    ws=$(hyprctl -j activeworkspace | ${pkgs.jq}/bin/jq -r '.id')
    dir=''${XDG_RUNTIME_DIR:-/tmp}/hypr-mfact
    file=$dir/$ws

    current=$(cat "$file" 2>/dev/null || echo "$wide")
    if [ "$current" = "$even" ]; then next=$wide; else next=$even; fi

    hyprctl dispatch layoutmsg "mfact exact $next"

    mkdir -p "$dir"
    printf '%s' "$next" > "$file"
  '';

  # The keypad is the 1189:8890 macro pad, programmed in its own flash (see
  # /srv/data/projects/placek/knob-pad): its three keys send F13-F15, the
  # encoder F16/F17 for turning and F18 for pressing. evdev 183-188 become xkb
  # keycodes 191-196, and they are bound by raw code because xkeyboard-config
  # only maps F13-F24 to keysyms in symbols/fkeys, which `pc` -- and so the pl/us
  # layouts here -- never includes.
  keypadCodes = {
    key1 = 191;
    key2 = 192;
    key3 = 193;
    encoderLeft = 194;
    encoderRight = 195;
    encoderPress = 196;
  };

  hermesClass = "com.nousresearch.hermes";

  # Hyprland binds are global and nothing else claims F13-F18, so the keypad
  # acts on Hermes from wherever you are -- approving a request no longer means
  # first clicking into its window. hermesctl is what makes that honest: it is
  # the app's own control surface, so approve and deny answer the oldest pending
  # request over the gateway's RPC, while next, dictate and the composer
  # commands reach the window through `hyprctl dispatch sendshortcut`, matched
  # by class. None of it needs focus.
  hermesctl = "${config.home.homeDirectory}/.local/bin/hermesctl";

  hermesKeypad = pkgs.writeShellScript "hermes-keypad" ''
    set -euo pipefail

    action=$1
    jq=${pkgs.jq}/bin/jq

    # Answer the pending request; with nothing pending, the key falls through to
    # the composer -- accept sends the draft, reject throws it away. Exit 3 is
    # hermesctl's own "nothing to answer" and the only code allowed to fall
    # through: on a real failure (a gateway mid-restart answers 1) touching the
    # composer would be plain wrong.
    answer_or() {
      local rc=0
      ${hermesctl} "$1" || rc=$?
      if [ "$rc" -eq 0 ]; then exit 0; fi
      if [ "$rc" -ne 3 ]; then exit "$rc"; fi
      exec ${hermesctl} "$2"
    }

    case "$action" in
      reject)  answer_or deny discard-input ;;
      accept)  answer_or approve send-input ;;
      next)    exec ${hermesctl} next ;;
      dictate) exec ${hermesctl} dictate ;;
    esac

    # Only the encoder is left, and it is the one thing that cannot ignore the
    # pointer: a wheel event goes to whatever window sits under the cursor. When
    # the cursor is already on Hermes -- which is the usual case while reading it
    # -- a real wheel through /dev/uinput gives the same fine step a mouse does.
    # When it is not, the knob falls back to hermesctl, a page per detent, which
    # is the finest step it offers. Coarser, but it beats yanking the cursor
    # across the desk mid-sentence, which is what parking it there would do.
    hermes=$(hyprctl -j clients | $jq -r --arg c "${hermesClass}" \
      '[.[] | select(.class == $c)][0] // empty')

    onHermes=no
    if [ -n "$hermes" ]; then
      read -r wx wy ww wh <<< "$(printf '%s' "$hermes" \
        | $jq -r '"\(.at[0]) \(.at[1]) \(.size[0]) \(.size[1])"')"
      read -r cx cy <<< "$(hyprctl -j cursorpos | $jq -r '"\(.x) \(.y)"')"
      if [ "$cx" -ge "$wx" ] && [ "$cy" -ge "$wy" ] \
        && [ "$cx" -lt "$((wx + ww))" ] && [ "$cy" -lt "$((wy + wh))" ]; then
        onHermes=yes
      fi
    fi

    # REL_WHEEL is positive upwards, one notch per step.
    ydotool=${pkgs.ydotool}/bin/ydotool
    export YDOTOOL_SOCKET=''${YDOTOOL_SOCKET:-/run/ydotoold/socket}

    case "$action" in
      scroll-down)
        if [ "$onHermes" = yes ]; then exec $ydotool mousemove -w -- 0 -1; fi
        exec ${hermesctl} scroll down
        ;;
      scroll-up)
        if [ "$onHermes" = yes ]; then exec $ydotool mousemove -w -- 0 1; fi
        exec ${hermesctl} scroll up
        ;;
    esac
  '';
in
{
  config = {
    wayland.windowManager.hyprland.settings = {
      "$mod" = "SUPER";

      binds.pass_mouse_when_bound = false;
      binds.drag_threshold = 10;

      bindm = [
        # Move/Resize floating windows with mouse + SUPER
        "$mod, mouse:272, movewindow"
        "$mod, mouse:273, resizewindow"
      ];
      bind = [
        # FOCUS
        # Windows
        "$mod, h, cyclenext"
        "$mod, l, cyclenext, prev"
        # Workspaces
        "$mod CTRL, h, workspace, r-1"
        "$mod CTRL, l, workspace, r+1"
        # Monitors
        "$mod SHIFT, h, focusmonitor, -1"
        "$mod SHIFT, l, focusmonitor, +1"

        # MOVE
        # Reorder windows
        "$mod, y, swapnext"
        "$mod, o, swapnext, prev"
        # Between workspaces
        "$mod CTRL, y, movetoworkspace, r-1"
        "$mod CTRL, o, movetoworkspace, r+1"
        # Between monitors
        "$mod SHIFT, y, movewindow, mon:-1"
        "$mod SHIFT, o, movewindow, mon:+1"

        # Toggle floating
        "$mod, mouse:274, togglefloating"

        # Shrink/Expand master area
        "$mod, j, layoutmsg, mfact -0.02"
        "$mod, k, layoutmsg, mfact +0.02"
        "$mod, mouse_down, layoutmsg, mfact -0.02"
        "$mod, mouse_up,   layoutmsg, mfact +0.02"
        # Toggle master area between an even 50-50 split and the wide default
        "$mod, t, exec, ${mfactToggle}"
        # Stack windows one under another instead of side by side. Orientation
        # is per-workspace in the master layout, so the rotated screen can sit
        # on `top` while everything else stays on `left`.
        "$mod, v, layoutmsg, orientationcycle left top"

        # Close / Quit
        "$mod, q, killactive"
        "$mod SHIFT, q, exec, hyprctl dispatch exit"

        # Spawn terminal / launcher / pass / clipboard / udisks
        "$mod, Return, exec, ${config.terminalExec}"
        "$mod, space,  exec, ${pkgs.wofi}/bin/wofi --show drun"
        "$mod, b,      exec, ${pkgs.wofi-pass}/bin/wofi-pass"
        "$mod, n,      exec, ${config.services.clipcat.package}/bin/clipcat-menu --finder=custom insert"
        "$mod, m,      exec, ${pkgs.udiskie}/bin/udiskie-mount -a"
        "$mod, M,      exec, ${pkgs.udiskie}/bin/udiskie-umount -a"

        # Notifications: history “pop” (panel) / toggle DND
        "$mod, Escape, exec, ${pkgs.dunst}/bin/dunstctl history-pop"

        # Multimedia
        ", Print, exec, ${pkgs.hyprshot}/bin/hyprshot -m region -o ${config.downloadsDirectory} -c"
        "SHIFT, Print, exec, ${pkgs.hyprshot}/bin/hyprshot -m window -o ${config.downloadsDirectory} -c"
        # Player
        ", XF86AudioPrev,  exec, ${pkgs.playerctl}/bin/playerctl previous"
        ", XF86AudioPlay,  exec, ${pkgs.playerctl}/bin/playerctl play-pause"
        "$mod SHIFT, a,  exec, ${pkgs.playerctl}/bin/playerctl play-pause"
        ", XF86AudioNext,  exec, ${pkgs.playerctl}/bin/playerctl next"
        # Volume via PipeWire
        ", XF86AudioMute,         exec, ${pkgs.wireplumber}/bin/wpctl set-mute @DEFAULT_AUDIO_SINK@ toggle"
        ", XF86AudioLowerVolume,  exec, ${pkgs.wireplumber}/bin/wpctl set-volume @DEFAULT_AUDIO_SINK@ 5%-"
        ", XF86AudioRaiseVolume,  exec, ${pkgs.wireplumber}/bin/wpctl set-volume @DEFAULT_AUDIO_SINK@ 5%+ -l 1.0"

        # Keypad, acted on only while Hermes has focus (see hermesKeypad)
        ", code:${toString keypadCodes.key1}, exec, ${hermesKeypad} reject"
        ", code:${toString keypadCodes.key2}, exec, ${hermesKeypad} next"
        ", code:${toString keypadCodes.key3}, exec, ${hermesKeypad} accept"
        ", code:${toString keypadCodes.encoderLeft},  exec, ${hermesKeypad} scroll-down"
        ", code:${toString keypadCodes.encoderRight}, exec, ${hermesKeypad} scroll-up"
        ", code:${toString keypadCodes.encoderPress}, exec, ${hermesKeypad} dictate"
      ];

      # `composer.dictate` is a toggle, so the encoder press sends it on both
      # edges: down starts dictation, up stops it -- push to talk.
      bindr = [
        ", code:${toString keypadCodes.encoderPress}, exec, ${hermesKeypad} dictate"
      ];

      gesture = [
        # 3-finger swipe: switch workspace in swipe direction
        "3, left,  dispatcher, workspace, r+1"
        "3, right, dispatcher, workspace, r-1"

        # 4-finger swipe: move window to workspace in swipe direction
        "4, left,  dispatcher, movetoworkspace, r+1"
        "4, right, dispatcher, movetoworkspace, r-1"

        # Pinch: resize master area
        "2, pinchin,  dispatcher, layoutmsg, mfact +0.1"
        "2, pinchout, dispatcher, layoutmsg, mfact -0.1"
      ];
    };
  };
}
