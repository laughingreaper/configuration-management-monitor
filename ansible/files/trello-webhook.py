import json
import logging
import os
from http.server import BaseHTTPRequestHandler, HTTPServer
from urllib.error import HTTPError, URLError
from urllib.request import Request, urlopen


BOARD = "Qh9k5OtH"
NEEDS_ATTENTION = "6ae3910716239f2a91a2d2f5"
DOWN_NODES = "6b0c944881e7f6233366e1e6"
ARCHIVE = "6b0c98774e3268a53b355aac"
ALERT_LISTS = {
    "Target Down": DOWN_NODES,
    "High CPU Usage": NEEDS_ATTENTION,
    "High Memory Usage": NEEDS_ATTENTION,
    "Low Disk Space": NEEDS_ATTENTION,
}
RECOVERY_HEADING = "\n\nMonitoring recovery: "


def trello(method, path, data=None):
    key = os.environ["TRELLO_API_KEY"]
    token = os.environ["TRELLO_TOKEN"]
    request = Request(
        "https://api.trello.com/1/" + path,
        data=json.dumps(data).encode() if data is not None else None,
        headers={
            "Authorization": f'OAuth oauth_consumer_key="{key}", oauth_token="{token}"',
            "Content-Type": "application/json",
        },
        method=method,
    )
    with urlopen(request, timeout=5) as response:
        return json.load(response)


def track_alert(alert):
    labels = alert["labels"]
    alert_name = labels.get("alertname")
    destination = ALERT_LISTS.get(alert_name)
    if not destination or labels.get("job") != "node-exporter":
        return
    status = alert["status"]
    if status not in {"firing", "resolved"}:
        return

    marker = f'Monitoring incident: {alert["fingerprint"]}/{alert["startsAt"]}'
    cards = trello("GET", f"boards/{BOARD}/cards?filter=all&fields=desc,idList")
    card = next((card for card in cards if marker in card["desc"].splitlines()), None)
    if status == "resolved":
        if card:
            updates = {}
            if RECOVERY_HEADING not in card["desc"]:
                updates["desc"] = card["desc"] + RECOVERY_HEADING + alert["endsAt"]
            if card["idList"] != ARCHIVE:
                updates["idList"] = ARCHIVE
            if updates:
                trello("PUT", f'cards/{card["id"]}', updates)
        return
    if card:
        return

    target = labels["instance"]
    summary = alert.get("annotations", {}).get("summary", "")
    trello("POST", "cards", {
        "idList": destination,
        "name": f"{alert_name} — {target}",
        "desc": f"{summary}\n\nTarget: {target}\nStarted: {alert['startsAt']}\n\n{marker}",
    })


class Webhook(BaseHTTPRequestHandler):
    def do_POST(self):
        if self.path != "/alerts":
            self.send_error(404)
            return
        try:
            size = int(self.headers.get("Content-Length", "0"))
            if not 0 < size <= 262_144:
                raise ValueError("Invalid body length")
            alerts = json.loads(self.rfile.read(size))["alerts"]
            if not isinstance(alerts, list):
                raise ValueError("Invalid alerts")
            for alert in alerts:
                track_alert(alert)
        except (ValueError, KeyError, TypeError, AttributeError):
            self.send_error(400)
            return
        except HTTPError as error:
            logging.error("Trello API returned HTTP %s", error.code)
            self.send_error(502)
            return
        except (URLError, TimeoutError):
            logging.error("Trello API connection failed")
            self.send_error(502)
            return
        self.send_response(204)
        self.end_headers()


if __name__ == "__main__":
    HTTPServer(("0.0.0.0", 8080), Webhook).serve_forever()
