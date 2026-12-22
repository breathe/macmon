{
  description = "macmon: provable checks that build and test the app with the host's Xcode";

  inputs.provable.url = "git+https://github.com/breathe/provable";
  inputs.nixpkgs.follows = "provable/nixpkgs";

  outputs =
    { self, nixpkgs, provable }:
    let
      system = "aarch64-darwin";
      lib = nixpkgs.lib;
      pkgs = nixpkgs.legacyPackages.${system};

      # Every check here runs the host's Xcode (`host`: caller's HOME, so automatic signing finds
      # the login keychain; PATH /usr/bin:/bin:/usr/sbin:/sbin) and needs `toolchain` to have
      # passed in the same run, so none runs under an Xcode its key doesn't name.
      xcodeCheck =
        attrs:
        provable.lib.check (
          {
            host = true;
            needs = [ "toolchain" ];
          }
          // attrs
        );

      # What a build reads: the project and its sources, not the docs. Kit/provable/toolchain pins
      # the host's Xcode, so an upgrade changes this and runs the checks again.
      src = lib.fileset.toSource {
        root = ./.;
        fileset = lib.fileset.unions [
          ./Kit
          ./Modules
          ./SMC
          ./Stats
          ./Stats.xcodeproj
          ./Tests
          ./UITests
          ./Widgets
          ./LICENSE
          ./.swiftlint.yml
        ];
      };

      # What the Release app is made of: the build action builds only the app and its helper (the
      # tests are the scheme's testables), and the one script a build phase runs. So a commit that
      # touches only tests, docs or these checks' scripts reuses the release pass, and with it
      # idle_cost's: the always-on cost is measured again only when the app itself changed.
      appSrc = lib.fileset.toSource {
        root = ./.;
        fileset = lib.fileset.unions [
          (lib.fileset.difference ./Kit (lib.fileset.unions [ ./Kit/provable ./Kit/scripts ]))
          ./Kit/provable/toolchain
          ./Kit/scripts/generate-menu-bar-icon.sh
          ./Kit/scripts/uninstall.sh # bundled as a resource
          ./Modules
          ./SMC
          ./Stats
          ./Stats.xcodeproj
          ./Widgets
          ./LICENSE
          ./.swiftlint.yml
        ];
      };
    in
    {
      provable.project = "macmon"; # named in what a machine signs, so a follower can refuse another project's
      provable.checks.${system} = {
        # CLAUDE.md's invariants that the source can show (no power control outside keep-awake,
        # no SMC writes, no spawned tools, no phone-home), searched for on every commit. Not a
        # host check: it runs confined, with grep from nixpkgs.
        invariants = provable.lib.check {
          command = [
            "${
              pkgs.writeShellApplication {
                name = "invariants";
                runtimeInputs = [ pkgs.gnugrep pkgs.gnused pkgs.coreutils ];
                text = builtins.readFile ./Kit/provable/invariants.sh;
              }
            }/bin/invariants"
          ];
          inputs = src;
          timeout = 60;
        };

        # The Xcode pin, observed on every run (cheap): fails when this Mac's Xcode or SDK isn't
        # what Kit/provable/toolchain says; `provable update toolchain` rewrites it.
        toolchain = provable.lib.check {
          command = [ ./Kit/provable/toolchain.sh ];
          inputs = lib.fileset.toSource {
            root = ./.;
            fileset = ./Kit/provable/toolchain;
          };
          generates = "GENERATED";
          always = true;
          host = true;
          timeout = 60;
        };

        # Debug build of the app and its test bundles. DerivedData lives in the `debug` cache
        # slot (one kept, size-capped folder, so builds are incremental and never duplicated);
        # the products and .xctestrun are the outputs, latest only.
        build = xcodeCheck {
          command = [ ./Kit/provable/build.sh ];
          inputs = src;
          cache = [ "DERIVED" ];
          cacheSlot = "debug";
          outputs = "OUT";
          timeout = 1800;
        };

        # The hosted unit tests, run against the build's products.
        unit_tests = xcodeCheck {
          command = [ ./Kit/provable/unit_tests.sh ];
          inputs = src;
          consumes = { BUILD = "build"; };
          copies = [ "BUILD" ];
          timeout = 900;
          # The helper tests talk to the helper the installed macmon registered: it must be
          # healthy before, and is left running (provable asks its health before and after).
          borrows = { macmon = "running"; };
        };

        # Release build: what Kit/scripts/install.sh installs and idle_cost measures. Its own
        # slot, since Release and Debug share no build products.
        release = xcodeCheck {
          command = [ ./Kit/provable/release.sh ];
          inputs = appSrc;
          cache = [ "DERIVED" ];
          cacheSlot = "release";
          outputs = "OUT";
          timeout = 1800;
        };

        # The always-on budget (CLAUDE.md invariant 10): the Release app with default settings,
        # recorded at rest by its own recorder, against Kit/provable/budget. Needs the display on.
        idle_cost = xcodeCheck {
          command = [ ./Kit/provable/idle_cost.sh ];
          # The budget and the app it measures (RELEASE); nothing else changes the reading.
          inputs = lib.fileset.toSource {
            root = ./.;
            fileset = lib.fileset.unions [ ./Kit/provable/budget ./Kit/provable/census.sh ];
          };
          consumes = { RELEASE = "release"; };
          outputs = "OUT";
          timeout = 300;
          # The machine to itself while it measures (`exclusive`): no other step of provable's (this
          # run's build, another worktree's, another repository's) runs beside it; `output.machine`
          # records the wait.
          exclusive = true;
          # Exit 75 (the display asleep or the screen locked, before or during the recording): not
          # measured now, which is no failure and stores no pass; it is run again later.
          notNow = 75;
          # Run only when named (`provable prove idle_cost`), not on a schedule: as an exclusive check it
          # holds the machine while it waits for it, so a scheduled run could stop every other
          # project's steps (Dec 16, 2026: 20 minutes behind another build's download). Its pass
          # is reused while the release build and the budget are unchanged.
          on = { named = true; };
          # One line kept with every outcome (the reading, or why there is none), shown by
          # `provable status` and macmon's provable module.
          summary = "SUMMARY";
          # The installed macmon is stopped while the test copy is measured (it shares the menu bar
          # and the helper), under the lock deployments take; provable then starts whatever is
          # installed, through its agent, and asks its health, however the command ended.
          borrows = { macmon = "stopped"; };
        };

        # The views view_cost measures, one file each (Kit/provable/views.sh).
        views = provable.lib.check {
          command = [ ./Kit/provable/views.sh ];
          inputs = lib.fileset.toSource {
            root = ./.;
            fileset = ./Kit/provable/views.sh;
          };
          outputs = "OUT";
          timeout = 60;
          on = { named = true; };
        };

        # What the app costs with one detail view held open (a module's popup, pinned; a settings
        # page with its preview), one step per view, against Kit/provable/view_budget, read as
        # idle_cost reads. Run only when named (`provable prove view_cost`): about 85 s a view.
        view_cost = xcodeCheck {
          command = [ ./Kit/provable/view_cost.sh ];
          inputs = lib.fileset.toSource {
            root = ./.;
            fileset = lib.fileset.unions [ ./Kit/provable/view_budget ./Kit/provable/census.sh ];
          };
          consumes = { RELEASE = "release"; };
          each = { VIEW = "views"; };
          outputs = "OUT";
          timeout = 300;
          exclusive = true;
          notNow = 75;
          on = { named = true; };
          summary = "SUMMARY";
          borrows = { macmon = "stopped"; }; # as idle_cost
        };
      };

      # Each admitted commit's Release app, published on refs/provable/channel/main for the Mac's
      # home-manager config to follow (FORK.md, "Deployed from provable's channel").
      provable.targets.main.channel.${system} = { macmon = "release"; };
      # Each admission is pushed to GitHub (breathe/macmon) before the local channel ref moves.
      provable.targets.main.channelRemote = "origin";
      # Signed as provable's own channel is: by a key this Mac's Secure Enclave holds, and
      # co-signed by a post-quantum (ML-DSA-65) one it also holds. Without them the gate
      # admits but doesn't publish. The routes (PROVABLE_AUTHORITIES) say where the keys are.
      provable.targets.main.channelAuthority = "macmon-channel";
      provable.targets.main.channelCosigner = "macmon-channel-pq";
      provable.targets.main.channelKeys = import ./Kit/provable/channel-keys.nix;

      provable.targets.main.checks.${system} = [
        "build"
        "invariants"
        "release"
        "toolchain"
        "unit_tests"
      ];
    };
}
