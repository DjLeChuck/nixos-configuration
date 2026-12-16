{
  config,
  pkgs,
  osConfig,
  toggl-redmine,
  direnv-ide-shim,
  claude-sync,
  openvpn3-switcher,
  self,
  ...
}:

let
  variables = import ./variables.nix;
  gnomeExtensionNames = import ./gnome-extension-names.nix;
  privateToolsEnabled = variables.privateTools.enable;

  gitGlobalIgnores = [
    ".idea/"
    ".intellijPlatform/"
    "**/_akkalia.yaml"
    "**/.claude/settings.local.json"
    ".direnv/"
    ".claude/feature-**"
  ];
  # core.excludesFile patterns are always anchored at the repo root, never at
  # an absolute filesystem path, so scoping to /srv/development needs a gitdir
  # includeIf (below) pointing at this separate, superset ignore file.
  gitDevelopmentIgnoreFile = pkgs.writeText "gitignore-development" (
    pkgs.lib.concatMapStrings (pattern: pattern + "\n") gitGlobalIgnores
  );

  # Removes the .direnv/ directory of projects left untouched for a while.
  # nh clean is told to skip direnv gcroots (--no-direnv) because it judges
  # them by the symlink mtime, which only changes when the shell is rebuilt and
  # not when the project is used: it would drop the shell of an active project.
  # Here, activity is the newest of the last commit date and the mtime of the
  # git index/HEAD/reflog (checkouts, pulls, status) and of the flake files.
  # Once .direnv/ is gone its gcroots dangle, and the next nh clean / nix GC
  # reclaims the shell from /nix/store; direnv rebuilds it on the next cd.
  # Run `direnv-prune` by hand with DRY_RUN=1 to preview what would go.
  direnvPrune = pkgs.writeShellApplication {
    name = "direnv-prune";
    runtimeInputs = with pkgs; [
      coreutils
      findutils
      git
    ];
    text = ''
      root="''${DIRENV_PRUNE_ROOT:-/srv/development}"
      max_age_days="''${DIRENV_PRUNE_DAYS:-30}"
      dry_run="''${DRY_RUN:-0}"

      now=$(date +%s)

      last_activity() {
        local dir=$1 latest=0 ts f

        ts=$(git -C "$dir" log -1 --format=%ct 2>/dev/null || true)
        if [ -n "$ts" ] && [ "$ts" -gt "$latest" ]; then
          latest=$ts
        fi

        for f in .git/index .git/HEAD .git/logs/HEAD .envrc flake.nix flake.lock; do
          if [ -e "$dir/$f" ]; then
            ts=$(stat -c %Y "$dir/$f")
            if [ "$ts" -gt "$latest" ]; then
              latest=$ts
            fi
          fi
        done

        echo "$latest"
      }

      while IFS= read -r -d "" envdir; do
        project=$(dirname "$envdir")
        last=$(last_activity "$project")

        if [ "$last" -eq 0 ]; then
          echo "skip (no activity signal): $project"
          continue
        fi

        age_days=$(((now - last) / 86400))
        if [ "$age_days" -le "$max_age_days" ]; then
          continue
        fi

        if [ "$dry_run" = 1 ]; then
          echo "would remove $envdir (inactive for $age_days days)"
        else
          echo "removing $envdir (inactive for $age_days days)"
          rm -rf -- "$envdir"
        fi
      done < <(find "$root" -maxdepth 5 \
        \( -name node_modules -prune \) -o \
        \( -type d -name .direnv -print0 -prune \))
    '';
  };

in
{
  imports = [
    direnv-ide-shim.homeModules.phpstorm-url-handler
    claude-sync.homeManagerModules.default
  ];

  # Opens phpstorm:// links (Symfony profiler, Whoops…) in PhpStorm. The module
  # brings its own .desktop entry, MIME association and mimeinfo.cache refresh.
  programs.phpstorm-url-handler.enable = true;

  home.stateVersion = "26.05";

  home.packages =
    with pkgs;
    [
      direnvPrune
      bitwarden-desktop
      bitwarden-cli
      brave
      gawk
      gimp
      gitflow
      glab
      goland
      phpstorm
      jpegoptim
      jq
      k6
      libreoffice
      libwebp
      meld
      nixd
      nixfmt
      pngquant
      postman
      signal-desktop
      spotify
      unstable.symfony-cli
      unstable.mattermost-desktop
      toggl-redmine.packages.${pkgs.stdenv.hostPlatform.system}.default
      direnv-ide-shim.packages.${pkgs.stdenv.hostPlatform.system}.default
      tree
      trivy
      vlc
      wl-clipboard
    ]
    ++ pkgs.lib.optionals privateToolsEnabled [
      self.packages.${pkgs.stdenv.hostPlatform.system}.lock-excel
      self.packages.${pkgs.stdenv.hostPlatform.system}.excel2jsonl
    ];

  xdg.configFile."fish/completions/cdg.fish".text = ''
    complete -c cdg -f -a "(path basename $CDG_DIR/*/)"
  '';

  # Composer only recognizes gitlab.com as a GitLab host by default; we are
  # adding custom one here, forcing https.
  xdg.configFile."composer/config.json".text = builtins.toJSON {
    config = {
      gitlab-domains = [ variables.privateTools.gitlabHost ];
      gitlab-protocol = "https";
    };
  };

  # Overrides the package's own Mattermost.desktop (same filename, so it
  # shadows it) to add StartupWMClass: recent Electron versions changed the
  # window's WM_CLASS to "Mattermost.Desktop", and without this GNOME Shell
  # can't match the running window back to this app, so the dock/taskbar
  # falls back to a generic "icon not found" placeholder.
  xdg.dataFile."applications/Mattermost.desktop".text = ''
    [Desktop Entry]
    Name=Mattermost
    Comment=Mattermost Desktop application for Linux
    Exec="${pkgs.unstable.mattermost-desktop}/bin/mattermost-desktop" %U
    Terminal=false
    Type=Application
    MimeType=x-scheme-handler/mattermost
    Icon=mattermost-desktop
    Categories=Network;InstantMessaging;
    StartupWMClass=Mattermost.Desktop
  '';

  # mimeapps.list/xdg-mime are correct as soon as it's written, but GNOME's
  # own app-chooser (what the browser's URL-open portal call goes through)
  # reads applications/mimeinfo.cache instead, which is only ever rebuilt by
  # this command - without it, new scheme handlers silently show as "no app
  # available" until something else happens to trigger the rebuild.
  home.activation.updateDesktopDatabase = config.lib.dag.entryAfter [ "writeBoundary" ] ''
    $DRY_RUN_CMD ${pkgs.desktop-file-utils}/bin/update-desktop-database $VERBOSE_ARG "${config.xdg.dataHome}/applications"
  '';

  dconf.settings = {
    "org/gnome/shell" = {
      disable-user-extensions = false;
      enabled-extensions =
        (map (name: pkgs.gnomeExtensions.${name}.extensionUuid) (
          gnomeExtensionNames ++ osConfig.custom.gnomeExtensionNames
        ))
        ++ [ openvpn3-switcher.packages.${pkgs.stdenv.hostPlatform.system}.default.extensionUuid ];
      always-show-log-out = true;
    };

    "system/proxy" = {
      mode = "auto";
      autoconfig-url = "http://127.0.0.1:7080/proxy.pac";
    };

    "org/gnome/desktop/wm/preferences" = {
      button-layout = "appmenu:minimize,maximize,close";
      num-workspaces = 1;
    };

    "org/gnome/desktop/wm/keybindings" = {
      begin-move = [ ];
    };

    "org/gnome/desktop/sound" = {
      event-sounds = false;
      theme-name = "__custom";
    };

    "org/gnome/desktop/interface" = {
      enable-hot-corners = false;
    };

    "org/gnome/mutter" = {
      dynamic-workspaces = false;
    };

    "org/gnome/nautilus/preferences" = {
      default-folder-viewer = "list-view";
    };

    "org/gnome/nautilus/list-view" = {
      default-zoom-level = "small";
      use-tree-view = true;
    };

    "org/gnome/shell/extensions/dash-to-dock" = {
      running-indicator-style = "DOTS";
      click-action = "focus-or-appspread";
      dock-position = "LEFT";
      extend-height = true;
      intellihide = false;
      autohide = false;
    };
  };

  programs.gpg.enable = true;

  services.gpg-agent = {
    enable = true;
    pinentry.package = pkgs.pinentry-gnome3;
  };

  systemd.user.services.symfony-proxy = {
    Unit.Description = "Symfony CLI local proxy";

    Service = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = "${pkgs.unstable.symfony-cli}/bin/symfony proxy:start";
      ExecStop = "${pkgs.unstable.symfony-cli}/bin/symfony proxy:stop";
    };

    Install.WantedBy = [ "default.target" ];
  };

  # Nix flakes have no per-package update notifications like apt/GNOME
  # Software: every installed program comes from whichever nixpkgs commit is
  # pinned in flake.lock, so "updates" only exist relative to that pin (and
  # the other flake inputs: home-manager, sops-nix, foundryvtt).
  # This periodically compares each input's locked rev to its remote branch
  # HEAD and nudges via a desktop notification when any have diverged.
  systemd.user.services.nixpkgs-update-check = {
    Unit.Description = "Check for available flake input updates";

    Service = {
      Type = "oneshot";
      ExecStart = pkgs.writeShellScript "nixpkgs-update-check" ''
        set -euo pipefail

        flake_dir="$HOME/.config/nixos-config"
        outdated=()

        while IFS=$'\t' read -r name owner repo rev ref; do
          if [ "$ref" = "HEAD" ]; then
            query="HEAD"
          else
            query="refs/heads/$ref"
          fi

          latest=$(${pkgs.git}/bin/git ls-remote "https://github.com/$owner/$repo" "$query" | cut -f1)

          if [ -n "$latest" ] && [ "$latest" != "$rev" ]; then
            outdated+=("$name")
          fi
        done < <(${pkgs.jq}/bin/jq -r '
          .nodes as $nodes
          | $nodes.root.inputs
          | to_entries[]
          | .key as $name
          | $nodes[.value].locked as $l
          | select($l.type == "github")
          | [$name, $l.owner, $l.repo, $l.rev, ($nodes[.value].original.ref // "HEAD")]
          | @tsv
        ' "$flake_dir/flake.lock")

        if [ ''${#outdated[@]} -gt 0 ]; then
          ${pkgs.libnotify}/bin/notify-send \
            --icon=software-update-available \
            "Mise à jour NixOS disponible" \
            "Inputs en retard : ''${outdated[*]}. Lancer : nh os switch -u"
        fi
      '';
    };
  };

  systemd.user.timers.nixpkgs-update-check = {
    Unit.Description = "Daily check for available flake input updates";

    Timer = {
      OnCalendar = [
        "*-*-* 09:30:00"
        "*-*-* 14:30:00"
      ];
      Persistent = true;
    };

    Install.WantedBy = [ "timers.target" ];
  };

  # Syncs ~/.claude to the self-hosted Nextcloud over WebDAV (through rclone),
  # authenticated with a Nextcloud app password. The URL and the password are
  # both sops secrets deployed by modules/claude-sync.nix and read at runtime,
  # so neither lands in the Nix store. The hooks that call `claude-sync` live
  # in ~/.claude/settings.json on each machine.
  services.claude-sync = {
    enable = true;
    backend = "webdav";
    remoteFile = "$HOME/.config/claude-sync-webdav-url";
    passwordFile = "$HOME/.config/claude-sync-webdav-password";
    webdav.user = "admin";
    # statusline.py is specific to this setup, not a stock Claude Code file.
    files = [
      "CLAUDE.md"
      "statusline.py"
    ];
  };

  programs.ghostty = {
    enable = true;

    settings = {
      background-opacity = 0.9;
    };
  };

  programs.zed-editor = {
    enable = true;
    extensions = [ "nix" ];
    extraPackages = [
      pkgs.nixd
      pkgs.nixfmt
    ];

    userSettings = {
      cli_default_open_behavior = "new_window";
      project_panel.dock = "left";
      autosave = "on_focus_change";
      ui_font_size = 16;
      buffer_font_size = 15;
      theme = {
        mode = "system";
        light = "One Light";
        dark = "One Dark";
      };
      # The "nix" extension registers both nil and nixd; nixd is picked
      # explicitly for its flake-aware eval-based completion/hover.
      languages.Nix.language_servers = [
        "nixd"
        "!nil"
      ];
      languages.Nix.format_on_save = "on";
      languages.Nix.formatter = {
        external = {
          command = "${pkgs.nixfmt}/bin/nixfmt";
          arguments = [ ];
        };
      };
      lsp.nixd.binary.path = "${pkgs.nixd}/bin/nixd";
    };

    # Swap the default "editor: format" (ctrl-shift-i) and "editor: select all
    # matches" (ctrl-shift-l) bindings.
    userKeymaps = [
      {
        context = "Editor";
        bindings = {
          "ctrl-shift-l" = "editor::Format";
          "ctrl-shift-i" = "editor::SelectAllMatches";
        };
      }
    ];
  };

  programs.gh = {
    enable = true;
    # Keep the existing libsecret credential helper for git over HTTPS.
    gitCredentialHelper.enable = false;
    settings.git_protocol = "https";
  };

  programs.git = {
    enable = true;
    lfs.enable = true;

    signing = {
      key = "8D635033E52672B6";
      signByDefault = true;
    };

    settings = {
      user = {
        name = "DjLeChuck";
        email = "djlechuck@gmail.com";
      };

      tag.gpgSign = false;

      pull.rebase = false;
      fetch.prune = true;
      init.defaultBranch = "main";
      rerere.enabled = true;
      lfs.locksverify = true;

      credential.helper = "${pkgs.gitFull}/bin/git-credential-libsecret";

      alias = {
        di = "diff -D";
        co = "checkout";
        st = "status -s";
        files = "!sh -c 'git diff-tree --no-commit-id --name-only -r $0'";
        amend = "commit --amend";
        ignore = "!sh -c 'git ls-files -z $0 | xargs -0 git update-index --skip-worktree'";
        unignore = "!sh -c 'git ls-files -z $0 | xargs -0 git update-index --no-skip-worktree'";
        ignored = ''!git ls-files -v | grep "^S"'';
      };
    };

    includes = [
      {
        condition = "gitdir:/srv/development/php/";
        contents = {
          user = {
            email = "vdebona@umanit.fr";
            name = "Vivien DE BONA";
          };
        };
      }
      {
        condition = "gitdir:/srv/development/php/perso/";
        contents = {
          user = {
            email = "djlechuck@gmail.com";
            name = "DjLeChuck";
          };
        };
      }
      {
        condition = "gitdir:/srv/development/**";
        contents.core.excludesFile = "${gitDevelopmentIgnoreFile}";
      }
    ];

    ignores = gitGlobalIgnores;
  };

  programs.direnv = {
    enable = true;
    nix-direnv.enable = true;
    enableFishIntegration = true;

    config = {
      global.hide_env_diff = true;
      whitelist.prefix = [ "/srv/development" ];
    };
  };

  programs.fish = {
    enable = true;

    # home.sessionPath is only applied when hm-session-vars is sourced, which is
    # skipped if a surviving `systemd --user` manager leaks a stale
    # __HM_SESS_VARS_SOURCED after logout/login. Add it here independently.
    shellInit = ''
      fish_add_path --global --append ${config.home.homeDirectory}/.local/bin
    '';

    interactiveShellInit = pkgs.lib.mkMerge [
      (pkgs.lib.mkBefore ''
        # NIXOS_CONFIG_DIR must be set before any other interactiveShellInit
        # runs, since machine-specific snippets (e.g. NH_OS_FLAKE) expand it
        # immediately - mkBefore pins this ahead regardless of module order.
        set -gx NIXOS_CONFIG_DIR ~/.config/nixos-config
        set -gx NH_FLAKE $NIXOS_CONFIG_DIR
      '')
      ''
        # Remove greeting message
        set -g fish_greeting

        # Global variables
        set -gx EDITOR vim
        set -gx CDG_DIR /srv/development/php
        set -gx GPG_TTY (tty)

        # Colors (custom theme)
        set -g fish_color_autosuggestion 969896
        set -g fish_color_cancel -r
        set -g fish_color_command c397d8
        set -g fish_color_comment e7c547
        set -g fish_color_cwd green
        set -g fish_color_cwd_root red
        set -g fish_color_end c397d8
        set -g fish_color_error d54e53
        set -g fish_color_escape 00a6b2
        set -g fish_color_history_current --bold
        set -g fish_color_host normal
        set -g fish_color_host_remote yellow
        set -g fish_color_match --background=brblue
        set -g fish_color_normal normal
        set -g fish_color_operator 00a6b2
        set -g fish_color_param 7aa6da
        set -g fish_color_quote b9ca4a
        set -g fish_color_redirection 70c0b1
        set -g fish_color_search_match white --background=brblack
        set -g fish_color_selection white --bold --background=brblack
        set -g fish_color_status red
        set -g fish_color_user brgreen
        set -g fish_color_valid_path --underline
        set -g fish_key_bindings fish_default_key_bindings
        set -g fish_pager_color_completion normal
        set -g fish_pager_color_description B3A06D yellow
        set -g fish_pager_color_prefix normal --bold --underline
        set -g fish_pager_color_progress brwhite --background=cyan
        set -g fish_pager_color_selected_background -r
      ''
    ];

    shellAbbrs = {
      dc = "docker compose";
      dcc = "docker compose cp";
      dcd = "docker compose down";
      dce = "docker compose exec";
      dcu = "docker compose up";
      sfc = "php bin/console";
      sfp = "symfony proxy:start";
      sfs = "symfony serve";
      yid = "yarn install && yarn dev";
    };

    shellAliases = {
      ll = "ls -alhs";
      cc = "claude";
      cch = "env CLAUDE_CONFIG_DIR=$HOME/.claude-home claude";
    };

    functions = {
      # Fast cd to PHP projects
      cdg = "cd $CDG_DIR/$argv";

      # Set up (or refresh) the shared PHP dev shell in the current directory.
      # The actual flake.nix lives only in $NIXOS_CONFIG_DIR/templates/php
      # and is referenced from there via an impure flake path, so the only
      # file ever placed in the project is .envrc — which direnv reads
      # straight off disk and Nix never needs, so it never needs `git add`,
      # never shows up in `git status`, and never has to be committed.
      phpinit = {
        description = "Set up (or refresh) the shared PHP dev shell in the current directory";
        body = ''
          cp $NIXOS_CONFIG_DIR/templates/php/.envrc ./.envrc
          direnv allow
        '';
      };

      # sudo !! support
      sudo = {
        description = "Replacement for Bash 'sudo !!' command to run last command using sudo.";
        body = ''
          if test "$argv" = !!
            echo sudo $history[1]
            eval command sudo $history[1]
          else
            command sudo $argv
          end
        '';
      };

      # Prompt custom
      fish_prompt = builtins.readFile ./dotfiles/fish_prompt.fish;

      # Right prompt (git status + hours)
      fish_right_prompt = builtins.readFile ./dotfiles/fish_right_prompt.fish;
    };
  };

  programs.bash = {
    enable = true;

    historyControl = [ "ignoreboth" ];
    historySize = 1000;
    historyFileSize = 2000;

    shellOptions = [
      "histappend"
      "checkwinsize"
    ];

    shellAliases = {
      ll = "ls -alhs";
      la = "ls -A";
      l = "ls -CF";
      grep = "grep --color=auto";
      fgrep = "fgrep --color=auto";
      egrep = "egrep --color=auto";
    };

    sessionVariables = {
      EDITOR = "vim";
      VISUAL = "vim";
      GPG_TTY = "$(tty)";
    };
  };

  programs.ssh = {
    enable = true;
    enableDefaultConfig = false;

    includes = [ "~/.ssh/config.d/*.conf" ];

    settings = {
      nas = variables.nas;

      "*" = {
        HostKeyAlgorithms = "+ssh-rsa";
        PubkeyAcceptedKeyTypes = "+ssh-rsa";
        IdentityAgent = "~/.bitwarden-ssh-agent.sock";
        IgnoreUnknown = "AddKeysToAgent,UseKeychain";
        AddKeysToAgent = "yes";
        UseKeychain = "yes";
        # Ghostty's default TERM (xterm-ghostty) has no terminfo entry on
        # most remote servers, breaking color/formatting in anything
        # terminfo-based (vim, tmux, less -R, htop...). Override just what's
        # sent to the server; local Ghostty sessions keep their real TERM.
        SetEnv.TERM = "xterm-256color";
      };
    };
  };

  # ~/.ssh/config.d is intentionally left unmanaged above (see `includes`):
  # its content lives in a private git repo. Clone it once over HTTPS using
  # the sops-provided token; the token ends up in that clone's local
  # .git/config, so later updates come from the ssh-config-private-pull timer
  # below - no auto-pull on every switch. On the very first switch the token may not be
  # decrypted yet (see README), so this skips instead of failing.
  #
  # `-c credential.helper=` disables the credential helper for this clone and
  # (per `git clone`'s documented behavior) persists that empty value into the
  # new repo's local .git/config. Without it, git still calls the configured
  # helper's "store" step after a successful URL-embedded auth, and since
  # `credential.helper` below is global (libsecret) and keyed by host, that
  # silently overwrote the personal dev token for this same GitLab host.
  home.activation.cloneSshConfigPrivate = config.lib.dag.entryAfter [ "writeBoundary" ] ''
    tokenFile="/run/secrets/ssh-config-private-token"
    target="${config.home.homeDirectory}/.ssh/config.d"
    repoUrl="${variables.sshConfigPrivate.repoPath}"

    if [ -d "$target/.git" ]; then
      :
    elif [ ! -f "$tokenFile" ]; then
      echo "ssh-config-private: secret not yet decrypted, skipping clone (retry after next switch)"
    else
      $DRY_RUN_CMD ${pkgs.git}/bin/git clone \
        -c credential.helper= \
        "https://oauth2:$(cat "$tokenFile")@''${repoUrl#https://}" \
        "$target"
    fi
  '';

  # Keeps the ~/.ssh/config.d clone above up to date. `--ff-only` so a local
  # divergence fails loudly in the journal instead of creating a merge commit;
  # the remote is only reachable on the company network/VPN, so a failed run
  # is expected at times and simply retried at the next tick (Persistent
  # catches up after a suspend/shutdown).
  systemd.user.services.ssh-config-private-pull = {
    Unit.Description = "Pull the private ~/.ssh/config.d repository";

    Service = {
      Type = "oneshot";
      ExecStart = "${pkgs.git}/bin/git -C %h/.ssh/config.d pull --ff-only --quiet";
      TimeoutStartSec = "60";
    };
  };

  systemd.user.timers.ssh-config-private-pull = {
    Unit.Description = "Pull the private ~/.ssh/config.d repository a few times a day";

    Timer = {
      OnCalendar = [
        "*-*-* 09:00:00"
        "*-*-* 13:00:00"
        "*-*-* 17:00:00"
      ];
      Persistent = true;
    };

    Install.WantedBy = [ "timers.target" ];
  };

  systemd.user.services.direnv-prune = {
    Unit.Description = "Remove .direnv/ of projects inactive for a long time";

    Service = {
      Type = "oneshot";
      ExecStart = "${direnvPrune}/bin/direnv-prune";
    };
  };

  systemd.user.timers.direnv-prune = {
    Unit.Description = "Daily cleanup of .direnv/ in inactive projects";

    Timer = {
      OnCalendar = "*-*-* 12:30:00";
      Persistent = true;
    };

    Install.WantedBy = [ "timers.target" ];
  };

  home.sessionPath = [ "${config.home.homeDirectory}/.local/bin" ];

  home.sessionVariables = {
    EDITOR = "vim";
    VISUAL = "vim";
    # Chromium/Brave's sandbox often fails to resolve NixOS's /etc/localtime
    # symlink (it points into /nix/store, outside the sandbox's allowed
    # zoneinfo paths) and silently falls back to UTC. Setting TZ explicitly
    # bypasses that lookup.
    TZ = "Europe/Paris";
    SSH_AUTH_SOCK = "${config.home.homeDirectory}/.bitwarden-ssh-agent.sock";
    # claude-code's nix wrapper hardcodes DISABLE_AUTOUPDATER=1, which also
    # silently disables plugin auto-updates; this re-enables just those.
    FORCE_AUTOUPDATE_PLUGINS = "1";
  };

  programs.mise = {
    enable = true;
    enableFishIntegration = true;

    globalConfig = {
      settings = {
        all_compile = false;
        node.compile = false;
        trusted_config_paths = [ "/srv/development" ];
      };
    };
  };
}
