inputs@{ config, pkgs, lib, ... }:

let
  my-python-packages = python-packages: with python-packages; [
    # other python packages you want
    python-lsp-server
    numpy
    pillow
    matplotlib
    scipy
    requests
    beautifulsoup4
    pypdf
    # pypdf2
    openai
    pygame

    pyaudio
    speechrecognition
    #pydub
    #sounddevice

    betacode
  ];
  python-with-my-packages = pkgs.python3.withPackages my-python-packages;

  agda-with-my-packages = pkgs.agda.withPackages (p: [ p.standard-library p.cubical ]);
in

{
  # Home Manager needs a bit of information about you and the
  # paths it should manage.
  home.username = "alexander";
  home.homeDirectory = "/home/alexander";

  # This value determines the Home Manager release that your
  # configuration is compatible with. This helps avoid breakage
  # when a new Home Manager release introduces backwards
  # incompatible changes.
  #
  # You can update Home Manager without changing this value. See
  # the Home Manager release notes for a list of state version
  # changes in each release.
  home.stateVersion = "22.05";

  # Let Home Manager install and manage itself.
  programs.home-manager.enable = true;

  imports = [
    ./desktop/newm
    ./desktop/sway
    ./desktop/emacs
    #./desktop/email
    ./desktop/eww
    ./desktop/applications
    # ./zsh.nix

    #./custom/fsautocomplete.nix
    ./custom/snip.nix
    ./custom/audio_changer.nix
  ];

  home.sessionVariables = {
    QT_QPA_PLATFORM="wayland-egl";
  };

  systemd.user.sessionVariables = {
    TYPST_FONT_PATHS = "${config.home.path}/share/fonts";
  };

  xdg.mimeApps = {
    enable = true;
    associations.added = {
      "application/pdf" = [ "org.gnome.Evince.desktop" "sioyek.desktop" ];
      "text/html" = [ "firefox.desktop" ];
      "x-scheme-handler/http" = [ "firefox.desktop" ];
      "x-scheme-handler/https" = [ "firefox.desktop" ];
      "x-scheme-handler/chrome" = [ "firefox.desktop" ];
      "application/x-extension-htm" = [ "firefox.desktop" ];
      "application/x-extension-html" = [ "firefox.desktop" ];
      "application/x-extension-shtml" = [ "firefox.desktop" ];
      "application/xhtml+xml" = [ "firefox.desktop" ];
      "application/x-extension-xhtml" = [ "firefox.desktop" ];
      "application/x-extension-xht" = [ "firefox.desktop" ];
      "image/jpeg" = [ "org.kde.gwenview.desktop" ];
      "image/png" = [ "org.kde.gwenview.desktop" ];
      "image/gif" = [ "org.kde.gwenview.desktop" ];
      "image/bmp" = [ "org.kde.gwenview.desktop" ];
    };
    defaultApplications = {
      "application/pdf" = [ "org.gnome.Evince.desktop" "sioyek.desktop" ];
      "text/html" = [ "firefox.desktop" ];
      "x-scheme-handler/http" = [ "firefox.desktop" ];
      "x-scheme-handler/https" = [ "firefox.desktop" ];
      "x-scheme-handler/chrome" = [ "firefox.desktop" ];
      "application/x-extension-htm" = [ "firefox.desktop" ];
      "application/x-extension-html" = [ "firefox.desktop" ];
      "application/x-extension-shtml" = [ "firefox.desktop" ];
      "application/xhtml+xml" = [ "firefox.desktop" ];
      "application/x-extension-xhtml" = [ "firefox.desktop" ];
      "application/x-extension-xht" = [ "firefox.desktop" ];
      "image/jpeg" = [ "org.kde.gwenview.desktop" ];
      "image/png" = [ "org.kde.gwenview.desktop" ];
      "image/gif" = [ "org.kde.gwenview.desktop" ];
      "image/bmp" = [ "org.kde.gwenview.desktop" ];
    };
  };

  fonts.fontconfig.enable = true;

  home.packages = with pkgs; [
    alacritty
    #emacs
    vlc
    soundfont-fluid
    timidity
    mpv
    yt-dlp
    ffmpeg
    anki
    #syncthingtray
    localsend
    warpd
    sqlite
    sqlitebrowser
    ripgrep
    ripgrep-all
    pinentry-gnome3
    #polkit_gnome
    kdePackages.polkit-kde-agent-1
    imagemagick
    poppler-utils
    graphviz
    jq
    #ydotool
    wtype

    gnome-boxes
    quickemu
    #quickgui
    spice-gtk
    freerdp

    cachix
    home-manager

    #obs-studio
    
    #nyxt

    libreoffice
    hunspellDicts.de_DE
    aspell
    aspellDicts.de
    
    isync
    notmuch

    iperf
    ddcutil
    usbutils

    libappindicator

    vdu_controls

    udiskie
    # jmtpfs
    gparted
    partclone
    psmisc
    qdirstat

    xwayland-satellite
    labwc

    wev

    android-tools

    #jetbrains.rider
    # zed-editor

    #python3
    python-with-my-packages
    julia-bin
    ghc
    agda-with-my-packages
    #dotnet-sdk_8
    #fsautocomplete
    gnumake
    #rnix-lsp
    nil
    nodejs
    openjdk
    #idris2
    haskell-language-server
    cabal-install
    cargo
    rustc
    rust-analyzer
    drm_info

    #dart
    flutter
    android-tools
    android-studio
    #androidPkgs_9_0.platform-tools
    #jdk

    bubblewrap
    socat
    
    # github-copilot-cli
    claude-code
    codex
    ollama
    grok-build
    
    # google-antigravity
    google-chrome
    
    tree-sitter
    tree-sitter-grammars.tree-sitter-typst

    zsh
    fzf
    zsh-powerlevel10k
    moreutils
    bc
    recode
    tree

    emacs-all-the-icons-fonts
    material-design-icons
    #(nerdfonts.override { fonts = ["FiraCode" "DroidSansMono" "Iosevka" "SourceCodePro" "JetBrainsMono" ]; })
    nerd-fonts.fira-code
    nerd-fonts.droid-sans-mono
    nerd-fonts.iosevka
    nerd-fonts.sauce-code-pro
    nerd-fonts.jetbrains-mono
    #iosevka-fixed
    #iosevka-fixed-slab
    (iosevka-bin.override { variant = "SGr-IosevkaFixed"; } )
    (iosevka-bin.override { variant = "SGr-IosevkaFixedCurlySlab"; } )
    # alegreya
    # alegreya-sans
    gyre-fonts
    # libertinus
    xits-math
    vista-fonts
    # stix-two
    dejavu_fonts
    vollkorn
    cm_unicode
    cardo
    google-fonts

    texliveFull
    ghostscript
    # lhs2tex

    meld
    
    sile
    
    calibre
    
    pandoc
    pdftk
    qpdf

    typst
    #typst-lsp
    tinymist
    #typstfmt
    typstyle

    gimp
    darktable
    rapidraw
    hdrmerge
    libheif
    libheif.out
    libopenraw
    kdePackages.kimageformats
    
    lilypond
    
    sioyek
    evince
    #pympress
    kdePackages.okular
    pdfpc

    #xournalpp

    blender
    
    borgbackup
    vorta

    signal-desktop
    threema-desktop

    (pkgs.writeShellScriptBin "rhema-desktop" ''
      exec "${config.home.homeDirectory}/.local/state/rhema/desktop/bin/rhema-desktop" "$@"
    '')
    (pkgs.writeShellScriptBin "rhema" ''
     exec "${config.home.homeDirectory}/.local/state/rhema/desktop/bin/rhema" "$@"
   '')
  ];

  # Use scripts/ship.sh to build
   xdg.desktopEntries.rhema = {
     name = "Rhema";
     genericName = "Bibelstudium";
     exec = "${config.home.homeDirectory}/.local/state/rhema/desktop/bin/rhema-desktop";
     icon = "${config.home.homeDirectory}/.local/state/rhema/desktop/share/icons/hicolor/scalable/apps/org.rhema.research.svg";
     categories = [ "Education" ];
   };
   home.sessionPath = [ "${config.home.homeDirectory}/.local/state/rhema/desktop/bin" ];

  programs.vscode = {
    enable = true;
    profiles.default.extensions = with pkgs.vscode-extensions; with inputs.vscode-marketplace.extensions.${inputs.system}.vscode-marketplace; [
      james-yu.latex-workshop
      #julialang.language-julia
      #ms-dotnettools.csharp
      #ionide.ionide-fsharp
      #bbenoist.nix
      #ms-python.python
      #pkgs.vscode-extensions.github.copilot
      #pkgs.vscode-extensions.github.copilot-chat
      #nvarner.typst-lsp
      myriad-dreamin.tinymist
      #rust-lang.rust-analyzer
      #itdongquoctien.html-inline-style-conversion
      openai.chatgpt

      akamud.vscode-theme-onelight
    ];
  };

  services = {
    kdeconnect = {
      enable = true;
      indicator = true;
    };
    syncthing = {
    #  enable = true;
      tray = {
        enable = true;
        # command = "syncthingtray --wait"; # is now fixed
      };
    };
  };

  systemd.user.services.kdeconnect.Service = {
    Restart = lib.mkOverride 0 "on-failure";
    RestartSec = "3";
  };

  systemd.user.services.kdeconnect-indicator.Service = {
    Restart = lib.mkOverride 0 "on-failure";
    RestartSec = "3";
  };

  # systemd.user.services.syncthingtray.Service = {
  #   Restart = "on-failure";
  #   RestartSec = "10";
  #   ExecStart = lib.mkForce "${pkgs.bash}/bin/bash -c '${pkgs.coreutils}/bin/sleep 5; ${pkgs.syncthingtray}/bin/syncthingtray --wait'";
  # };

  systemd.user.targets.tray = {
    Unit = {
      Description = "Home Manager System Tray";
      Requires = [ "graphical-session-pre.target" ];
    };
  };

  systemd.user.services.polkit-kde-authentication-agent-1 = {
    Unit = {
      #Description = "polkit-gnome-authentication-agent-1";
      Description = "polkit-kde-agent";
      Wants = [ "graphical-session.target" ];
      After = [ "graphical-session.target" ];
    };
    Service = {
      Type = "simple";
      #ExecStart = "${pkgs.polkit_gnome}/libexec/polkit-gnome-authentication-agent-1";
      ExecStart = "${pkgs.kdePackages.polkit-kde-agent-1}/bin/polkit-kde-authentication-agent-1";
      Restart = "on-failure";
      RestartSec = 1;
      TimeoutStopSec = 10;
    };
    Install.WantedBy = [ "graphical-session.target" ];
  };

}
