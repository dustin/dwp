"""A device's whole view of itself, carried in every signed /app reply
(API.md), so the apps never poll for it:

    {account, mine, uploads, export}

account and mine are run_events' (link status; the group's latest plans,
outcomes and ratings for today and yesterday), uploads the rider's last
UPLOADS uploads (an unlinked device's own), export the rider's latest data
export or null.
"""

import json

import app_exports
import app_uploads
import run_events
from run_events import Refused, person_of

UPLOADS = 10


def person(body):
    """The person who signed body. Only call once a handler has verified it."""
    try:
        return person_of(json.loads(body)["key"])[0]
    except (ValueError, KeyError, TypeError) as e:
        raise Refused("body must be a JSON object with the device's key") from e


def of(db, who, now=None):
    p = db.execute("SELECT rider FROM people WHERE person = ?", (who,)).fetchone()
    rider = p["rider"] if p else None
    uploads = db.execute("SELECT * FROM uploads WHERE person = ? OR (? IS NOT NULL AND rider = ?)"
                         " ORDER BY received DESC LIMIT ?", (who, rider, rider, UPLOADS))
    export = db.execute("SELECT * FROM exports WHERE rider = ? ORDER BY requested DESC LIMIT 1",
                        (rider,)).fetchone() if rider else None
    return {"account": run_events.account(db, who),
            "mine": run_events.mine(db, who, now),
            "uploads": [app_uploads.shown(r) for r in uploads],
            "export": app_exports.shown(export)}
