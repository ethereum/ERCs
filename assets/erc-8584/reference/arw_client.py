#!/usr/bin/env python3
"""Agent Random Walk reading client, Python implementation.

Written independently of the JavaScript client, from the specification text.
It reads the onchain entry of an environment, checks the descriptor document
against it, and reads entries and places over the "https-json" transport,
version 1. It returns normalized results; it holds no walker logic.

Dependencies: Python 3.9 or later, standard library only.

Command line:
    arw_client.py --rpc <chainId>=<url> [--allow-loopback-http] --script steps.json
where steps.json is {"steps": [{"op": "resolve"|"describe"|"entry", "env": {...}}
or {"op": "place", "place": {...}}, ...]}. Prints the list of results as JSON.
"""

import argparse
import base64
import hashlib
import json
import re
import sys
import urllib.error
import urllib.parse
import urllib.request

SELECTOR_RESOLVE = "5c23bdf5"  # resolve(bytes32)
RESPONSE_STATUS = ("OK", "ADMISSION_REQUIRED", "NOT_FOUND", "UNAVAILABLE", "STALE_VIEW")
COVERAGE = ("complete", "page", "sample", "truncated")
VISIBILITY = ("full", "summary", "none")
MAX_BYTES = 1 << 20

HEX40 = re.compile(r"^0x[0-9a-fA-F]{40}$")
HEX64 = re.compile(r"^0x[0-9a-fA-F]{64}$")
DEC = re.compile(r"^(0|[1-9][0-9]*)$")
UNRESERVED = set(b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")


# ---------------------------------------------------------------- references

def normalize_env(env):
    if not isinstance(env, dict):
        return None
    chain = env.get("chainId")
    if isinstance(chain, int) and not isinstance(chain, bool) and 0 <= chain <= 2**53 - 1:
        chain = str(chain)
    if not isinstance(chain, str) or not DEC.match(chain):
        return None
    resolver = env.get("resolver")
    ident = env.get("environmentId")
    if not isinstance(resolver, str) or not HEX40.match(resolver):
        return None
    if not isinstance(ident, str) or not HEX64.match(ident):
        return None
    return {"chainId": chain, "resolver": resolver.lower(), "environmentId": ident.lower()}


def normalize_place(ref, base_env):
    if not isinstance(ref, dict):
        return None
    local = ref.get("localId")
    if not isinstance(local, str) or len(local) == 0 or len(local.encode("utf-8")) > 256:
        return None
    env = base_env if "env" not in ref else normalize_env(ref["env"])
    if not env:
        return None
    return {"env": env, "localId": local}


def env_key(env):
    return env["chainId"] + ":" + env["resolver"] + ":" + env["environmentId"]


def place_key(place):
    return env_key(place["env"]) + ":" + place["localId"]


# ----------------------------------------------------------------------- ABI

def decode_resolve(hexdata):
    """Decodes (uint8 status, uint64 version, bytes32 digest, string uri)."""
    if not isinstance(hexdata, str) or not re.match(r"^0x([0-9a-fA-F]{2})*$", hexdata):
        raise ValueError("not hex")
    raw = bytes.fromhex(hexdata[2:])
    if len(raw) < 160:
        raise ValueError("short return data")
    word = lambda i: raw[i * 32:(i + 1) * 32]
    status = int.from_bytes(word(0), "big")
    version = int.from_bytes(word(1), "big")
    if status > 255:
        raise ValueError("status out of range")
    if version > 0xFFFFFFFFFFFFFFFF:
        raise ValueError("version out of range")
    if int.from_bytes(word(3), "big") != 128:
        raise ValueError("unexpected string offset")
    length = int.from_bytes(word(4), "big")
    if length > len(raw) - 160:
        raise ValueError("string exceeds return data")
    uri = raw[160:160 + length].decode("utf-8")
    return {"status": status, "version": str(version), "descriptorDigest": "0x" + word(2).hex(), "descriptorURI": uri}


# ----------------------------------------------------------------- transport

def expand_place_template(template, local_id):
    out = []
    for byte in local_id.encode("utf-8"):
        out.append(chr(byte) if byte in UNRESERVED else "%%%02X" % byte)
    return template.replace("{localId}", "".join(out))


def is_loopback(host):
    return host in ("127.0.0.1", "localhost", "::1", "[::1]")


class _NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


_OPENER = urllib.request.build_opener(_NoRedirect)


def default_fetch(url, method="GET", headers=None, body=None, timeout=15):
    """Returns (status, bytes). Raises on network failure."""
    req = urllib.request.Request(url, data=body, method=method, headers=headers or {})
    try:
        with _OPENER.open(req, timeout=timeout) as res:
            return res.status, res.read(MAX_BYTES + 1)
    except urllib.error.HTTPError as err:
        return err.code, b""


def _reject_constant(_name):
    raise ValueError("non-finite number")


def _parse_json(data):
    return json.loads(data.decode("utf-8"), parse_constant=_reject_constant)


def view_of(view):
    if not isinstance(view, dict) or not isinstance(view.get("id"), str) or view.get("coverage") not in COVERAGE:
        return None
    nxt = view.get("next")
    return {
        "id": view["id"],
        "coverage": view["coverage"],
        "fromStart": view.get("fromStart") is True,
        "next": nxt if isinstance(nxt, str) and len(nxt) > 0 else None,
    }


def conclude_exits(pages):
    if len(pages) == 0:
        return "UNKNOWN", False, []
    first = pages[0]["view"]
    for page in pages:
        if page["view"]["id"] != first["id"] or page["view"]["coverage"] != first["coverage"]:
            return "STALE_VIEW", False, []
    links = [link for page in pages for link in page["links"]]
    complete = False
    if first["coverage"] == "complete":
        complete = len(pages) == 1
    elif first["coverage"] == "page":
        complete = first["fromStart"] is True and pages[-1]["view"]["next"] is None
    if links:
        return "HAS_VISIBLE_EXIT", complete, links
    return ("NO_VISIBLE_EXITS" if complete else "UNKNOWN"), complete, links


class ArwClient:
    def __init__(self, rpc=None, resolve_fn=None, fetch_fn=None, allow_loopback_http=False,
                 headers_by_env=None, max_pages=16):
        self.rpc = rpc or {}
        self.resolve_fn = resolve_fn
        self.fetch_fn = fetch_fn or default_fetch
        self.allow_loopback_http = allow_loopback_http
        self.headers_by_env = headers_by_env or {}
        self.max_pages = max_pages
        self._descriptors = {}
        self._rpc_id = 0

    # ------------------------------------------------------------------ E1

    def _read_resolver(self, env):
        if self.resolve_fn:
            return self.resolve_fn(env)
        url = self.rpc.get(env["chainId"])
        if not url:
            raise ValueError("no RPC endpoint for chain " + env["chainId"])

        def call(method, params):
            self._rpc_id += 1
            body = json.dumps({"jsonrpc": "2.0", "id": self._rpc_id, "method": method, "params": params}).encode()
            status, data = self.fetch_fn(url, method="POST", headers={"content-type": "application/json"}, body=body)
            if status != 200:
                raise ValueError("rpc http %d" % status)
            answer = json.loads(data.decode("utf-8"))
            if "error" in answer or not isinstance(answer.get("result"), str):
                raise ValueError("rpc error")
            return answer["result"]

        if str(int(call("eth_chainId", []), 16)) != env["chainId"]:
            raise ValueError("wrong chain")
        data = "0x" + SELECTOR_RESOLVE + env["environmentId"][2:]
        return decode_resolve(call("eth_call", [{"to": env["resolver"], "data": data}, "latest"]))

    def resolve(self, env_ref):
        env = normalize_env(env_ref)
        if not env:
            return {"request": "NOT_FOUND", "detail": "invalid-reference", "environment": None}
        try:
            r = self._read_resolver(env)
        except Exception:
            return {"request": "UNAVAILABLE", "detail": "rpc-failure", "environment": env}
        base = {"environment": env, "status": r["status"], "version": str(r["version"])}
        if r["status"] == 0:
            return dict(request="NOT_FOUND", detail="resolver-unset", **base)
        if r["status"] == 2:
            return dict(request="UNAVAILABLE", detail="resolver-suspended", **base)
        if r["status"] == 3:
            return dict(request="RETIRED", detail="resolver-retired", **base)
        if r["status"] != 1:
            return dict(request="UNAVAILABLE", detail="resolver-unknown-status", **base)
        return dict(request="OK", detail=None, descriptorDigest=str(r["descriptorDigest"]).lower(),
                    descriptorURI=r["descriptorURI"], **base)

    def _fetch_bytes(self, url, env):
        try:
            parts = urllib.parse.urlsplit(url)
        except ValueError:
            return {"request": "UNAVAILABLE", "detail": "invalid-url"}
        if parts.scheme == "data":
            try:
                head, _, payload = url[5:].partition(",")
                if head.lower().endswith(";base64"):
                    data = base64.b64decode(payload, validate=False)
                else:
                    data = urllib.parse.unquote_to_bytes(payload)
                return {"request": "OK", "bytes": data}
            except Exception:
                return {"request": "UNAVAILABLE", "detail": "invalid-url"}
        host = parts.hostname or ""
        if not (parts.scheme == "https" or (parts.scheme == "http" and self.allow_loopback_http and is_loopback(host))):
            return {"request": "UNAVAILABLE", "detail": "unsupported-scheme"}
        headers = {"accept": "application/json"}
        if env is not None:
            headers.update(self.headers_by_env.get(env_key(env), {}))
        try:
            status, data = self.fetch_fn(url, method="GET", headers=headers)
        except Exception:
            return {"request": "UNAVAILABLE", "detail": "network"}
        if status == 200:
            if len(data) > MAX_BYTES:
                return {"request": "UNAVAILABLE", "detail": "too-large"}
            return {"request": "OK", "bytes": data}
        if status in (401, 403):
            return {"request": "ADMISSION_REQUIRED", "detail": "http-status"}
        if status in (404, 410):
            return {"request": "NOT_FOUND", "detail": "http-status"}
        return {"request": "UNAVAILABLE", "detail": "http-status"}

    def describe(self, env_ref):
        r = self.resolve(env_ref)
        if r["request"] != "OK":
            return r
        env = r["environment"]
        cache_key = env_key(env) + "@" + r["version"]
        if cache_key in self._descriptors:
            return self._descriptors[cache_key]

        def fail(request, detail):
            return {"request": request, "detail": detail, "environment": env, "status": r["status"], "version": r["version"]}

        got = self._fetch_bytes(r["descriptorURI"], None)
        if got["request"] != "OK":
            return fail("UNAVAILABLE", "descriptor-unreachable")
        data = got["bytes"]
        if "0x" + hashlib.sha256(data).hexdigest() != r["descriptorDigest"]:
            return fail("INVALID_DESCRIPTION", "descriptor-digest-mismatch")
        if data[:3] == b"\xef\xbb\xbf":
            return fail("INVALID_DESCRIPTION", "descriptor-not-json")
        try:
            d = _parse_json(data)
        except Exception:
            return fail("INVALID_DESCRIPTION", "descriptor-not-json")
        if not isinstance(d, dict):
            return fail("INVALID_DESCRIPTION", "descriptor-not-json")
        if d.get("arw") != "1":
            return fail("UNAVAILABLE", "unsupported-version")
        me = normalize_env(d.get("environment"))
        if not me or env_key(me) != env_key(env):
            return fail("INVALID_DESCRIPTION", "descriptor-self-reference-mismatch")
        transport = None
        transports = d.get("transports")
        for t in transports if isinstance(transports, list) else []:
            if (isinstance(t, dict) and t.get("type") == "https-json" and t.get("version") == "1"
                    and isinstance(t.get("entry"), str) and isinstance(t.get("place"), str)
                    and "{localId}" in t["place"]):
                transport = t
                break
        if not transport:
            return fail("UNAVAILABLE", "no-supported-transport")
        out = {
            "request": "OK",
            "detail": None,
            "environment": env,
            "status": r["status"],
            "version": r["version"],
            "name": d["name"] if isinstance(d.get("name"), str) else None,
            "transport": {"type": "https-json", "version": "1", "entry": transport["entry"], "place": transport["place"]},
        }
        self._descriptors[cache_key] = out
        return out

    def _document(self, url, env):
        got = self._fetch_bytes(url, env)
        if got["request"] != "OK":
            return {"request": got["request"], "detail": got["detail"]}
        try:
            j = _parse_json(got["bytes"])
        except Exception:
            return {"request": "UNAVAILABLE", "detail": "not-json"}
        if not isinstance(j, dict):
            return {"request": "UNAVAILABLE", "detail": "not-json"}
        if j.get("arw") != "1":
            return {"request": "UNAVAILABLE", "detail": "unsupported-version"}
        if j.get("status") not in RESPONSE_STATUS:
            return {"request": "UNAVAILABLE", "detail": "unknown-status"}
        me = normalize_env(j.get("environment"))
        if not me or env_key(me) != env_key(env):
            return {"request": "UNAVAILABLE", "detail": "invalid-response"}
        if j["status"] != "OK":
            return {"request": j["status"], "detail": "response-status"}
        return {"request": "OK", "detail": None, "body": j, "url": url}

    # ------------------------------------------------------------------ E2

    def entry(self, env_ref):
        d = self.describe(env_ref)
        if d["request"] != "OK":
            return {"request": d["request"], "detail": d["detail"], "environment": d.get("environment")}
        env = d["environment"]
        pages = []
        url = d["transport"]["entry"]
        page_error = None
        first = None
        while url and len(pages) < self.max_pages:
            doc = self._document(url, env)
            if doc["request"] != "OK":
                if not pages:
                    return {"request": doc["request"], "detail": doc["detail"], "environment": env}
                page_error = doc["request"]
                break
            view = view_of(doc["body"].get("view"))
            if not view or not isinstance(doc["body"].get("places"), list):
                if not pages:
                    return {"request": "UNAVAILABLE", "detail": "invalid-response", "environment": env}
                page_error = "UNAVAILABLE"
                break
            if first is None:
                first = doc["body"]["view"]
            pages.append({"view": view, "items": doc["body"]["places"]})
            url = urllib.parse.urljoin(doc["url"], view["next"]) if view["coverage"] == "page" and view["next"] else None
        v0 = pages[0]["view"]
        stale = page_error == "STALE_VIEW" or any(
            p["view"]["id"] != v0["id"] or p["view"]["coverage"] != v0["coverage"] for p in pages)
        skipped = 0
        places = []
        if not stale:
            for page in pages:
                for item in page["items"]:
                    ref = normalize_place(item, env)
                    if ref:
                        places.append(ref)
                    else:
                        skipped += 1
        last = pages[-1]["view"]
        if v0["coverage"] == "complete":
            whole = len(pages) == 1
        elif v0["coverage"] == "page":
            whole = v0["fromStart"] is True and last["next"] is None
        else:
            whole = False
        return {
            "request": "STALE_VIEW" if stale else "OK",
            "detail": "stale-view" if stale else None,
            "environment": env,
            "view": {"id": v0["id"],
                     "selection": first.get("selection") if isinstance(first.get("selection"), str) else None,
                     "coverage": v0["coverage"]},
            "pages": len(pages),
            "pageError": page_error,
            "complete": (not stale) and (page_error is None) and whole,
            "places": places,
            "skipped": skipped,
        }

    # ------------------------------------------------------------ E3 to E6

    def place(self, place_ref):
        env0 = normalize_env(place_ref.get("env")) if isinstance(place_ref, dict) and place_ref.get("env") else None
        ref = normalize_place(place_ref, env0)
        if not ref:
            return {"request": "NOT_FOUND", "detail": "invalid-reference", "place": None}
        d = self.describe(ref["env"])
        if d["request"] != "OK":
            return {"request": d["request"], "detail": d["detail"], "place": ref}
        env = d["environment"]
        url = expand_place_template(d["transport"]["place"], ref["localId"])
        doc = self._document(url, env)
        if doc["request"] != "OK":
            return {"request": doc["request"], "detail": doc["detail"], "place": ref}
        b = doc["body"]
        if not isinstance(b.get("place"), dict) or b["place"].get("localId") != ref["localId"]:
            return {"request": "UNAVAILABLE", "detail": "invalid-response", "place": ref}

        raw_pages = []
        page_error = None
        exits = b.get("exits") if isinstance(b.get("exits"), dict) else None
        view = view_of(exits.get("view")) if exits else None
        if view and isinstance(exits.get("links"), list):
            raw_pages.append({"view": view, "links": exits["links"]})
            nxt = urllib.parse.urljoin(doc["url"], view["next"]) if view["coverage"] == "page" and view["next"] else None
            while nxt and len(raw_pages) < self.max_pages:
                pd = self._document(nxt, env)
                if pd["request"] != "OK":
                    page_error = pd["request"]
                    break
                pe = pd["body"].get("exits") if isinstance(pd["body"].get("exits"), dict) else None
                pv = view_of(pe.get("view")) if pe else None
                pp = pd["body"].get("place")
                if (not pv or not isinstance(pe.get("links"), list) or not isinstance(pp, dict)
                        or pp.get("localId") != ref["localId"]):
                    page_error = "UNAVAILABLE"
                    break
                raw_pages.append({"view": pv, "links": pe["links"]})
                nxt = urllib.parse.urljoin(pd["url"], pv["next"]) if pv["coverage"] == "page" and pv["next"] else None

        here = place_key(ref)
        skipped = {"foreign": 0, "invalid": 0, "inactive": 0}
        links = []
        pages = []
        for page in raw_pages:
            usable = []
            for raw in page["links"]:
                to = normalize_place(raw.get("to"), env) if isinstance(raw, dict) else None
                rel = raw.get("rel") if isinstance(raw, dict) else None
                if not to or not isinstance(rel, str) or len(rel) == 0:
                    skipped["invalid"] += 1
                    continue
                if "from" in raw:
                    origin_place = normalize_place(raw["from"], env)
                    if not origin_place:
                        skipped["invalid"] += 1
                        continue
                    if place_key(origin_place) != here:
                        skipped["foreign"] += 1
                        continue
                state = raw["state"] if isinstance(raw.get("state"), str) else "active"
                link = {"rel": rel, "to": to,
                        "origin": raw["origin"] if isinstance(raw.get("origin"), str) else None,
                        "state": state}
                links.append(link)
                if state != "active":
                    skipped["inactive"] += 1
                    continue
                usable.append(link)
            pages.append({"view": page["view"], "links": usable})

        if page_error == "STALE_VIEW":
            conclusion, complete, usable_links = "STALE_VIEW", False, []
        else:
            conclusion, complete, usable_links = conclude_exits(pages)
            if page_error:
                complete = False
                if conclusion == "NO_VISIBLE_EXITS":
                    conclusion = "UNKNOWN"
        destinations = sorted({place_key(l["to"]) for l in usable_links}, key=lambda k: k.encode("utf-8"))

        o = b.get("observation") if isinstance(b.get("observation"), dict) else {}
        content = []
        for item in o.get("content") if isinstance(o.get("content"), list) else []:
            if not isinstance(item, dict) or not isinstance(item.get("mediaType"), str):
                continue
            content.append({
                "mediaType": item["mediaType"],
                "uri": item["uri"] if isinstance(item.get("uri"), str) else None,
                "data": item["data"] if isinstance(item.get("data"), str) else None,
                "digest": item["digest"] if isinstance(item.get("digest"), str) else None,
            })
        interaction = []
        for hint in b.get("interaction") if isinstance(b.get("interaction"), list) else []:
            at = normalize_place(hint.get("at"), env) if isinstance(hint, dict) else None
            if not at or not isinstance(hint.get("action"), str):
                continue
            interaction.append({"action": hint["action"], "at": at,
                                "ask": hint["ask"] if isinstance(hint.get("ask"), str) else None})

        return {
            "request": "OK",
            "detail": None,
            "place": {"env": ref["env"], "localId": ref["localId"],
                      "version": b["place"]["version"] if isinstance(b["place"].get("version"), str) else None},
            "observation": {
                "visibility": o["visibility"] if o.get("visibility") in VISIBILITY else "none",
                "navigationOnly": o.get("navigationOnly") is True,
                "body": o["body"] if isinstance(o.get("body"), str) else None,
                "summary": o["summary"] if isinstance(o.get("summary"), str) else None,
                "content": content,
            },
            "exits": {
                "view": {"id": raw_pages[0]["view"]["id"], "coverage": raw_pages[0]["view"]["coverage"]} if raw_pages else None,
                "pages": len(raw_pages),
                "pageError": page_error,
                "conclusion": conclusion,
                "complete": complete,
                "links": [] if conclusion == "STALE_VIEW" else links,
                "destinations": destinations,
                "skipped": skipped,
            },
            "interaction": interaction,
        }


def main(argv):
    ap = argparse.ArgumentParser(description="Agent Random Walk reading client")
    ap.add_argument("--rpc", action="append", default=[], help="<chainId>=<JSON-RPC URL>")
    ap.add_argument("--allow-loopback-http", action="store_true")
    ap.add_argument("--script", required=True)
    args = ap.parse_args(argv)
    rpc = dict(item.split("=", 1) for item in args.rpc)
    client = ArwClient(rpc=rpc, allow_loopback_http=args.allow_loopback_http)
    with open(args.script, "r", encoding="utf-8") as fh:
        steps = json.load(fh)["steps"]
    out = []
    for step in steps:
        op = step["op"]
        if op == "resolve":
            out.append(client.resolve(step["env"]))
        elif op == "describe":
            out.append(client.describe(step["env"]))
        elif op == "entry":
            out.append(client.entry(step["env"]))
        elif op == "place":
            out.append(client.place(step["place"]))
        else:
            raise SystemExit("unknown op " + op)
    json.dump(out, sys.stdout, ensure_ascii=False, sort_keys=True, indent=1)
    sys.stdout.write("\n")


if __name__ == "__main__":
    main(sys.argv[1:])
