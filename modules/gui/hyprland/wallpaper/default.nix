{ config
, lib
, pkgs
, ...
}:
let
  # hyprpaper has no rotation of its own, so a timer draws from the pool and
  # pushes the result over IPC. The pool is read from ~/.wallpapers at every
  # run rather than baked in, so a rebuild that changes the set takes effect
  # without restarting anything.
  rotate = pkgs.writeShellApplication {
    name = "rotate-wallpaper";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.findutils
      config.wayland.windowManager.hyprland.package
    ];
    text = ''
      pool="$HOME/.wallpapers"
      state="''${XDG_RUNTIME_DIR:-/tmp}/wallpaper.current"
      current="$(cat "$state" 2>/dev/null || true)"

      # Exclude whatever is on screen now so a small pool does not redraw the
      # same picture; with an empty state file -name "" matches nothing and the
      # whole pool stays eligible. A one-picture pool leaves the first find
      # empty, hence the fallback.
      next="$(find -L "$pool" -maxdepth 1 -type f ! -name "$current" | shuf -n 1)"
      if [ -z "$next" ]; then
        next="$(find -L "$pool" -maxdepth 1 -type f | shuf -n 1)"
      fi
      [ -n "$next" ] || exit 0

      # `wallpaper` is the one request this hyprpaper answers -- preload,
      # unload and reload all come back "invalid hyprpaper request" -- and it
      # loads the file itself. The empty monitor field means every output.
      # At session start this races hyprpaper opening its socket, so retry
      # instead of failing the unit and leaving the default picture up until
      # the next tick.
      for _ in {1..10}; do
        if hyprctl hyprpaper wallpaper ",$next"; then
          printf '%s' "''${next##*/}" > "$state"
          exit 0
        fi
        sleep 1
      done
      exit 1
    '';
  };
in
{
  options = with lib; {
    gui.wallpapers = mkOption {
      type = types.path;
      default = ./wallpapers;
      description = "A directory of wallpapers to rotate through.";
      readOnly = true;
    };

    gui.wallpaperInterval = mkOption {
      type = types.str;
      default = "30m";
      description = "How long a wallpaper stays up, as a systemd time span.";
    };
  };

  config = {
    home.file.background = {
      source = config.gui.wallpapers;
      target = ".wallpapers";
    };

    services.hyprpaper.enable = true;
    services.hyprpaper.settings = {
      # The rotation talks to hyprpaper over IPC, so it has to stay on.
      ipc = "on";
      splash = false;
      wallpaper = {
        monitor = "";
        # Something has to be on screen before the first draw lands; the
        # alphabetically first picture is the one deterministic choice.
        path = "~/.wallpapers/${builtins.head (builtins.attrNames (builtins.readDir config.gui.wallpapers))}";
      };
    };

    systemd.user.services.wallpaper = {
      Unit = {
        Description = "Draw a wallpaper from the pool";
        After = [ "hyprpaper.service" ];
        PartOf = [ "graphical-session.target" ];
      };
      Service = {
        Type = "oneshot";
        ExecStart = "${rotate}/bin/rotate-wallpaper";
      };
      Install.WantedBy = [ "graphical-session.target" ];
    };

    systemd.user.timers.wallpaper = {
      Unit = {
        Description = "Rotate the wallpaper every ${config.gui.wallpaperInterval}";
        PartOf = [ "graphical-session.target" ];
      };
      Timer = {
        # OnUnitActiveSec alone would never fire if the session-start draw
        # failed, so OnActiveSec gives the timer its own schedule too.
        OnActiveSec = config.gui.wallpaperInterval;
        OnUnitActiveSec = config.gui.wallpaperInterval;
        Unit = "wallpaper.service";
      };
      Install.WantedBy = [ "graphical-session.target" ];
    };
  };
}
