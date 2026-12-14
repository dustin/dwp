"""What the app that recorded a run saw: the GPX's dwp:recorder block
(apps/apple DwpFeed RunRecord.recorderXML), as rows for run_recorder
(schema.sql). Events are (ts, kind, detail, None, None); each GPS gap is
(from, 'gap', None, to, heart rate samples in it). A GPX from anything
else has none.

    <metadata>...<extensions><dwp:recorder>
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
