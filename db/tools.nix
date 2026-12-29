# The database tools that work from any host (cam-ingest, forecast-ingest, current-ingest,
# wind-ingest, publish, publishd, replicate, failover, update-buoys),
# with what they need on PATH (python3, DuckDB 2.0, rclone, curl, nc, and
# node with d3 for publish's app-json.mjs, which runs the web's code from
# ../web/lib), so a service on
# any host can run them without a checkout. They still find the database the
# usual way: DWP_DB (default ~/.config/duckq/dwp, which nixos-configs' duckq
# renders) holding quack-init.sql.
#
# duckdb must be 2.0 (the database and quack are 2.0); cams/hm-module.nix
# passes ../nix/duckdb.nix's when pkgs' is older.
{ lib, stdenvNoCC, callPackage, python3, duckdb, rclone, nodejs, curl, netcat-openbsd, coreutils, gnused, gnugrep, tzdata, cacert, makeWrapper }:

let d3 = callPackage ../nix/d3.nix { };
in
stdenvNoCC.mkDerivation {
  pname = "dwp-db-tools";
  version = "0";
  src = lib.fileset.toSource {
    # The repository's root, so web/lib sits beside db/ as in a checkout.
    root = ../.;
    fileset = lib.fileset.unions [
      ../web/lib/node-web.mjs ../web/lib/components
      ./app-json.mjs ./cam-ingest ./forecast-ingest ./current-ingest ./wind-ingest ./run-events-sync ./publish ./publishd ./dwp_publish.py ./dwp_mqtt.py
      ./beach_land.py ./nearest_land.py ./coastline.parquet ./route_geom.py
      ./replicate ./failover ./schema.sql
      ./export-lists.sql
      ./update-buoys ./api-backup ./swell/collect ./swell/update.sql ./swell/stdmet.sql ./swell/recent-export.sql
      ./cams/cams.py
    ];
  };
  nativeBuildInputs = [ makeWrapper ];
  installPhase = ''
    mkdir -p $out/share/dwp $out/bin
    cp -r . $out/share/dwp/
    share=$out/share/dwp/db
    for t in cam-ingest forecast-ingest current-ingest wind-ingest run-events-sync publish publishd replicate failover; do
      makeWrapper ${python3}/bin/python3 $out/bin/dwp-$t \
        --add-flags $share/$t \
        --prefix PATH : ${lib.makeBinPath [ duckdb rclone nodejs ]} \
        --set-default DWP_D3 ${d3} \
        --set-default TZDIR ${tzdata}/share/zoneinfo \
        --set-default SSL_CERT_FILE ${cacert}/etc/ssl/certs/ca-bundle.crt
    done
    # update-buoys and swell/collect are shell scripts that run their
    # neighbours (./forecast-ingest, ./publish) from this share dir.
    makeWrapper $share/update-buoys $out/bin/dwp-update-buoys \
      --prefix PATH : ${lib.makeBinPath [ python3 duckdb rclone nodejs curl netcat-openbsd coreutils gnused gnugrep ]} \
      --set-default DWP_D3 ${d3} \
      --set-default TZDIR ${tzdata}/share/zoneinfo \
      --set-default SSL_CERT_FILE ${cacert}/etc/ssl/certs/ca-bundle.crt
  '';
  meta.mainProgram = "dwp-cam-ingest";
}
