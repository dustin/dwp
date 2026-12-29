"""dwp-api's app work, apart from the Matrix bot (dwp-importer runs it;
see UNITS.md): phone uploads, exports, queued edits, trims, gear, glitches
and splits from the apps and the rider sites arrive over MQTT
(api_link.py, live/API.md) and are done here. Nothing here needs Matrix:
what the rooms should hear goes out as events on dwp/events/<kind>, and
the bot (or any other observer) posts them.

Events:
  imported  {id, rider, run, url, source, text, html}: an app upload became a run
  notice    {id, text}: something a person should look at (the admin room)

The bot keeps its own link for what is a conversation in a room: device
claims, admins' changes from the app, live run posts, held pushes.

    work = app_work.start("100.119.138.16", 1883, "~/.local/state/dwp-importer")
"""

import json
import os
import tempfile
import threading

import api_link
import app_exports
import edits
import phone_uploads
from common import Unavailable, log, strict
from run_edits import app_gear, app_gear_edit, app_glitch, app_split, app_trim

CLIENT = "dwp-importer-api"  # stable: the broker keeps this session for whichever host runs it
SUBSCRIBE = ("dwp/api/upload", "dwp/api/export", "dwp/api/edit", "dwp/api/trim", "dwp/api/glitch",
             "dwp/api/gear", "dwp/api/split", "dwp/api/run-gear", "dwp/api/result")


class Requests:
    """Trims, a run's gear, glitches, splits and gear changes are kept by
    dwp-api and sent again until we say done (dwp #214). Each is done once:
    the ids done are remembered across restarts, so a resend after our
    answer was lost is only answered again. While the database is away
    (dwp #226) a request isn't done or answered: it waits here and is tried
    again every RETRY seconds, in the order they came (and dwp-api sends it
    again when we connect, should we restart meanwhile)."""

    KEEP = 1000
    RETRY = 60

    def __init__(self, path, command, say=None):
        self.path, self.command, self.say = path, command, say or (lambda text: None)
        self.lock = threading.Lock()
        try:
            with open(path) as f:
                self.done = dict.fromkeys(json.load(f))
        except (OSError, ValueError):
            self.done = {}
        self.waiting = {}  # request id: (handle, msg), in the order they came
        self.timer = None
        self.doing = threading.Lock()  # one request at a time, from a message or a retry

    def save(self):
        tmp = self.path + ".tmp"
        with open(tmp, "w") as f:
            json.dump(list(self.done)[-self.KEEP:], f)
        os.replace(tmp, self.path)

    def once(self, handle):
        """handle, done at most once per request id; a message from before
        requests were kept (no id) is just handled."""
        return lambda msg: self.attempt(handle, msg)

    def attempt(self, handle, msg):
        """Do one request: done and answered, or (the database away) left
        waiting, unanswered; False then."""
        rid = msg.get("request")
        with self.lock:
            seen = rid in self.done
            if rid and not seen and rid in self.waiting and self.waiting[rid][1] is not msg:
                return None  # a resend of one already waiting here: its turn comes
        if not seen:
            try:
                with self.doing, strict():  # a read that fails is never taken for an answer (dwp #226)
                    handle(msg)
            except Unavailable as e:
                log(f"app work: request {rid}: database away, tried again in {self.RETRY} s: {e}")
                if rid:
                    with self.lock:
                        self.waiting.setdefault(rid, (handle, msg))
                    self.retry_soon()
                return False
            except Exception as e:  # noqa: BLE001 - answered anyway, or it would come back forever
                log(f"app work: request {rid}: {e!r}")
                self.say(f"⚠️ A request from the apps failed and won't be tried again: {e!r}")
            if rid:
                with self.lock:
                    self.waiting.pop(rid, None)
                    self.done[rid] = None
                    self.save()
        if rid:
            self.command("done", {"request": rid})
        return True

    def retry_soon(self):
        with self.lock:
            if self.timer:
                return
            self.timer = threading.Timer(self.RETRY, self.retry_now)
            self.timer.daemon = True
            self.timer.start()

    def retry_now(self):
        """The waiting requests again, oldest first, stopping at the first
        that finds the database still away."""
        with self.lock:
            self.timer = None
            todo = list(self.waiting.values())
        for handle, msg in todo:
            if self.attempt(handle, msg) is False:
                break


def start(host, port, state_dir, export_upload=None, export_link=None, tmp_dir=None, find_lost=True):
    """Start the link and its handlers; the link."""
    state_dir = os.path.expanduser(state_dir)
    os.makedirs(state_dir, exist_ok=True)
    tmp_dir = tmp_dir or tempfile.mkdtemp(prefix="dwp-app-work-")
    link = api_link.ApiLink(host, port, state_dir, {}, log=log, client=CLIENT, subscribe=SUBSCRIBE)

    def notice(text):
        log(f"app work: {text}")
        link.event("notice", {"text": text})

    uploads = phone_uploads.Uploads(os.path.join(state_dir, "app-uploads.json"), link.command,
                                    lambda body: link.event("imported", body), notice)
    once = Requests(os.path.join(state_dir, "requests-done.json"), link.command, notice).once
    handlers = {
        "upload": uploads.on,
        "trim": once(lambda msg: app_trim(msg, notice)),  # undo / auto trim from the apps' run page (#142)
        "run-gear": once(lambda msg: app_gear(msg, notice)),  # a run's gear from the signed-in site (#97)
        "glitch": once(lambda msg: app_glitch(msg, notice)),  # top-speed glitch from the signed-in site (#112)
        "gear": once(lambda msg: app_gear_edit(msg, notice)),  # gear added, renamed, retired, for (#107)
        "split": once(lambda msg: app_split(msg, notice)),  # split / join from the signed-in site (#148)
        # queued from/to edits (#175): settled, answered, published once a burst is over
        "edit": edits.Edits(lambda eid, out: link.command("edit", {"edit": eid, **out}), notice).on,
    }
    if export_upload and export_link:
        handlers["export"] = app_exports.Exports(os.path.join(state_dir, "app-exports.json"), link.command,
                                                 export_upload, export_link, tmp_dir).on
    link.handlers.update(handlers)
    link.start()
    if find_lost:  # app runs the database lost since they imported (dwp #123)
        threading.Thread(target=phone_uploads.find_lost, args=(notice,), name="find-lost-app",
                         daemon=True).start()
    log(f"app work: linked to dwp-api's broker {host}:{port} as {CLIENT}, state in {state_dir}")
    return link
