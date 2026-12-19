{
  description = "Underclock: Zero-GPU CPU inference with a sandboxed pi harness";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    pi-agent = {
      url = "github:earendil-works/pi/stable";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    nono.url = "github:nolabs-ai/nono";
    llama-modchip = {
      url = "github:synchopate/llama-modchip";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    {
      nixpkgs,
      pi-agent,
      nono,
      llama-modchip,
      ...
    }:
    let
      forAllSystems = nixpkgs.lib.genAttrs [
        "x86_64-linux"
        "aarch64-linux"
      ];

      ctxSize = 32768;
      port = 8789;
      modelAlias = "underclock-active";
      modelsDir = "$HOME/.local/share/underclock/models";

      # Workaround to get pi to work with Qwen4.
      # thinkingLevelMap folds pi's seven thinking levels onto the three the Qwen4
      # chat template accepts.
      providerConfig.providers.underclock = {
        baseUrl = "http://127.0.0.1:${toString port}/v1";
        apiKey = "underclock-local";
        api = "openai-completions";
        models = [
          {
            id = modelAlias;
            name = "Underclock Local (llama-modchip)";
            reasoning = true;
            thinkingLevelMap = {
              off = null;
              minimal = "low";
              low = "low";
              medium = "low";
              high = "high";
              xhigh = "xhigh";
              max = "xhigh";
            };
            input = [ "text" ];
            cost = {
              input = 0;
              output = 0;
              cacheRead = 0;
              cacheWrite = 0;
            };
            contextWindow = ctxSize;
            maxTokens = 8192;
          }
        ];
      };

      nonoProfile = {
        extends = "nolabs-ai/pi";
        meta = {
          name = "underclock-pi";
          version = "1.2.0";
          description = "Pi profile for git work in a network-blocked sandbox.";
        };
        groups.include = [
          "dangerous_commands"
          "deny_credentials"
        ];
        commands = {
          allow = [ "git" ];
          deny = [
            "ssh"
            "scp"
            "sftp"
            "rm"
            "dd"
            "chmod"
            "chown"
            "sudo"
            "su"
            "mkfs"
            "fdisk"
            "kill"
            "pkill"
            "killall"
            "curl"
            "wget"
            "nc"
            "rsync"
          ];
        };
        filesystem = {
          read = [
            "$HOME/.pi/agent"
            "$HOME/.gitconfig"
            "$HOME/.config/git"
          ];
          deny = [
            "$HOME/.ssh"
            "$HOME/.gnupg"
            "$HOME/.aws"
            "$HOME/.kube"
          ];
        };
        network = {
          block = true;
          open_port = [ port ];
        };
      };

      perSystem =
        system:
        let
          pkgs = import nixpkgs { inherit system; };

          llamaModchipPkg = llama-modchip.packages.${system}.default;
          piPkg = pi-agent.packages.${system}.default;
          nonoPkg = nono.packages.${system}.default;
          hfPkg = pkgs.python3Packages.huggingface-hub;

          providerJson = pkgs.writeText "underclock-provider.json" (builtins.toJSON providerConfig);
          profileJson = pkgs.writeText "underclock-pi.json" (builtins.toJSON nonoProfile);

          underclock-init = pkgs.writeShellApplication {
            name = "underclock-init";
            runtimeInputs = [
              pkgs.coreutils
              pkgs.jq
              nonoPkg
            ];
            text = ''
              # models.json holds the API keys of every provider pi knows.
              umask 077

              models_json="$HOME/.pi/agent/models.json"
              profile_json="$HOME/.config/nono/profiles/underclock-pi.json"

              mkdir -p "$HOME/.pi/agent" "$HOME/.config/nono/profiles" "${modelsDir}"

              if [ -f "$models_json" ]; then
                # Merge, so other providers survive.
                jq -s '.[0] * .[1]' "$models_json" ${providerJson} > "$models_json.new"
                mv "$models_json.new" "$models_json"
              else
                install -m 600 ${providerJson} "$models_json"
              fi

              install -m 600 ${profileJson} "$profile_json"
              nono pull nolabs-ai/pi

              echo "pi config  : $models_json"
              echo "nono policy: $profile_json"
              echo "models dir : ${modelsDir}"
            '';
          };

          underclock-fetch = pkgs.writeShellApplication {
            name = "underclock-fetch";
            runtimeInputs = [
              pkgs.coreutils
              hfPkg
            ];
            text = ''
              # Usage: underclock-fetch [trunk.gguf [engram.gguf|none]]
              # A trunk needs the engram holding its per-layer embeddings. -AllInOne
              # builds bake it in and take "none".
              trunk="''${1:-Synchopate-Qwen4-35B-A3B-MaxQ-24GB.gguf}"
              engram="''${2:-Qwen4-35B-A3B-engram-SignedQ2_0.gguf}"
              repo="''${UNDERCLOCK_HF_REPO:-Synchopate/Qwen4-35B-A3B-MaxQ-GGUF}"
              models_dir="''${UNDERCLOCK_MODELS_DIR:-${modelsDir}}"

              files=("$trunk")
              if [ "$engram" != "none" ]; then
                files+=("$engram")
              fi

              mkdir -p "$models_dir"
              hf download "$repo" "''${files[@]}" --local-dir "$models_dir"

              echo ""
              echo "Next: underclock-switch $models_dir/$trunk"
              if [ "$engram" != "none" ]; then
                echo "      export UNDERCLOCK_PLE=$models_dir/$engram"
              fi
            '';
          };

          underclock-switch = pkgs.writeShellApplication {
            name = "underclock-switch";
            runtimeInputs = [
              pkgs.coreutils
              pkgs.findutils
            ];
            text = ''
              # Usage: underclock-switch [model.gguf]
              models_dir="''${UNDERCLOCK_MODELS_DIR:-${modelsDir}}"
              active="$models_dir/active.gguf"
              mkdir -p "$models_dir"

              model="''${1:-}"
              if [ -z "$model" ]; then
                mapfile -t found < <(find "$models_dir" -maxdepth 1 -name '*.gguf' ! -name active.gguf -printf '%f\n' | sort)
                if [ "''${#found[@]}" -eq 0 ]; then
                  echo "No .gguf models in $models_dir" >&2
                  exit 1
                fi
                # TODO: The menu lists engrams too. Those are not loadable as a trunk.
                PS3="Select model: "
                select name in "''${found[@]}"; do
                  if [ -n "$name" ]; then
                    model="$models_dir/$name"
                    break
                  fi
                done
                [ -n "$model" ] || exit 1
              fi

              ln -sfn "$(realpath "$model")" "$active"
              echo "$active -> $(readlink "$active")"
              echo "Serve it with: underclock-server"
            '';
          };

          underclock-server = pkgs.writeShellApplication {
            name = "underclock-server";
            runtimeInputs = [
              pkgs.coreutils
              pkgs.gnugrep
              pkgs.util-linux
              llamaModchipPkg
            ];
            text = ''
              # Usage: underclock-server [model.gguf]
              # default is the active.gguf symlink
              model="$(readlink -m "''${1:-''${UNDERCLOCK_MODEL:-${modelsDir}/active.gguf}}")"
              if [ ! -f "$model" ]; then
                echo "Not a model file: $model" >&2
                echo "Run underclock-switch, or pass a .gguf path." >&2
                exit 1
              fi

              ple=()
              if [ -n "''${UNDERCLOCK_PLE:-}" ]; then
                ple=(--ple "$UNDERCLOCK_PLE")
              elif [[ "$model" == *MaxQ* && "$model" != *AllInOne* ]]; then
                echo "WARNING: UNDERCLOCK_PLE unset. A MaxQ trunk needs the engram next to" >&2
                echo "  it, or loading dies on 'per_layer_token_embd.weight' not found." >&2
              fi

              # Leave one physical core for HTTP/OS dispatch.
              # nproc does oversubscribe.
              cores="$(lscpu -p=CORE,SOCKET | grep -v '^#' | sort -u | wc -l)"
              threads="''${UNDERCLOCK_THREADS:-$((cores > 1 ? cores - 1 : 1))}"

              spec=(--spec-type "''${UNDERCLOCK_SPEC_TYPE:-routecrack2}")
              if [ "''${UNDERCLOCK_SPEC_TYPE:-}" = "none" ]; then
                spec=()
              fi

              # Must point at a path that does not exist, not merely be unset.
              export RC_TABLES_DIR="''${RC_TABLES_DIR:-/nonexistent}"

              # opinonated inference settings for my target systems. Could be
              # configurable
              exec llama-server \
                -m "$model" \
                "''${ple[@]}" \
                "''${spec[@]}" \
                --alias ${modelAlias} \
                --host 127.0.0.1 \
                --port ${toString port} \
                -t "$threads" \
                -tb "$threads" \
                -c "''${UNDERCLOCK_CTX:-${toString ctxSize}}" \
                -np 1 \
                -fa on \
                -ctk q8_0 -ctv q8_0 \
                --poll 0 --poll-batch 0 \
                --jinja \
                --slot-save-path /dev/shm \
                --temp 0.6 \
                --top-p 0.95 \
                --top-k 20 \
                --presence-penalty 0.2 \
                --repeat-penalty 1.05 \
                --no-warmup
            '';
          };

          underclock-pi = pkgs.writeShellApplication {
            name = "underclock-pi";
            text = ''
              exec ${nonoPkg}/bin/nono run \
                --profile underclock-pi \
                --allow-cwd \
                --rollback \
                -- ${piPkg}/bin/pi --provider underclock --model ${modelAlias} "$@"
            '';
          };

          scripts = [
            underclock-init
            underclock-fetch
            underclock-server
            underclock-switch
            underclock-pi
          ];
        in
        {
          packages = {
            inherit
              underclock-init
              underclock-fetch
              underclock-server
              underclock-switch
              underclock-pi
              ;
            llama-modchip = llamaModchipPkg;
            default = pkgs.symlinkJoin {
              name = "underclock";
              paths = scripts;
            };
          };

          devShells.default = pkgs.mkShell {
            packages = scripts ++ [
              llamaModchipPkg
              nonoPkg
              piPkg
              hfPkg
            ];
            shellHook = ''
              echo "Underclock devShell ready (llama-modchip | 32-64GB RAM)"
              echo "1) underclock-init     (init nono, pi and models dir)"
              echo "2) underclock-fetch    (download Qwen4 trunk + engram)"
              echo "3) underclock-switch   (links active.gguf)"
              echo "4) underclock-server   (start llama-server in the foreground)"
              echo "5) underclock-pi       (start pi session)"
            '';
          };
        };
    in
    {
      packages = forAllSystems (system: (perSystem system).packages);
      devShells = forAllSystems (system: (perSystem system).devShells);
    };
}
