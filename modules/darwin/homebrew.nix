# Homebrew, and the nix-homebrew wiring that makes the taps themselves flake inputs.
{ config, inputs, ... }:
{
  # Homebrew 6.x requires third-party taps to be explicitly trusted via
  # `brew trust`, which writes to ~/.homebrew/trust.json (outside nix).
  # Opt out system-wide instead. This must live in brew.env rather than
  # environment.variables: nix-darwin runs `brew bundle` under
  # `sudo --preserve-env=PATH`, which strips every other variable, but
  # bin/brew sources this file itself on every invocation.
  environment.etc."homebrew/brew.env".text = ''
    HOMEBREW_NO_REQUIRE_TAP_TRUST=1
  '';

  # Ensure brew-installed node (pulled as a dependency) never shadows nvm
  system.activationScripts.postActivation.text = ''
    if /opt/homebrew/bin/brew ls --versions node &>/dev/null; then
      /opt/homebrew/bin/brew unlink node 2>/dev/null || true
    fi
  '';

  homebrew = {
    enable = true;
    # Formula definitions are refreshed deliberately, not on every switch.
    # With upgrade = true every `darwin-rebuild switch` moved all 30 brews to
    # whatever shipped that day, which defeats pinning postgresql@18 and means
    # two machines rebuilt a week apart diverge. To take updates:
    #   brew update && brew upgrade
    global.autoUpdate = false;
    onActivation = {
      autoUpdate = false;
      upgrade = false;
      # The lists below are now the source of truth: anything installed but not
      # named here is removed on the next switch. "zap" would also delete app
      # data, which is why it is not used.
      cleanup = "uninstall";
    };

    brews = [
      "qemu"
      # nano and nanorc moved to modules/home/nano.nix, so every machine gets the
      # same editor and the same colouring. Left here they would keep winning:
      # /opt/homebrew/bin is first on PATH, so the Mac would run a different nano
      # from every other host while appearing to be configured identically.
      # cleanup = "uninstall" removes them on the next switch, which is intended.
      #
      # On 2026-11-09 the plain CLIs went the same way: gh, tree, htop, uv, pnpm,
      # go, duf, duckdb, git-filter-repo, nmap, rainfrog, minio-mc and yq (as
      # yq-go) to modules/home/default.nix; awscli, aws-elasticbeanstalk, mactop
      # and rust (as rustup) to modules/home/darwin.nix. What remains below is
      # here for a reason - a daemon, a library other things link against, a
      # Metal or tap build, or no nixpkgs equivalent.
      "nvtop"
      "openjdk"
      "postgresql@18"
      "sqlcmd"
      "unixODBC"
      "freetds"
      "tailscale"
      # Declared alongside postgresql@18: @16 is what ~/.zshrc has always put on
      # PATH, so it stays until the client tooling is moved over deliberately.
      "postgresql@16"
      "coollabsio/coolify-cli/coolify-cli"
      # opencode: the V2 vendor installer, run on activation — modules/home/darwin.nix
      "ollama"
      "llama.cpp"
      "mlx"
      "mlx-lm"
      "omlx"
      # Required by the installed omlx build. The current omlx formula no longer
      # declares it, so `brew bundle cleanup` would remove it and break omlx —
      # confirmed with `brew uses --installed python@3.11`.
      "python@3.11"
    ];

    casks = [
      # The flake already depended on this app without installing it: ssh.nix
      # points IdentityAgent at its socket, and darwin.nix's git signing wrapper
      # execs against the same one. A machine built from this repo came up with
      # a perfect ssh config and no agent to satisfy it.
      #
      # It was installed by hand on both Macs first, so it had to be adopted
      # before being declared: `brew bundle` refuses to adopt an app whose
      # version differs, and a failed cask aborts activation before
      # home-manager - see 2026-08-29-brew-abort-half-switch. `brew install
      # --cask --adopt` does NOT have that restriction and took 2026.7.0 over
      # against a 2026.8.0 cask. It needs a real terminal: brew shells out to
      # /usr/bin/sudo for the chmod, which the NOPASSWD rule for brew itself
      # does not cover.
      "bitwarden"
      "brave-browser"
      "ghostty"
      "obsidian"
      "raycast"
      "orbstack"
      "visual-studio-code"
      "egoist/tap/kero"
      "spotify"
      "discord"
      "itsycal"
      "mos"
      "gcloud-cli"
      "tableplus"
      "lunar"
      "rectangle"
      # ai
      "lm-studio"
      # No opencode desktop cask, deliberately. Homebrew's `opencode-desktop`
      # tracks OpenCode 1 (1.18.31 on 2026-12-17) and anomalyco/tap has no V2
      # cask, while the CLI on activation is V2 - see modules/home/darwin.nix.
      # The V2 app is installed from https://opencode.ai/docs and updates
      # itself. Undeclared on purpose: re-adding the cask would put V1 back, and
      # it was uninstalled with `brew uninstall --cask` BEFORE being removed
      # here, because cleanup = "uninstall" would otherwise delete
      # /Applications/OpenCode.app on the next switch - by then the V2 app.
      "jan"
      # Pine (https://pine.pmnd.re) — desktop client for the agent daemon on CT 122
      # `agents` (Settings > Environments > `agents`). The cask is from Pine's own
      # repo as a tap; it auto-updates, so the daemon's npm pin on the CT, not
      # this, is what decides the version that runs agents.
      "pmndre/pine/pmndre-pine"
      # "claude-code" # moving this into native binary install direct from Anthropic -> curl -fsSL https://claude.ai/install.sh | bash
      # needs password
      "gpg-suite-no-mail"
      "zoom"
      # fonts
      "font-fira-code"
      "font-fira-code-nerd-font"
      "font-fira-mono-for-powerline"
      "font-hack-nerd-font"
      "font-jetbrains-mono-nerd-font"
      "font-meslo-lg-nerd-font"
      # office
      "onlyoffice"
      "tailscale-app"
      "macwhisper"
      # aws
      "session-manager-plugin"
      "orcaslicer"
      "alt-tab"
      "orchard"
      "microsoft-teams"
      # rustdesk was dropped in 9653644 and declared again 2026-12-01.
      #
      # It was dropped because a hand-installed RustDesk.app older than the
      # cask sat in /Applications, `brew bundle` refuses to adopt an existing
      # app when the version differs, and — because nix-darwin runs brew inside
      # the activation script — that aborts the whole switch before
      # home-manager gets to run (generation 107: system layer, no user layer).
      #
      # So on any Mac that still has a hand-installed copy, take it over FIRST,
      # in a real terminal, before switching:
      #   brew install --cask --force rustdesk
      # A Mac with no RustDesk.app at all just installs it.
      "rustdesk"
      # bambu-studio is still deliberately NOT declared, for the same reason:
      # a hand-installed BambuStudio older than the cask. Declaring it again
      # means forcing an upgrade with `brew install --cask --force`, which is
      # a deliberate act, not something a rebuild should do.
    ];
  };

  nix-homebrew = {
    enable = true;
    user = config.system.primaryUser;
    autoMigrate = false;
    mutableTaps = true;
    taps = {
      "jundot/homebrew-omlx" = inputs.homebrew-omlx;
      "coollabsio/homebrew-coolify-cli" = inputs.homebrew-coolify-cli;
      "egoist/homebrew-tap" = inputs.homebrew-egoist;
      "pmndre/homebrew-pine" = inputs.homebrew-pine;
    };
  };
}
