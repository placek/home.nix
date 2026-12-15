{ config
, lib
, pkgs
, ...
}:
{
  imports = [
    ./wallpaper
    ./waybar
    ./wofi
    ./bindings.nix
    ./cursor.nix
  ];

  options = with lib; {
    gui.border.size = mkOption {
      type = types.int;
      default = 4;
      description = "A border size.";
    };

    gui.border.radius = mkOption {
      type = types.int;
      default = 6;
      description = "A border radius size.";
    };

    gui.master.mfact = mkOption {
      type = types.float;
      default = 0.66;
      description = "Master area ratio; the wide half of the mfact toggle.";
    };
  };

  config = {
    home.packages = with pkgs; [ wl-clipboard ];

    # Start services/utilities on session start
    wayland.windowManager.hyprland = {
      enable = true;
      configType = "hyprlang";
      xwayland.enable = true;

      settings = {
        general.gaps_in = config.gui.border.size;
        general.gaps_out = config.gui.border.size * 2;
        general.border_size = config.gui.border.size;
        general."col.active_border" = "rgb(${lib.removePrefix "#" config.gui.theme.base0B})";
        general."col.inactive_border" = "rgb(${lib.removePrefix "#" config.gui.theme.base08})";
        general.layout = "master";
        decoration.rounding = config.gui.border.radius;
        decoration.active_opacity = 1.0;
        decoration.inactive_opacity = 0.9;
        animations.enabled = true;
        input.follow_mouse = 1;
        input.kb_layout = "pl,us";
        # Touchpad: no tap-to-click, slightly faster cursor (mouse unaffected),
        # natural (reversed) two-finger scrolling
        device = [
          {
            name = "protoarc-t1-plus-touchpad";
            tap-to-click = false;
            sensitivity = 0.3;
            natural_scroll = true;
          }
        ];
        master.new_status = "master";
        master.new_on_top = true;
        master.orientation = "left";
        master.mfact = config.gui.master.mfact;
        # DP-1 stands on its side, turned clockwise, so its output is rotated to
        # match -- transform 1 is the one that comes out upright here, 3 renders
        # it upside down. Rotating makes the logical size 1080x1920, so DP-2
        # drops 420px to sit centred against its tall neighbour instead of
        # aligned to the top (y=0 would align their top edges, y=840 the bottom).
        monitor = [
          "DP-2,1920x1080@60,0x420,1"
          "DP-1,1920x1080@60,1920x0,1,transform,1"
        ];
        workspace = [
          "1, monitor:DP-2"
          "2, monitor:DP-2"
          "3, monitor:DP-2"
        ];

        windowrule = [
          "tile 1, match:class ^(kitty)$"

          # Dwarf Fortress 0.47 is an SDL 1.2 game, and nixpkgs now reaches it
          # through two stacked shims: SDL_compat (1.2 -> 2) on top of
          # sdl2-compat (2 -> 3) on top of SDL3. Tiling the window makes the
          # compositor resize it away from the grid the game asked for, and the
          # texture rebuild that follows corrupts the heap somewhere in that
          # chain -- the game dies on SIGSEGV or SIGABRT within seconds, at a
          # different malloc assertion each run. Floating it lets the game keep
          # the 1440x480 it derives from WINDOWEDX/WINDOWEDY, so the resize path
          # never runs. DF 50 is class `dwarfort`, is native Wayland and is
          # unaffected.
          "float 1, match:class ^(Dwarf_Fortress)$"
        ];

        exec-once = [
          "${pkgs.wayvnc}/bin/wayvnc 0.0.0.0 5900"
        ];
      };
    };
  };
}
