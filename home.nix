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

  # PhotoQt bringt selbst keinen HEIC-Decoder mit: KDE-Qt-Imageformat-Plugins
  # (kimg_heif, kimg_avif, kimg_jxl, ...) per Wrapper in den Plugin-Pfad legen.
  photoqt-with-kimageformats = pkgs.symlinkJoin {
    name = "photoqt-with-kimageformats-${pkgs.photoqt.version}";
    paths = [ pkgs.photoqt ];
    nativeBuildInputs = [ pkgs.makeWrapper ];
    postBuild = ''
      wrapProgram $out/bin/photoqt \
        --prefix QT_PLUGIN_PATH : ${pkgs.kdePackages.kimageformats}/${pkgs.qt6.qtbase.qtPluginPrefix}
    '';
  };

  # Bildformate, die PhotoQt standardmäßig öffnen soll
  imageMimeTypes = [
    "image/jpeg" "image/png" "image/gif" "image/bmp" "image/x-bmp" "image/webp"
    "image/tiff" "image/heif" "image/heic" "image/avif" "image/jxl" "image/jp2"
    "image/x-icon" "image/vnd.microsoft.icon" "image/x-tga" "image/x-portable-anymap"
    "image/x-portable-bitmap" "image/x-portable-graymap" "image/x-portable-pixmap"
  ];

  # Alle RAW-Formate (Unterklassen von image/x-dcraw in shared-mime-info)
  rawMimeTypes = [
    "image/x-dcraw" "image/x-adobe-dng"
    "image/x-canon-cr2" "image/x-canon-cr3" "image/x-canon-crw"
    "image/x-nikon-nef" "image/x-nikon-nrw"
    "image/x-sony-arw" "image/x-sony-sr2" "image/x-sony-srf"
    "image/x-fuji-raf" "image/x-olympus-orf" "image/x-pentax-pef"
    "image/x-panasonic-rw" "image/x-panasonic-rw2" "image/x-samsung-srw"
    "image/x-sigma-x3f" "image/x-minolta-mrw" "image/x-minolta-mdc"
    "image/x-kodak-dcr" "image/x-kodak-k25" "image/x-kodak-kdc"
    "image/x-epson-erf" "image/x-hasselblad-3fr" "image/x-hasselblad-fff"
    "image/x-leaf-mos" "image/x-mamiya-mef" "image/x-phaseone-iiq" "image/x-sinar-sti"
  ];

  # Thumbnailer für RAW-Dateien (Nautilus): nimmt das eingebettete JPEG-Preview
  # (schnell), sonst wird die Datei per ImageMagick/libraw komplett dekodiert.
  raw-thumbnailer = pkgs.writeShellApplication {
    name = "raw-thumbnailer";
    runtimeInputs = [ pkgs.exiftool pkgs.imagemagick ];
    text = ''
      size="$1"; in="$2"; out="$3"
      # EXIF-Orientierung der RAW-Datei auf das (unrotierte) Preview anwenden
      case "$(exiftool -n -s3 -Orientation "$in" 2>/dev/null || true)" in
        2) o=TopRight ;; 3) o=BottomRight ;; 4) o=BottomLeft ;;
        5) o=LeftTop ;; 6) o=RightTop ;; 7) o=RightBottom ;; 8) o=LeftBottom ;;
        *) o=TopLeft ;;
      esac
      for tag in PreviewImage JpgFromRaw ThumbnailImage; do
        if exiftool -b -"$tag" "$in" 2>/dev/null \
           | magick - -orient "$o" -auto-orient -thumbnail "''${size}x''${size}" "png:$out" 2>/dev/null; then
          exit 0
        fi
      done
      exec magick "''${in}[0]" -auto-orient -thumbnail "''${size}x''${size}" "png:$out"
    '';
  };

  # heif-thumbnailer nimmt das kleinste eingebettete Vorschaubild; bei Sony-.HIF
  # (160x120) kann libheif das nicht dekodieren. Dann aus dem Hauptbild rendern (-p).
  heif-thumbnailer-robust = pkgs.writeShellApplication {
    name = "heif-thumbnailer-robust";
    runtimeInputs = [ pkgs.libheif ];
    text = ''
      size="$1"; in="$2"; out="$3"
      heif-thumbnailer -s "$size" "$in" "$out" 2>/dev/null \
        || exec heif-thumbnailer -p -s "$size" "$in" "$out"
    '';
  };

  # Default-Anwendungen für eine Liste von MIME-Typen
  defaultsFor = app: types: lib.genAttrs types (_: [ app ]);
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
    }
    // defaultsFor "org.photoqt.PhotoQt.desktop" imageMimeTypes
    // defaultsFor "RapidRAW.desktop" rawMimeTypes;
  };

  # Der mitgelieferte RapidRAW.desktop hat weder MimeType noch %F (RapidRAW
  # versteht Dateien als Argumente aber): gleichnamig überschreiben.
  xdg.desktopEntries.RapidRAW = {
    name = "RapidRAW";
    comment = "GPU-accelerated RAW image editor";
    exec = "rapidraw %F";
    icon = "rapidraw";
    terminal = false;
    categories = [ "Graphics" "Photography" ];
    mimeType = rawMimeTypes;
    settings.StartupWMClass = "rapidraw";
  };

  # Vorschaubilder für HEIC/HEIF/HIF (inkl. Sony-.HIF) in Nautilus
  xdg.dataFile."thumbnailers/heif.thumbnailer".text = ''
    [Thumbnailer Entry]
    TryExec=${lib.getExe heif-thumbnailer-robust}
    Exec=${lib.getExe heif-thumbnailer-robust} %s %i %o
    MimeType=image/heif;image/heic;image/avif;
  '';

  # Vorschaubilder für RAW-Dateien in Nautilus
  xdg.dataFile."thumbnailers/raw.thumbnailer".text = ''
    [Thumbnailer Entry]
    TryExec=${lib.getExe raw-thumbnailer}
    Exec=${lib.getExe raw-thumbnailer} %s %i %o
    MimeType=${lib.concatStringsSep ";" rawMimeTypes};
  '';

  # Nautilus erzeugt standardmäßig nur für Dateien bis 50 MB Vorschaubilder;
  # die RAWs der A7CII liegen meist knapp darüber/darunter.
  dconf.settings."org/gnome/nautilus/preferences".thumbnail-limit = lib.hm.gvariant.mkUint64 300;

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
    photoqt-with-kimageformats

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

    github-cli
    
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
    # libheif.out nicht installieren: dessen heif.thumbnailer scheitert an Sony-.HIF
    # (siehe heif-thumbnailer-robust oben)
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
