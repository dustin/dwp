"""What the app that recorded a run saw: the GPX's dwp:recorder block
(apps/apple DwpFeed RunRecord.recorderXML), as rows for run_recorder
(schema.sql). Events are (ts, kind, detail, None, None); each GPS gap is
(from, 'gap', None, to, heart rate samples in it). A GPX from anything
else has none.

The apps (dwp #100) also say what the run was in a dwp:run block beside
it: run_info reads whether it was a downwinder and the gear of kinds
other than foil and board (those come with the upload itself).

    <metadata>...<extensions><dwp:run activity="wing" downwind="false">
      <dwp:gear kind="wing">Duotone 5m</dwp:gear>
    </dwp:run><dwp:recorder>
      <dwp:event time="..." kind="suspended">the app didn't run for 40 s</dwp:event>
      <dwp:gap from="..." to="..." seconds="58" beats="1"/>
    </dwp:recorder></extensions></metadata>
"""

import xml.etree.ElementTree as ET

NS = "https://downwind.pro/xmlschemas/recorder/v1"


def rows(path):
    """[(ts, kind, detail, until_ts, beats)], times as the GPX's ISO text."""
    out = []
    for el in ET.parse(path).getroot().iter():
        if el.tag == f"{{{NS}}}event":
            out.append((el.get("time"), el.get("kind"), (el.text or "").strip() or None, None, None))
        elif el.tag == f"{{{NS}}}gap":
            beats = el.get("beats")
            out.append((el.get("from"), "gap", None, el.get("to"), int(beats) if beats else None))
    return [r for r in out if r[0] and r[1]]


def run_info(path):
    """(downwind, gear) from the GPX's dwp:run block: downwind True, False
    or None (not said), gear [(kind, name)] (empty when none)."""
    for el in ET.parse(path).getroot().iter(f"{{{NS}}}run"):
        dw = (el.get("downwind") or "").strip().lower()
        gear = [(g.get("kind").strip().lower(), g.text.strip())
                for g in el.iter(f"{{{NS}}}gear")
                if g.get("kind") and (g.text or "").strip()]
        return {"true": True, "false": False}.get(dw), gear
    return None, []


def run_activity(path):
    """The activity slug the GPX's dwp:run block names, lower case, or None.
    It wins over <type>, where the apps' "sup" has always meant a SUP foil."""
    for el in ET.parse(path).getroot().iter(f"{{{NS}}}run"):
        a = (el.get("activity") or "").strip().lower()
        return a or None
    return None
