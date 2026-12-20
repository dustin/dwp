"""Put a CI build on Google Play's Internal testing: the phone bundle on the
phone track, the watch bundle on the Wear OS track (Wear OS is a dedicated form
factor in Play Console, so watches only see that track). Internal testing has
no review and no store listing checks, up to 100 testers.

    nix run ./apps/android#play-release                 # the newest green Android run
    nix run ./apps/android#play-release -- 49616373161  # that run
    nix run ./apps/android#play-release -- --notes "Buoys on the watch"
    nix run ./apps/android#play-release -- --dry-run    # upload and check, publish nothing

Needs a Google service account key with "Release to testing tracks" on the
app (apps/android/README.md, Google Play): ~/.config/dwp/play-service-account.json,
or the path in DWP_PLAY_KEY. Testers' devices update from Play by themselves.
"""

import argparse
import glob
import json
import os
import subprocess
import sys
import tempfile

from google.oauth2 import service_account
from googleapiclient.discovery import build
from googleapiclient.errors import HttpError
from googleapiclient.http import MediaFileUpload

PACKAGE = "pro.downwind.app"
REPO = "dustin/dwp"
GH = os.environ.get("DWP_GH", "gh")
KEY = os.environ.get("DWP_PLAY_KEY", os.path.expanduser("~/.config/dwp/play-service-account.json"))
# Which Play track each bundle goes on (form-factor tracks are "<form factor>:<track>").
TRACKS = {"phone": "internal", "wear": "wear:internal"}
KINDS = tuple(TRACKS)


def gh(*args):
    return subprocess.run([GH, *args], check=True, capture_output=True, text=True).stdout


def find_run(run_id):
    """(id, number) of the given run, else of the newest successful push run on main."""
    if run_id:
        r = json.loads(gh("api", f"repos/{REPO}/actions/runs/{run_id}"))
        if r.get("conclusion") != "success":
            sys.exit(f"Run {run_id} didn't succeed ({r.get('conclusion') or r.get('status')}).")
        return r["id"], r["run_number"]
    runs = json.loads(gh("run", "list", "-R", REPO, "-w", "Android", "-b", "main", "-e", "push",
                         "-s", "success", "-L", "1", "--json", "databaseId,number"))
    if not runs:
        sys.exit("No successful Android run on main.")
    return runs[0]["databaseId"], runs[0]["number"]


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("run", nargs="?", help="CI run id (default: the newest green Android run on main)")
    p.add_argument("--notes", help="what's new, shown to testers")
    p.add_argument("--dry-run", action="store_true", help="upload and validate, but publish nothing")
    a = p.parse_args()

    if not os.path.exists(KEY):
        sys.exit(f"No Play service account key at {KEY} (see apps/android/README.md, Google Play).")
    run, number = find_run(a.run)
    with tempfile.TemporaryDirectory() as tmp:
        try:
            gh("run", "download", str(run), "-R", REPO, "-n", "downwind-pro-play", "-D", tmp)
        except subprocess.CalledProcessError:
            sys.exit(f"Run {run} has no Play bundles (are the upload-key secrets set?).")
        bundles = {k: glob.glob(f"{tmp}/**/{k}-play.aab", recursive=True) for k in KINDS}
        if not all(bundles.values()):
            sys.exit(f"Run {run}'s artifact is missing a bundle: {bundles}")

        creds = service_account.Credentials.from_service_account_file(
            KEY, scopes=["https://www.googleapis.com/auth/androidpublisher"])
        edits = build("androidpublisher", "v3", credentials=creds, cache_discovery=False).edits()
        edit = edits.insert(packageName=PACKAGE, body={}).execute()["id"]
        print(f"Run {run} (#{number})")
        codes = {}
        for kind in KINDS:
            print(f"  uploading {kind}-play.aab…", flush=True)
            media = MediaFileUpload(bundles[kind][0], mimetype="application/octet-stream", resumable=True)
            codes[kind] = str(edits.bundles().upload(packageName=PACKAGE, editId=edit, media_body=media).execute()["versionCode"])
        release = {"name": f"1.0 ({number})"}
        if a.notes:
            release["releaseNotes"] = [{"language": "en-US", "text": a.notes}]

        def put(status):
            for kind, track in TRACKS.items():
                r = dict(release, status=status, versionCodes=[codes[kind]])
                edits.tracks().update(packageName=PACKAGE, editId=edit, track=track,
                                      body={"track": track, "releases": [r]}).execute()

        put("completed")
        if a.dry_run:
            edits.validate(packageName=PACKAGE, editId=edit).execute()
            edits.delete(packageName=PACKAGE, editId=edit).execute()
            print("Dry run: the bundles and tracks check out; nothing was published.")
            return
        try:
            edits.commit(packageName=PACKAGE, editId=edit).execute()
        except HttpError as e:
            # An app never released anywhere only takes drafts: roll them out in Play Console.
            if "draft" not in str(e).lower():
                raise
            put("draft")
            edits.commit(packageName=PACKAGE, editId=edit).execute()
            print(f"  Internal testing: {release['name']} saved as a draft; roll it out in Play Console")
            return
        print(f"  Internal testing: {release['name']} rolled out (phone {codes['phone']} on internal, watch {codes['wear']} on wear:internal)")
        print("Testers get it from Play within the hour.")


if __name__ == "__main__":
    main()
