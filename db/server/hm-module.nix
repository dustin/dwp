# Home-manager module for the dwp database's server: a DuckDB session with
# the dwp database (one DuckDB file, DIR/dwp.duckdb) attached as `dwp`,
# served over Quack, DuckDB 2.0's remote protocol, so every dwp tool
# reaches it the usual way (DWP_DB's quack-init.sql), from any host.
#
#   services.dwp-db = {
#     enable = true;
#     tokenFile = config.sops.secrets.quack-token.path;
#   };
#
# It listens on localhost only; TLS and the tailnet name come from a proxy
# in front of it (`tailscale serve`). A systemd user service on Linux, a
# launchd agent on macOS.
#
# The server is the file's only writer: DuckDB locks it, so everything
# else goes through quack (or dwp-db-local with the server stopped).
#
# Also a nightly dwp-db-maintenance (maintenance.sql) through the server,
# optionally a nightly dwp-db-backup (backup.*), optionally dwp-db-replicate
# (replicate.*: ../replicate --watch, to the replica on aws1), and
# dwp-db-local, a DuckDB CLI with the file attached directly.
{ config, lib, pkgs, ... }:
let
  cfg = config.services.dwp-db;
  # The file is DuckDB 2.0's format; use ../../nix/duckdb.nix's until pkgs has it.
  duckdb = if lib.versionAtLeast pkgs.duckdb.version "2" then pkgs.duckdb
    else pkgs.callPackage ../../nix/duckdb.nix { inherit (pkgs) duckdb; };

  sessionBase = ''
    ${builtins.readFile ./init.sql}
    SET memory_limit = '${cfg.memoryLimit}';
    SET threads = ${toString cfg.threads};
    SET temp_directory = '${cfg.dir}/.tmp';
  '';
  sessionSql = pkgs.writeText "dwp-db-session.sql" ''
    .output /dev/null
    ${sessionBase}
    ATTACH '${cfg.dir}/dwp.duckdb' AS dwp;
    USE dwp;
    .output
  '';
  # The server's: the file is attached after, read-only unless the lease
  # lets this host write.
  serverSql = pkgs.writeText "dwp-db-server-session.sql" ''
    .output /dev/null
    ${sessionBase}
    .output
  '';

  # The lease (dwp #125): a retained dwp/db/lease on aws1's broker,
  # {"holder": "<host>", "frozen": bool, "to": "<host>"}, says who may
  # write, so pitrick and the power outage standby never both do (every
  # writer goes through its host's server). This host's server attaches
  # the file read-write only when it holds an unfrozen lease, or when a
  # frozen lease is being handed to it (dwp-failover filling it); otherwise
  # read-only, so reads (and the failover's checks) still work. With no
  # lease published yet, read-write. If the broker can't be reached, the
  # last lease this host saw decides. While serving, a watcher restarts
  # the server whenever the lease changes what it should be.
  leaseCheck = ''
    me=${lib.escapeShellArg cfg.lease.host}
    lease_broker=${lib.escapeShellArg cfg.lease.mqtt}
    seen="''${XDG_STATE_HOME:-$HOME/.local/state}/dwp-db/lease"
    mkdir -p "$(dirname "$seen")"
    # rw or ro for a lease message ("" or "null": none published).
    lease_mode() {
      jq -r --arg me "$me" '
        if . == null then "rw"
        elif (.holder == $me and (.frozen | not)) or (.frozen and .to == $me) then "rw"
        else "ro" end' <<< "''${1:-null}" 2>/dev/null || echo ro
    }
    # 0: the retained lease; 27: connected, none published within 10 s;
    # anything else: the broker can't be reached.
    rc=0
    msg=$(mosquitto_sub -h "$lease_broker" -t dwp/db/lease -C 1 -W 10 2>/dev/null) || rc=$?
    if [ "$rc" = 0 ] || [ "$rc" = 27 ]; then
      printf '%s\n' "''${msg:-null}" > "$seen"
    else
      msg=$(cat "$seen" 2>/dev/null || echo null)
      echo "dwp-db: lease broker $lease_broker unreachable; using the last lease seen: $msg" >&2
    fi
    mode=$(lease_mode "$msg")
    echo "dwp-db: lease $msg: serving $mode" >&2
    self=$$
    (
      while sleep 5 && kill -0 "$self" 2>/dev/null; do
        mosquitto_sub -h "$lease_broker" -t dwp/db/lease 2>/dev/null | while read -r m; do
          printf '%s\n' "$m" > "$seen"
          if [ "$(lease_mode "$m")" != "$mode" ]; then
            echo "dwp-db: lease now $m; restarting to serve $(lease_mode "$m")" >&2
            kill "$self" 2>/dev/null || true
            exit 0
          fi
        done
      done
    ) &
  '';

  server = pkgs.writeShellApplication {
    name = "dwp-db-server";
    runtimeInputs = [ duckdb pkgs.coreutils pkgs.mosquitto pkgs.jq ];
    text = ''
      dir=${lib.escapeShellArg cfg.dir}
      token_file=${lib.escapeShellArg cfg.tokenFile}
      mode=rw
      ${lib.optionalString (cfg.lease.mqtt != null) leaseCheck}

      # A replica starts empty (ATTACH creates the file) and its first
      # sync fills it; the real database must already be there.
      ${lib.optionalString (!cfg.create) ''
      if [ ! -f "$dir/dwp.duckdb" ]; then
        echo "dwp-db: no $dir/dwp.duckdb" >&2
        exit 1
      fi
      ''}

      # The token is rendered by sops at login, maybe after this starts.
      for _ in $(seq 60); do
        [ -s "$token_file" ] && break
        sleep 2
      done
      if [ ! -s "$token_file" ]; then
        echo "dwp-db: no token in $token_file" >&2
        exit 1
      fi
      token=$(tr -d '\n' < "$token_file")

      mkdir -p "$dir/.tmp"
      cd "$dir"
      # The CLI serves while it reads stdin: feed it the SQL, then a stdin
      # that never ends. .bail around quack_serve so a failure exits (and
      # the service manager restarts it) instead of idling unserved.
      exec duckdb < <(
        printf '.read %s\n' ${serverSql}
        if [ "$mode" = ro ]; then ro=" (READ_ONLY)"; else ro=""; fi
        printf ".output /dev/null\nATTACH '%s/dwp.duckdb' AS dwp%s;\nUSE dwp;\n.output\n" "$dir" "$ro"
        printf '.bail on\nINSTALL quack; LOAD quack;\n'
        printf "CALL quack_serve('%s', token = '%s');\n.bail off\n" \
          ${lib.escapeShellArg cfg.listen} "$token"
        exec tail -f /dev/null
      )
    '';
  };

  # The file opened directly, without the server: for one-off work while
  # dwp-db is stopped (or refusing to start).
  local = pkgs.writeShellApplication {
    name = "dwp-db-local";
    runtimeInputs = [ duckdb ];
    text = ''
      cd ${lib.escapeShellArg cfg.dir}
      duckdb -init ${sessionSql} "$@"
    '';
  };

  # Each table in main copied to BACKUP_DIR/tables/<table>.parquet (zstd
  # 9), synced to backup.remote (this database's own prefix), and,
  # separately, a full copy as one DuckDB file, xz'd, at
  # BACKUP_DIR/dwp.duckdb.xz. The COPYs run in the server's session
  # through quack, so the paths are the server's: this belongs on the
  # database's host.
  backup = pkgs.writeShellApplication {
    name = "dwp-db-backup";
    runtimeInputs = [ duckdb pkgs.rclone pkgs.xz pkgs.coreutils pkgs.gnugrep ];
    text = ''
      bak=${lib.escapeShellArg cfg.backup.dir}
      out=$bak/tables
      mkdir -p "$out"
      cd "''${DWP_DB:-${cfg.client}}"
      rm -f "$bak/tables.list" "$bak/full.tmp.duckdb" "$bak/full.tmp.duckdb.xz"

      # Right after a (re)start the server isn't listening yet; give it
      # two minutes before failing.
      for i in $(seq 24); do
        duckdb -bail --init quack-init.sql -c 'select 1' >/dev/null 2>&1 && break
        if [ "$i" = 24 ]; then
          echo "dwp-db-backup: server not answering" >&2
          exit 1
        fi
        sleep 5
      done

      # The CLI's .output writes here, so the list of tables comes back as
      # a file; keep only names, since 2.0 may print warnings first.
      duckdb -bail --init quack-init.sql <<SQL
      .mode list
      .headers off
      .output $bak/tables.list
      select table_name from duckdb_tables()
       where database_name = 'dwp' and schema_name = 'main' order by 1;
      .output
      SQL
      sql=""
      while read -r t; do
        sql+="copy (from main.\"$t\") to '$out/$t.parquet' (compression zstd, compression_level 9);"$'\n'
      done < <(grep -E '^[a-z_][a-z0-9_]*$' "$bak/tables.list")
      if [ -z "$sql" ]; then
        echo "dwp-db-backup: no tables found in dwp.main" >&2
        exit 1
      fi
      echo "copying $(grep -c . <<< "$sql") tables to $out"
      duckdb -bail --init quack-init.sql <<< "$sql"

      echo "syncing to ${cfg.backup.remote}"
      rclone sync -v "$out/" ${lib.escapeShellArg cfg.backup.remote}

      echo "full copy to $bak/dwp.duckdb.xz"
      duckdb -bail --init quack-init.sql <<SQL
      DETACH DATABASE IF EXISTS bak;
      ATTACH '$bak/full.tmp.duckdb' AS bak;
      COPY FROM DATABASE dwp TO bak;
      DETACH bak;
      SQL
      xz -9 -T0 "$bak/full.tmp.duckdb"
      mv "$bak/full.tmp.duckdb.xz" "$bak/dwp.duckdb.xz"
    '';
  };

  tools = pkgs.callPackage ../tools.nix { inherit duckdb; };

  replicateCmd = [ (lib.getExe' tools "dwp-replicate") "--watch" cfg.replicate.mqtt
                   "--every" (toString cfg.replicate.every) ]
    ++ lib.optionals (cfg.replicate.ok != null) [ "--ok" cfg.replicate.ok ];

  # How maintenance restarts the server (systemd user unit, launchd agent),
  # and finds its process (the server script execs duckdb, so the
  # service's main process is the database itself).
  restartServer = if pkgs.stdenv.hostPlatform.isDarwin
    then ''launchctl kickstart -k "gui/$(id -u)/pro.downwind.db"''
    else "systemctl --user restart dwp-db.service";
  serverPid = if pkgs.stdenv.hostPlatform.isDarwin
    then ''launchctl list | awk '$3 == "pro.downwind.db" && $1 ~ /^[0-9]+$/ { print $1 }' ''
    else "systemctl --user show -p MainPID --value dwp-db.service";

  maintenance = pkgs.writeShellApplication {
    name = "dwp-db-maintenance";
    runtimeInputs = [ duckdb pkgs.coreutils pkgs.gnugrep pkgs.gawk ]
      ++ lib.optional pkgs.stdenv.hostPlatform.isLinux pkgs.procps;
    text = ''
      cd "''${DWP_DB:-${cfg.client}}"
      # A plain CHECKPOINT refuses while another client holds a write
      # transaction. FORCE CHECKPOINT would wait, but it blocks every new
      # transaction on the server meanwhile, so retry the plain one each
      # minute instead.
      #
      # The writer is either real work (a big import, regearing
      # everything, a long !ask change: dwp #197) or a stuck session
      # (2026-12-23: a client gone mid-transaction left its Quack session
      # holding one until the server restarted). Restarting would roll the
      # real work back, so tell them apart by the server's CPU: real work
      # runs in the server, a stuck session sits idle. Each 5 minutes the
      # writer stays, look at the CPU the server used meanwhile: under
      # QUIET seconds is a stuck session, so restart the server and try
      # once more; more is work, so keep waiting, for up to 2 hours, then
      # fail without restarting (tomorrow night tries again).
      QUIET=5
      checkpoint() {
        if out=$(duckdb -bail --init quack-init.sql < ${./maintenance.sql} 2>&1); then
          echo "$out"
          return 0
        fi
        echo "$out"
        grep -q 'other write transactions active' <<< "$out" || exit 1
        return 1
      }
      # "<pid> <cpu seconds>" for the server, or nothing.
      server_cpu() {
        local pid t d=0 s=0 x parts
        pid=$(${serverPid} 2>/dev/null) || return 0
        [[ "$pid" =~ ^[1-9][0-9]*$ ]] || return 0
        # ps time: [[dd-]hh:]mm:ss, macOS with hundredths.
        t=$(ps -o time= -p "$pid" 2>/dev/null | tr -d ' ') || return 0
        [ -n "$t" ] || return 0
        case $t in *-*) d=''${t%%-*}; t=''${t#*-} ;; esac
        t=''${t%%.*}
        IFS=: read -ra parts <<< "$t"
        for x in "''${parts[@]}"; do s=$((s * 60 + 10#$x)); done
        echo "$pid $((10#$d * 86400 + s))"
      }

      checkpoint && exit 0
      for window in $(seq 1 24); do
        before=$(server_cpu)
        for try in $(seq 1 5); do
          echo "writer active, retrying in 60s (wait $window, try $try)"
          sleep 60
          checkpoint && exit 0
        done
        after=$(server_cpu)
        read -r pid0 cpu0 <<< "''${before:-x x}"
        read -r pid1 cpu1 <<< "''${after:-x x}"
        if [ -z "$before" ] || [ -z "$after" ]; then
          echo "dwp-db-maintenance: writer still open; can't read the server's CPU, so not restarting it" >&2
          exit 1
        fi
        if [ "$pid0" != "$pid1" ]; then
          echo "server restarted meanwhile (pid $pid0 -> $pid1); waiting again"
          continue
        fi
        used=$((cpu1 - cpu0))
        if [ "$used" -lt "$QUIET" ]; then
          echo "dwp-db-maintenance: a write transaction is open but the server (pid $pid1) used ''${used}s of CPU in 5 minutes: a stuck session; restarting dwp-db" >&2
          ${restartServer}
          for _ in $(seq 24); do
            duckdb -bail --init quack-init.sql -c 'select 1' >/dev/null 2>&1 && break
            sleep 5
          done
          if checkpoint; then
            echo "dwp-db-maintenance: checkpointed after restarting dwp-db" >&2
            exit 0
          fi
          echo "dwp-db-maintenance: still a writer after restarting dwp-db" >&2
          exit 1
        fi
        echo "writer still open and the server used ''${used}s of CPU in 5 minutes: busy, not restarting"
      done
      echo "dwp-db-maintenance: a busy writer stayed open for 2 hours; not checkpointing tonight" >&2
      exit 1
    '';
  };
in
{
  options.services.dwp-db = with lib; {
    enable = mkEnableOption "the dwp database's Quack server";
    dir = mkOption {
      type = types.str;
      default = "${config.home.homeDirectory}/db/dwp";
      description = "Directory holding dwp.duckdb.";
    };
    listen = mkOption {
      type = types.str;
      # Not 9494, the big lake's port on dsstudio, so both can share a host.
      default = "quack:127.0.0.1:9495";
      description = "Quack listen URI. Keep it on localhost; put a TLS proxy in front.";
    };
    create = mkOption {
      type = types.bool;
      default = false;
      description = "Start with an empty dwp.duckdb when there is none, for a replica its first sync fills. Off, a missing file stops the server.";
    };
    tokenFile = mkOption {
      type = types.str;
      description = "File holding the Quack token clients attach with.";
    };
    memoryLimit = mkOption {
      type = types.str;
      default = "3GB";
      description = "DuckDB memory_limit for the session.";
    };
    threads = mkOption {
      type = types.int;
      default = 4;
      description = "DuckDB threads for the session.";
    };
    client = mkOption {
      type = types.str;
      default = "${config.home.homeDirectory}/.config/duckq/dwp";
      description = "DWP_DB for maintenance and backup: a directory whose quack-init.sql connects to this server.";
    };
    maintenance = mkOption {
      type = types.bool;
      default = true;
      description = "Run maintenance.sql nightly at 03:30.";
    };
    lease = {
      mqtt = mkOption {
        type = types.nullOr types.str;
        default = null;
        example = "100.119.138.16";
        description = "Broker holding the retained dwp/db/lease (aws1's); null: serve without checking.";
      };
      host = mkOption {
        type = types.str;
        default = "";
        example = "pitrick";
        description = "This host's name in the lease.";
      };
    };
    replicate = {
      enable = mkEnableOption "pushing this database to its replica (dwp's db/replicate --watch): right after writes, and at least every `every` seconds";
      every = mkOption {
        type = types.int;
        default = 600;
        description = "Seconds between pushes when no write is heard.";
      };
      mqtt = mkOption {
        type = types.str;
        default = "mqtt";
        description = "Broker the writers announce on (dwp/db/changed, dwp/publish/status).";
      };
      replica = mkOption {
        type = types.str;
        default = "${config.home.homeDirectory}/.config/duckq/replica";
        description = "DWP_REPLICA: a directory whose quack-init.sql connects to the replica (duckq's @replica).";
      };
      ok = mkOption {
        type = types.nullOr types.str;
        default = null;
        example = "aws1";
        description = "Broker to publish dwp/db/replica/ok (retained, epoch seconds) on after each good push; null for none.";
      };
    };
    backup = {
      enable = mkEnableOption "the nightly per-table Parquet copy (03:00) to S3 and full .duckdb.xz copy";
      dir = mkOption {
        type = types.str;
        default = "${config.home.homeDirectory}/db/dwp-bak";
        description = "Where tables/<table>.parquet and dwp.duckdb.xz are kept.";
      };
      remote = mkOption {
        type = types.str;
        example = "s3:backup.west.spy.net/dwp-db/";
        description = "rclone destination the Parquet files are synced to: this database's alone, since sync deletes what isn't in BACKUP_DIR/tables.";
      };
      rcloneConfig = mkOption {
        type = types.nullOr types.str;
        default = null;
        description = "RCLONE_CONFIG with the remote's credentials (null for rclone's default).";
      };
    };
  };

  config = lib.mkIf cfg.enable (lib.mkMerge [
    { assertions = [{
        assertion = cfg.lease.mqtt == null || cfg.lease.host != "";
        message = "services.dwp-db.lease.host must name this host when lease.mqtt is set";
      }]; }
    { home.packages = [ maintenance local ] ++ lib.optional cfg.backup.enable backup
        # dwp-failover (../failover), for hosts that take turns holding it.
        ++ lib.optional (cfg.lease.mqtt != null) tools; }

    (lib.mkIf pkgs.stdenv.hostPlatform.isLinux {
      systemd.user.services.dwp-db = {
        Unit = {
          Description = "dwp database Quack server";
          After = [ "sops-nix.service" ];
        };
        Service = {
          ExecStart = lib.getExe server;
          Restart = "always";
          RestartSec = 30;
          LimitNOFILE = 65536;
        };
        Install.WantedBy = [ "default.target" ];
      };
      systemd.user.services.dwp-db-backup = lib.mkIf cfg.backup.enable {
        Unit.Description = "dwp database backup (export to S3, full copy)";
        Service = {
          Type = "oneshot";
          ExecStart = lib.getExe backup;
          Environment = lib.optional (cfg.backup.rcloneConfig != null)
            "RCLONE_CONFIG=${cfg.backup.rcloneConfig}";
        };
      };
      systemd.user.timers.dwp-db-backup = lib.mkIf cfg.backup.enable {
        Unit.Description = "dwp database backup, nightly";
        Timer = {
          OnCalendar = "*-*-* 03:00:00";
          Persistent = true;
        };
        Install.WantedBy = [ "timers.target" ];
      };
      systemd.user.services.dwp-db-replicate = lib.mkIf cfg.replicate.enable {
        Unit = {
          Description = "dwp database push to its replica";
          After = [ "dwp-db.service" ];
        };
        Service = {
          ExecStart = lib.escapeShellArgs replicateCmd;
          Environment = [ "DWP_DB=${cfg.client}" "DWP_REPLICA=${cfg.replicate.replica}" ];
          Restart = "always";
          RestartSec = 60;
        };
        Install.WantedBy = [ "default.target" ];
      };
      systemd.user.services.dwp-db-maintenance = lib.mkIf cfg.maintenance {
        Unit.Description = "dwp database maintenance";
        Service = {
          Type = "oneshot";
          ExecStart = lib.getExe maintenance;
        };
      };
      systemd.user.timers.dwp-db-maintenance = lib.mkIf cfg.maintenance {
        Unit.Description = "dwp database maintenance, nightly";
        Timer = {
          OnCalendar = "*-*-* 03:30:00";
          Persistent = true;
        };
        Install.WantedBy = [ "timers.target" ];
      };
    })

    (lib.mkIf pkgs.stdenv.hostPlatform.isDarwin {
      launchd.agents.dwp-db = {
        enable = true;
        config = {
          Label = "pro.downwind.db";
          ProgramArguments = [ (lib.getExe server) ];
          RunAtLoad = true;
          KeepAlive = true;
          ThrottleInterval = 30;
          SoftResourceLimits.NumberOfFiles = 65536;
          HardResourceLimits.NumberOfFiles = 65536;
          StandardOutPath = "${config.home.homeDirectory}/Library/Logs/dwp-db.log";
          StandardErrorPath = "${config.home.homeDirectory}/Library/Logs/dwp-db.log";
        };
      };
      launchd.agents.dwp-db-backup = lib.mkIf cfg.backup.enable {
        enable = true;
        config = {
          Label = "pro.downwind.db-backup";
          ProgramArguments = [ (lib.getExe backup) ];
          StartCalendarInterval = [ { Hour = 3; Minute = 0; } ];
          EnvironmentVariables = lib.optionalAttrs (cfg.backup.rcloneConfig != null)
            { RCLONE_CONFIG = cfg.backup.rcloneConfig; };
          StandardOutPath = "${config.home.homeDirectory}/Library/Logs/dwp-db-backup.log";
          StandardErrorPath = "${config.home.homeDirectory}/Library/Logs/dwp-db-backup.log";
        };
      };
      launchd.agents.dwp-db-maintenance = lib.mkIf cfg.maintenance {
        enable = true;
        config = {
          Label = "pro.downwind.db-maintenance";
          ProgramArguments = [ (lib.getExe maintenance) ];
          StartCalendarInterval = [ { Hour = 3; Minute = 30; } ];
          StandardOutPath = "${config.home.homeDirectory}/Library/Logs/dwp-db-maintenance.log";
          StandardErrorPath = "${config.home.homeDirectory}/Library/Logs/dwp-db-maintenance.log";
        };
      };
    })
  ]);
}
