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

  # Every entry can be chosen by its underlined first letter.
  power-menu = pkgs.writeShellApplication {
    name = "power-menu";
    runtimeInputs = with pkgs; [ rofi swaylock libnotify niri ];
    text = ''
      menu() {
        rofi -dmenu -markup-rows -format i -no-custom "$@" \
          -theme-str 'window { width: 320px; } inputbar { enabled: false; }' || true
      }

      # Returns success only if "Ja" was chosen; "Nein" is preselected.
      confirm() {
        [ "$(printf '%s\n' '<u>N</u>ein' '<u>J</u>a' |
          menu -mesg "$1" -kb-select-1 n -kb-select-2 j)" = 1 ]
      }

      # -f returns once the screen is locked, so nothing shows on wake-up.
      lock_then() {
        if swaylock -f; then
          systemctl "$1"
        else
          notify-send -u critical "Abgebrochen" "Der Bildschirm konnte nicht gesperrt werden."
        fi
      }

      choice=$(printf '%s\n' \
        '<span color="#73c291">󰌾</span>  <u>S</u>perren' \
        '<span color="#74bee9">󰍹</span>  <u>M</u>onitore aus' \
        '<span color="#f1cf8a">󰒲</span>  <u>B</u>ereitschaft' \
        '<span color="#74bee9">󰜗</span>  <u>R</u>uhezustand' \
        '󰜉  <u>N</u>eustart' \
        '󰐥  <u>A</u>usschalten' |
        menu -u 4,5 \
          -kb-select-1 s -kb-select-2 m -kb-select-3 b \
          -kb-select-4 r -kb-select-5 n -kb-select-6 a)

      case "$choice" in
        0) swaylock -f ;;
        1) niri msg action power-off-monitors ;;
        2) lock_then suspend ;;
        3) lock_then hibernate ;;
        4) if confirm "Wirklich neu starten?"; then systemctl reboot; fi ;;
        5) if confirm "Wirklich ausschalten?"; then systemctl poweroff; fi ;;
      esac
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
    power-menu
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

  # Idling only turns the monitors off; the screen is locked before sleep, which
  # includes closing the lid (unless external monitors are connected).
  # The eye in waybar (idle_inhibitor) suppresses the timeout, not the lock.
  services.swayidle = {
    enable = true;
    timeouts = [
      {
        timeout = 30 * 60;
        command = "${pkgs.niri}/bin/niri msg action power-off-monitors";
        resumeCommand = "${pkgs.niri}/bin/niri msg action power-on-monitors";
      }
    ];
    # Fails harmlessly if the power menu has already locked the screen.
    events.before-sleep = "${pkgs.swaylock}/bin/swaylock -f";
  };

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
