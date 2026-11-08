input@{ config, pkgs, ... }:
let 
  confFile = builtins.readFile ./config.py;

  brightness-python = pkgs.python3.withPackages (ps: [ ps.pygobject3 ]);
  brightness-popup = pkgs.stdenvNoCC.mkDerivation {
    pname = "waybar-brightness";
    version = "1.0";
    src = ./waybar/brightness;
    nativeBuildInputs = with pkgs; [ makeWrapper wrapGAppsHook3 gobject-introspection ];
    buildInputs = with pkgs; [ gtk3 gtk-layer-shell ];
    installPhase = ''
      mkdir -p "$out/bin" "$out/lib/waybar-brightness"
      cp *.py "$out/lib/waybar-brightness/"
      makeWrapper ${brightness-python}/bin/python3 "$out/bin/waybar-brightness" \
        --add-flags "$out/lib/waybar-brightness/popup.py" \
        --set WAYBAR_DDCUTIL_LIBRARY "${pkgs.ddcutil}/lib/libddcutil.so.5" \
        --prefix PATH : ${pkgs.lib.makeBinPath [ pkgs.ddcutil pkgs.brightnessctl pkgs.niri ]}
    '';
  };

  systemd-newm = pkgs.writeShellScriptBin "systemd-newm" ''
    systemctl --user import-environment PATH
    dbus-update-activation-environment --systemd PATH
    systemctl --user start newm.service
  '';

  debug-newm = pkgs.writeShellScriptBin "debug-newm" ''
    systemctl --user import-environment PATH
    dbus-update-activation-environment --systemd PATH
    systemctl --user start debug-newm.service
  '';
in
{
  xdg.configFile."newm/config.py".text = confFile;
  xdg.configFile."newm/launcher.py".text = ''
    entries = {
      "firefox": "MOZ_ENABLE_WAYLAND=1 firefox",
      "nautilus": "nautilus",
      "alacritty": "alacritty",
    }

    shortcuts = {
      1: ("Firefox", "MOZ_ENABLE_WAYLAND=1 firefox"),
      2: ("Emacs", "emacs"),
      3: ("Nautilus", "nautilus")
    }
  '';

  xdg.configFile."mako/config".text = ''
    layer=overlay
    background-color=#0D2D2A
    default-timeout=5000
    border-size=0
    border-radius=12
  '';

  xdg.configFile."waybar/config".source = ./waybar/config;
  xdg.configFile."waybar/style.css".source = ./waybar/style.css;
  xdg.configFile."rofi/config.rasi".source = ./rofi.rasi;

  imports = [
    ./swaync
    ./wayland
  ];

  home.packages = with pkgs; [
    #newm
    systemd-newm
    debug-newm
    waybar
    brightness-popup
    wob
    #rofi-wayland
    rofi
    #mako
    #deadd-notification-center
    dunst
    libnotify

    #pywm-fullscreen

    grim
    slurp
    
    wl-clipboard
    cliphist
    
    wdisplays
    wlr-randr

    nautilus
    dconf
    #evolution
    #evolution-ews
    adwaita-icon-theme
    thunar
    tumbler
    thunderbird
    kdePackages.dolphin
    kdePackages.dolphin-plugins
    kdePackages.kio-extras
    krusader

    pavucontrol
    eww

    kdePackages.gwenview

    kdePackages.breeze-icons
    
    sway
    swaybg
    swaylock
  ];

  home.file."wallpaper.jpg".source = ./wallpaper.jpg;

  # Preload monitor discovery; clicking the icon then just shows the window.
  systemd.user.services.waybar-brightness = {
    Unit = {
      Description = "Waybar brightness popup";
      After = [ "graphical-session.target" ];
      PartOf = [ "graphical-session.target" ];
    };
    Service = {
      ExecStart = "${brightness-popup}/bin/waybar-brightness --gapplication-service";
      Restart = "on-failure";
      RestartSec = 3;
    };
    Install.WantedBy = [ "graphical-session.target" ];
  };

  systemd.user.services.newm = {
    Unit = {
      Description = "Newm - Wayland window manager";
      BindsTo = [ "graphical-session.target" ];
      Wants = [ "graphical-session-pre.target" ];
      After = [ "graphical-session-pre.target" ];
      # We explicitly unset PATH here, as we want it to be set by
      # systemctl --user import-environment in startsway
      # environment.PATH = lib.mkForce null;
    };
    Service = {
      Type = "simple";
      ExecStart = ''
      '';
      # ExecStart = ''
      #   ${pkgs.newm}/bin/start-newm
      # '';
      Restart = "on-failure";
      RestartSec = 1;
      TimeoutStopSec = 10;
    };
  };

  systemd.user.services.debug-newm = {
    Unit = {
      Description = "Newm - Wayland window manager - Debug";
      BindsTo = [ "graphical-session.target" ];
      Wants = [ "graphical-session-pre.target" ];
      After = [ "graphical-session-pre.target" ];
      # We explicitly unset PATH here, as we want it to be set by
      # systemctl --user import-environment in startsway
      # environment.PATH = lib.mkForce null;
    };
    Service = {
      Type = "simple";
      ExecStart = ''
      '';
      # ExecStart = ''
      #   ${pkgs.newm}/bin/start-newm -d
      # '';
      Restart = "on-failure";
      RestartSec = 1;
      TimeoutStopSec = 10;
    };
  };

  # dunst
  #services.dunst.enable = true;
  services.dunst.waylandDisplay = "wayland-0";
  services.dunst.settings = {
    global = {
      follow = "mouse";
    };
    logger = {
      summary = "*";
      script = "/home/alexander/.config/eww/Control-Center/scripts/logger.zsh";
    };
  };

  /*systemd.user.services.deadd-notification-center = {
    Unit = {
      Description = "Deadd Notification Center";
      PartOf = [ "graphical-session.target" ];
      #X-Restart-Triggers = [ "${config.xdg.configFile."deadd/deadd.conf".source}" ];
    };
    Service = {
      Type = "dbus";
      BusName = "org.freedesktop.Notifications";
      ExecStart = "${pkgs.deadd-notification-center}/bin/deadd-notification-center";
      Restart = "always";
      RestartSec = "1sec";
    };
    Install.WantedBy = [ "graphical-session.target" ];
  };

  xdg.configFile."deadd/deadd.conf".source = ./deadd/deadd.conf;
  xdg.configFile."deadd/deadd.css".source = ./deadd/style.css;*/
}
