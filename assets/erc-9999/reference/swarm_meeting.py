#!/usr/bin/env python3
"""Swarm Meeting Protocol: reference code in Python. Standard library only.

Written from the text of the ERC. It shares no code with the JavaScript file
beside it. Section numbers refer to the ERC.

    python3 swarm_meeting.py <bundle.json> <asOf>     prints the Reading
"""

import hashlib
import json
import re
import secrets
import sys
from fractions import Fraction

NOTICE, STATEMENT, SCOPE, RECORD, MINUTES, RESPONSE = 9910, 1111, 9911, 9912, 9913, 9914
MAX_NUMBER = 2 ** 53 - 1
MAX_DEPTH = 16
SEALED = "sealed-first-round/1"
SUPPORTED = {SEALED}
POSITIONS = ("support", "no-objection", "oppose", "abstain")
ENTRY_TYPES = {"point", "question", "evidence", "proposal", "objection", "agreement", "disagreement", "open", "action", "note"}


# ---------------------------------------------------------------- BIP-340

_P = 0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEFFFFFC2F
_N = 0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEBAAEDCE6AF48A03BBFD25E8CD0364141
_G = (0x79BE667EF9DCBBAC55A06295CE870B07029BFCDB2DCE28D959F2815B16F81798,
      0x483ADA7726A3C4655DA4FBFC0E1108A8FD17B448A68554199C47D08FFB10D4B8)


def _tagged(tag, data):
    t = hashlib.sha256(tag.encode()).digest()
    return hashlib.sha256(t + t + data).digest()


def _jadd(a, b):
    """Adds two points in Jacobian coordinates; None is the neutral element."""
    if a is None:
        return b
    if b is None:
        return a
    x1, y1, z1 = a
    x2, y2, z2 = b
    zz1, zz2 = z1 * z1 % _P, z2 * z2 % _P
    u1, u2 = x1 * zz2 % _P, x2 * zz1 % _P
    s1, s2 = y1 * zz2 * z2 % _P, y2 * zz1 * z1 % _P
    if u1 == u2:
        if (s1 + s2) % _P == 0:
            return None
        m, w = 3 * x1 * x1 % _P, y1 * y1 % _P       # doubling
        q = 4 * x1 * w % _P
        x3 = (m * m - 2 * q) % _P
        return x3, (m * (q - x3) - 8 * w * w) % _P, 2 * y1 * z1 % _P
    h, r = u2 - u1, s2 - s1
    hh = h * h % _P
    hhh, v = h * hh % _P, u1 * hh % _P
    x3 = (r * r - hhh - 2 * v) % _P
    return x3, (r * (v - x3) - s1 * hhh) % _P, h * z1 * z2 % _P


def _mul(point, k):
    acc, addend = None, (point[0], point[1], 1)
    while k:
        if k & 1:
            acc = _jadd(acc, addend)
        addend = _jadd(addend, addend)
        k >>= 1
    return acc


def _affine(p):
    zi = pow(p[2], -1, _P)
    return p[0] * zi * zi % _P, p[1] * zi * zi * zi % _P


def _lift(x):
    if x >= _P:
        return None
    square = (pow(x, 3, _P) + 7) % _P
    y = pow(square, (_P + 1) // 4, _P)
    if y * y % _P != square:
        return None
    return x, y if y % 2 == 0 else _P - y


def verify(key, message, signature):
    point = _lift(int.from_bytes(key, "big"))
    r, s = int.from_bytes(signature[:32], "big"), int.from_bytes(signature[32:], "big")
    if point is None or r >= _P or s >= _N:
        return False
    e = int.from_bytes(_tagged("BIP0340/challenge", signature[:32] + key + message), "big") % _N
    q = _jadd(_mul(_G, s), _mul(point, _N - e) if e else None)
    if q is None:
        return False
    x, y = _affine(q)
    return y % 2 == 0 and x == r


def public_key(secret):
    return _affine(_mul(_G, int(secret, 16)))[0].to_bytes(32, "big").hex()


def sign(secret, message, aux=None):
    d = int(secret, 16)
    x, y = _affine(_mul(_G, d))
    if y % 2:
        d = _N - d
    key = x.to_bytes(32, "big")
    mask = _tagged("BIP0340/aux", secrets.token_bytes(32) if aux is None else aux)
    t = (d ^ int.from_bytes(mask, "big")).to_bytes(32, "big")
    k = int.from_bytes(_tagged("BIP0340/nonce", t + key + message), "big") % _N
    rx, ry = _affine(_mul(_G, k))
    if ry % 2:
        k = _N - k
    r = rx.to_bytes(32, "big")
    e = int.from_bytes(_tagged("BIP0340/challenge", r + key + message), "big") % _N
    return r + ((k + e * d) % _N).to_bytes(32, "big")


# ------------------------------------------------------- values and events

def whole(x, low=0):
    """The value of a JSON number if it is an integer from low to 2^53 - 1, otherwise None."""
    if type(x) is float and x.is_integer():
        x = int(x)
    return x if type(x) is int and low <= x <= MAX_NUMBER else None


def is_id(x):
    return type(x) is str and re.fullmatch("[0-9a-f]{64}", x) is not None


def tag_number(x):
    """Section 3.3: a number or time in a tag."""
    if type(x) is str and re.fullmatch("0|[1-9][0-9]{0,15}", x) and int(x) <= MAX_NUMBER:
        return int(x)
    return None


def well_formed_text(x):
    """Section 3.1: no control characters other than five, no unpaired surrogates."""
    return type(x) is str and not re.search("[\x00-\x07\x0b\x0e-\x1f\ud800-\udfff]", x)


def serialize(event):
    head = [0, event["pubkey"], whole(event["created_at"]), whole(event["kind"]), event["tags"], event["content"]]
    return json.dumps(head, ensure_ascii=False, separators=(",", ":"))


def event_id(event):
    return hashlib.sha256(serialize(event).encode()).hexdigest()


def is_valid(event):
    """Section 3.1."""
    if type(event) is not dict or not {"id", "pubkey", "created_at", "kind", "tags", "content", "sig"} <= event.keys():
        return False
    if not is_id(event["id"]) or not is_id(event["pubkey"]):
        return False
    if type(event["sig"]) is not str or not re.fullmatch("[0-9a-f]{128}", event["sig"]):
        return False
    if whole(event["created_at"]) is None or whole(event["kind"]) is None or whole(event["kind"]) > 65535:
        return False
    if type(event["tags"]) is not list or not well_formed_text(event["content"]):
        return False
    for tag in event["tags"]:
        if type(tag) is not list or not tag or not all(well_formed_text(x) for x in tag):
            return False
    return event_id(event) == event["id"] and verify(bytes.fromhex(event["pubkey"]), bytes.fromhex(event["id"]), bytes.fromhex(event["sig"]))


def sign_event(secret, kind, created_at, tags, content="", aux=None):
    event = {"pubkey": public_key(secret), "created_at": created_at, "kind": kind, "tags": tags, "content": content}
    event["id"] = event_id(event)
    event["sig"] = sign(secret, bytes.fromhex(event["id"]), aux).hex()
    return event


# ------------------------------------------------ JSON, canonical form, roots

def parse_json(text):
    """Returns (True, value), or (False, None) if the text is not JSON or is nested too deeply (section 9.1)."""
    depth = 0
    for token in re.findall(r'"(?:[^"\\]|\\.)*"?|[\[\]{}]', text, re.S):
        if token in "[{":
            depth += 1
            if depth > MAX_DEPTH:
                return False, None
        elif token in "]}":
            depth -= 1

    def refuse(name):
        raise ValueError(name)

    try:
        return True, json.loads(text, parse_constant=refuse, parse_int=lambda d: int(d) if len(d) < 25 else float(d))
    except (ValueError, RecursionError):
        return False, None


def utf16(s):
    return s.encode("utf-16-be", "surrogatepass")


def ordered(items):
    """Without repetition, in the order of RFC 8785."""
    def key(x):
        return utf16(x) if type(x) is str else tuple(utf16(y) for y in x)
    return sorted(set(items), key=key)


def _number(x):
    """A number as ECMAScript writes it."""
    x = float(x)
    if x != x or x in (float("inf"), float("-inf")):
        raise ValueError("no canonical form")
    if x == 0:
        return "0"
    mantissa, _, exponent = repr(abs(x)).partition("e")
    whole_part, _, fraction = mantissa.partition(".")
    digits = (whole_part + fraction).lstrip("0")
    point = len(whole_part) + int(exponent or 0) - (len(whole_part + fraction) - len(digits))
    digits = digits.rstrip("0")
    if len(digits) <= point <= 21:
        out = digits + "0" * (point - len(digits))
    elif 0 < point <= 21:
        out = digits[:point] + "." + digits[point:]
    elif -6 < point <= 0:
        out = "0." + "0" * -point + digits
    else:
        out = digits[0] + ("." + digits[1:] if len(digits) > 1 else "") + "e" + ("+" if point > 0 else "-") + str(abs(point - 1))
    return ("-" if x < 0 else "") + out


def canonical(value, level=1):
    """RFC 8785. Raises ValueError for values that have no canonical form or are nested too deeply."""
    if value is None or type(value) is bool:
        return json.dumps(value)
    if type(value) in (int, float):
        return _number(value)
    if type(value) is str:
        value.encode()  # UnicodeEncodeError, a ValueError, for unpaired surrogates
        return json.dumps(value, ensure_ascii=False)
    if level > MAX_DEPTH:
        raise ValueError("nested too deeply")
    if type(value) is list:
        return "[" + ",".join(canonical(x, level + 1) for x in value) + "]"
    return "{" + ",".join(canonical(k) + ":" + canonical(value[k], level + 1) for k in sorted(value, key=utf16)) + "}"


def method_id(descriptor):
    return hashlib.sha256(canonical(descriptor).encode()).hexdigest()


def tree_hash(leaves):
    """RFC 9162, section 2.1.1, computed level by level from the left."""
    if not leaves:
        return hashlib.sha256(b"").hexdigest()
    stack = []  # (size, hash) of complete subtrees, sizes strictly falling
    for leaf in leaves:
        node = (1, hashlib.sha256(b"\x00" + leaf).digest())
        while stack and stack[-1][0] == node[0]:
            size, left = stack.pop()
            node = (2 * size, hashlib.sha256(b"\x01" + left + node[1]).digest())
        stack.append(node)
    node = stack.pop()[1]
    while stack:
        node = hashlib.sha256(b"\x01" + stack.pop()[1] + node).digest()
    return node.hex()


def content_root(ids):
    return tree_hash([bytes.fromhex(i) for i in ids])


def evidence_root(events):
    return tree_hash([bytes.fromhex(e["id"]) + bytes.fromhex(e["sig"]) for e in events])


# ----------------------------------------------------------- parts of events

def tags(event, name):
    return [t for t in event["tags"] if t[0] == name]


def value(tag, n=1):
    return tag[n] if len(tag) > n else None


def ids_in(event, name):
    """Identifiers and keys that are the first value of a tag."""
    return [t[1] for t in tags(event, name) if is_id(value(t))]


def single(event, name):
    """First value of a tag that well-formed events carry at most once."""
    found = tags(event, name)
    return value(found[0]) if found else None


def act(event):
    found = tags(event, "act")
    return value(found[0]) if found else "statement"


def is_item(event):
    return event["kind"] == STATEMENT and act(event) in ("proposal", "amendment", "action")


def is_contribution(event):
    """Section 2."""
    if event["kind"] == RESPONSE:
        return any(a[0] in ("stance", "undertake") for a in answers_in(event))
    return event["kind"] in (STATEMENT, SCOPE)


def answers_in(event):
    """Section 7.1: (type, target, value, scope, record) for every tag that has one of the listed forms."""
    out = []
    for t in event["tags"]:
        if len(t) < 3 or not is_id(t[1]):
            continue
        if t[0] in ("record", "minutes") and len(t) == 3 and t[2] in ("confirm", "dispute"):
            out.append((t[0], t[1], t[2], "", ""))
        elif t[0] == "undertake" and len(t) == 3 and t[2] in ("accept", "release"):
            out.append((t[0], t[1], t[2], "", ""))
        elif t[0] == "stance" and t[2] in POSITIONS + ("withdraw",):
            if len(t) == 3:
                out.append(("stance", t[1], t[2], "", ""))
            elif len(t) == 4 and is_id(t[3]):
                out.append(("stance", t[1], t[2], t[3], ""))
            elif len(t) == 5 and (t[3] == "" or is_id(t[3])) and is_id(t[4]):
                out.append(("stance", t[1], t[2], t[3], t[4]))
    return out


def names_in(event):
    """Section 3.3, with the two tags of the sealed first round."""
    if event["kind"] == NOTICE:
        return set()
    first = {"prev", "item", "amends", "evidence", "record", "minutes", "previous", "undertake", "supersedes", "omits",
             "scope", "excluded", "closing", "commits", "commit"}
    if event["kind"] == STATEMENT:
        first.add("e")
    out = set()
    for t in event["tags"]:
        if t[0] in first:
            out.update(t[1:2])
        elif t[0] in ("seen", "missing"):
            out.update(t[1:])
        elif t[0] == "stance":
            out.update(t[1:2] + t[3:5])
    return {x for x in out if is_id(x)}


def list_of(record, blobs):
    """Section 5. Returns ("list", ids), ("absent", None) for an external list not at hand, or ("bad", None)."""
    text = record["content"]
    if tags(record, "manifest"):
        text = blobs.get(single(record, "manifest"))
        if type(text) is not str or re.search("[\ud800-\udfff]", text) or hashlib.sha256(text.encode()).hexdigest() != single(record, "manifest"):
            return "absent", None
    ok, ids = parse_json(text)
    if not ok or type(ids) is not list or not all(is_id(i) for i in ids) or ids != sorted(set(ids)):
        return "bad", None
    return "list", ids


def minutes_content(event):
    """Section 6. The entries, or None if the content does not have the required form."""
    ok, body = parse_json(event["content"])
    if not ok or type(body) is not dict or type(body.get("summary")) is not str or type(body.get("entries")) is not list:
        return None
    for entry in body["entries"]:
        if type(entry) is not dict or type(entry.get("type")) is not str or entry["type"] not in ENTRY_TYPES:
            return None
        if type(entry.get("text")) is not str or type(entry.get("refs")) is not list or not all(is_id(r) for r in entry["refs"]):
            return None
    return body["entries"]


def standing(event, meeting, blobs):
    """Section 3.4: "foreign", "malformed" or "well-formed"."""
    def at_most_once(name, form):
        found = tags(event, name)
        return not found or (len(found) == 1 and form(value(found[0])))

    def once(name, form):
        return len(tags(event, name)) == 1 and at_most_once(name, form)

    def is_time(x):
        return tag_number(x) is not None

    def requirements():
        kind, first = event["kind"], event["tags"][0] if event["tags"] else []
        if event["id"] == meeting:
            yield kind == NOTICE
            yield len(first) == 3 and first[:2] == ["swarm-meeting", "1"] and is_id(first[2])
            yield once("title", bool)
            yield any(value(t) for t in tags(event, "t"))
            yield any(value(t) for t in tags(event, "relay"))
            yield once("closes", lambda x: is_time(x) and tag_number(x) > whole(event["created_at"]))
            yield at_most_once("min", lambda x: is_time(x) and tag_number(x) >= 2)
            return
        yield len(tags(event, "E")) == 1
        if kind == STATEMENT:
            yield once("K", lambda x: x == "9910")
            yield len(tags(event, "act")) <= 1
            yield once("amends", is_id) if act(event) == "amendment" else not tags(event, "amends")
            return
        yield first == ["swarm-meeting", "1"]
        if kind == SCOPE:
            yield once("item", is_id)
            yield once("rule", bool)
            yield once("closes", is_time)
            yield at_most_once("round", bool)
            yield at_most_once("evidence", is_id)
            seats, witnesses = [value(t) for t in tags(event, "seat")], [value(t) for t in tags(event, "witness")]
            yield bool(seats)
            for keys in (seats, witnesses):
                yield all(is_id(k) for k in keys) and len(set(keys)) == len(keys)
        elif kind == RECORD:
            roots = tags(event, "roots")
            yield len(roots) == 1 and len(roots[0]) == 4 and is_id(roots[0][1]) and is_id(roots[0][2]) and is_time(roots[0][3])
            yield at_most_once("cutoff", is_time)
            yield at_most_once("manifest", is_id)
            yield not tags(event, "manifest") or event["content"] == ""
            state, ids = list_of(event, blobs)
            yield state != "bad"
            yield state == "absent" or (meeting in ids and len(ids) == tag_number(roots[0][3]))
        elif kind == MINUTES:
            yield once("record", is_id)
            yield minutes_content(event) is not None
        else:
            yield bool(answers_in(event))

    if event["id"] != meeting:
        if event["kind"] not in (STATEMENT, SCOPE, RECORD, MINUTES, RESPONSE) or not any(value(t) == meeting for t in tags(event, "E")):
            return "foreign"
    return "well-formed" if all(requirements()) else "malformed"


# ------------------------------------------------------------------ methods

def method_has_form(m):
    """Section 8."""
    def is_ratio(x):
        return type(x) is list and len(x) == 2 and all(whole(y, 1) for y in x) and x[0] <= x[1]

    def need_ok(need):
        if type(need) is not dict or len(need) != 1:
            return False
        (form, v), = need.items()
        return bool(whole(v, 1)) if form == "seats" else form in ("share", "above") and is_ratio(v)

    if type(m) is not dict or m.get("swarmMeetingMethod") != "1":
        return False
    if type(m.get("name")) is not str or type(m.get("description")) is not str or m.get("participation") not in ("open", "invited"):
        return False
    rules, extensions = m.get("rules"), m.get("extensions")
    if type(rules) is not list or type(extensions) is not list or m.get("scopes") not in ("none", "convener", "anyone"):
        return False
    if not all(type(x) is dict and type(x.get("id")) is str and type(x.get("required")) is bool for x in extensions):
        return False
    if (m["scopes"] == "none") != (not rules):
        return False
    if not all(type(r) is dict and type(r.get("id")) is str and r["id"] and type(r.get("type")) is str for r in rules):
        return False
    if len({r["id"] for r in rules}) != len(rules):
        return False
    for r in rules:
        if r["type"] != "threshold":
            continue
        if not need_ok(r.get("need")) or r.get("counts") not in (["support"], ["support", "no-objection"], ["no-objection", "support"]):
            return False
        if "blockedBy" not in r or not (r["blockedBy"] is None or whole(r["blockedBy"], 1)):
            return False
        if r.get("cutoff") not in ("claimed", "witnessed", "anchored") or type(r.get("revisable")) is not bool:
            return False
        if r["revisable"] and r["cutoff"] != "witnessed":
            return False
    return True


def seats_needed(need, seats):
    (form, v), = need.items()
    if form == "seats":
        return whole(v)
    part = Fraction(whole(v[0]), whole(v[1])) * seats
    if form == "share":
        return -(-part.numerator // part.denominator)
    return part.numerator // part.denominator + 1


# ----------------------------------------------------------------- Readings

class Answer:
    def __init__(self, event, parts):
        self.type, self.target, self.value, self.scope, self.record = parts
        self.event, self.id, self.key = event, event["id"], event["pubkey"]
        self.replaces = set(ids_in(event, "supersedes"))


def without_replaced(answers):
    """Section 7.2. The answers are those of one key about one thing."""
    return [a for a in answers if not any(a.id in b.replaces for b in answers)]


def by_value(answers):
    """Section 9.2: maps each current value, or "conflict", to the keys concerned. The answers are about one thing."""
    out = {}
    for key in sorted({a.key for a in answers}):
        found = {a.value for a in without_replaced([a for a in answers if a.key == key])}
        out.setdefault(found.pop() if len(found) == 1 else "conflict", []).append(key)
    return out


class Reading:
    def __init__(self, meeting, events, as_of, method=None, blobs=None, anchors=()):
        self.meeting, self.as_of, self.blobs, self.anchors = meeting, as_of, blobs or {}, anchors
        self._collect(events)
        self._method(method)
        self._admit()

    # ----- sections 3 and 4

    def _collect(self, events):
        self.hand = {}
        for e in events:
            if is_valid(e) and (e["id"] not in self.hand or e["sig"] < self.hand[e["id"]]["sig"]):
                self.hand[e["id"]] = e
        found = {i: standing(e, self.meeting, self.blobs) for i, e in self.hand.items()}
        self.malformed = sorted(i for i, s in found.items() if s == "malformed")
        self.well = {i: self.hand[i] for i in sorted(found) if found[i] == "well-formed"}
        self.notice = self.well.get(self.meeting)

    def _method(self, descriptor):
        self.method, self.method_state = None, "unknown"
        if self.notice and type(descriptor) is dict:
            try:
                same = method_id(descriptor) == self.notice["tags"][0][2]
            except ValueError:
                same = False
            if same:
                self.method_state = "known" if method_has_form(descriptor) else "invalid"
                self.method = descriptor if self.method_state == "known" else None

    def _admit(self):
        self.admitted = dict(self.well)
        if self.method and self.method["participation"] == "invited":
            welcome = {self.notice["pubkey"]} | {t[1] for t in tags(self.notice, "p") if value(t, 3) == "invited"}
            seats, witnesses = set(), set()
            for e in self.well.values():
                if e["kind"] == SCOPE and e["pubkey"] in welcome:
                    seats.update(ids_in(e, "seat"))
                    witnesses.update(ids_in(e, "witness"))
            for i, e in self.well.items():
                excepted = (e["kind"] == RESPONSE and e["pubkey"] in seats) or (e["kind"] == RECORD and e["pubkey"] in witnesses)
                if e["pubkey"] not in welcome and not excepted:
                    del self.admitted[i]
        self.not_admitted = sorted(set(self.well) - set(self.admitted))
        self.names = {i: names_in(e) for i, e in self.admitted.items()}
        self.speakers = {e["pubkey"] for e in self.admitted.values() if is_contribution(e)} | ({self.notice["pubkey"]} if self.notice else set())
        self.gaps = sorted(set().union(*self.names.values()) - set(self.hand)) if self.names else []
        self.answers = [Answer(e, parts) for e in self.kind(RESPONSE) for parts in answers_in(e)]
        self.lists = {e["id"]: list_of(e, self.blobs)[1] for e in self.kind(RECORD)}
        self._back = {}

    def kind(self, *kinds):
        return [e for e in self.admitted.values() if e["kind"] in kinds]

    def item(self, i):
        e = self.admitted.get(i)
        return e if e and is_item(e) else None

    def leads_back_to(self, start):
        """Section 3.3: everything the event leads back to."""
        if start not in self._back:
            reached, frontier = set(), {start}
            while frontier:
                frontier = {n for i in frontier for n in self.names.get(i, ())} - reached
                reached |= frontier
            self._back[start] = reached
        return self._back[start]

    def forming(self):
        if self.notice is None:
            return "undeterminable"
        if len(self.speakers) >= (tag_number(single(self.notice, "min")) or 2):
            return "held"
        if self.gaps:
            return "undeterminable"
        return "convening" if self.as_of <= tag_number(single(self.notice, "closes")) else "lapsed"

    # ----- section 7.2: items

    def items(self):
        wanted = {e["id"] for e in self.kind(STATEMENT) if is_item(e)} | {a.target for a in self.answers if a.type in ("stance", "undertake")}
        out = {}
        for i in sorted(wanted):
            e = self.item(i)
            outside = [a for a in self.answers if a.type == "stance" and a.target == i and not a.scope]
            out[i] = {
                "text": "at-hand" if e else "not-an-item" if i in self.hand else "unavailable",
                "act": act(e) if e else None,
                "author": e["pubkey"] if e else None,
                "amends": single(e, "amends") if e else None,
                "positions": by_value([a for a in outside if not a.record]),
                "conditional": {r: by_value([a for a in outside if a.record == r]) for r in sorted({a.record for a in outside if a.record})},
                "objections": [s["id"] for s in self.kind(STATEMENT) if act(s) == "objection" and any(value(t) == i for t in tags(s, "e"))],
                "undertakings": by_value([a for a in self.answers if a.type == "undertake" and a.target == i]),
            }
        return out

    # ----- section 5

    def evidence_state(self, record):
        ids = self.lists[record["id"]]
        if ids is None or any(i not in self.hand for i in ids):
            return "unknown"
        return "match" if evidence_root([self.hand[i] for i in ids]) == tags(record, "roots")[0][2] else "differs"

    def records(self):
        out = {}
        for r in self.kind(RECORD):
            i, ids, about = r["id"], self.lists[r["id"]], [a for a in self.answers if a.type == "record" and a.target == r["id"]]
            entry = {
                "author": r["pubkey"], "previous": sorted(set(ids_in(r, "previous"))), "listed": tag_number(tags(r, "roots")[0][3]),
                "contentRoot": "unknown", "evidenceRoot": self.evidence_state(r),
                "unavailable": None, "undeclared": None, "leftOut": None, "knownWhenConfirmed": None, "answers": by_value(about),
            }
            if ids is not None:
                given = set(ids) | set(ids_in(r, "previous")) | set(ids_in(r, "excluded")) | {x for t in tags(r, "missing") for x in t[1:]}
                named = set(self.names[i]).union(*(self.names[x] for x in ids if x in self.admitted))
                left = sorted(x for x, e in self.admitted.items() if is_contribution(e) and x not in given and i not in self.leads_back_to(x))
                confirming = {a.id for key in {a.key for a in about} for a in without_replaced([a for a in about if a.key == key]) if a.value == "confirm"}
                entry["contentRoot"] = "match" if content_root(ids) == tags(r, "roots")[0][1] else "mismatch"
                entry["unavailable"] = [x for x in ids if x not in self.hand]
                entry["undeclared"] = sorted(named - given)
                entry["leftOut"] = left
                entry["knownWhenConfirmed"] = [x for x in left if any(x in self.leads_back_to(c) for c in confirming)]
            out[i] = entry
        return out

    # ----- section 6

    def minutes(self):
        out = {}
        for m in self.kind(MINUTES):
            record, entries = single(m, "record"), minutes_content(m)
            ids = self.lists.get(record)
            entry = {
                "author": m["pubkey"], "previous": sorted(set(ids_in(m, "previous"))), "record": record, "unsourced": None, "unmentioned": None,
                "answers": by_value([a for a in self.answers if a.type == "minutes" and a.target == m["id"]]),
            }
            if ids is not None:
                entry["unsourced"] = [n for n, x in enumerate(entries) if (not x["refs"] and x["type"] != "note") or not set(x["refs"]) <= set(ids)]
                cited = {r for x in entries for r in x["refs"]}
                entry["unmentioned"] = [x for x in ids if x in self.admitted and self.admitted[x]["kind"] == STATEMENT
                                        and act(self.admitted[x]) == "objection" and x not in cited]
            out[m["id"]] = entry
        return out

    # ----- sections 7.3 to 7.5

    @staticmethod
    def required(event):
        return {t[1] for t in tags(event, "ext") if value(t, 2) == "required"}

    def unsupported(self):
        wanted = self.required(self.notice) if self.notice else set()
        if self.method:
            wanted |= {x["id"] for x in self.method["extensions"] if x["required"]}
        return ordered(wanted - SUPPORTED)

    def hindrance(self, scope, rule):
        """The table of section 7.3."""
        if self.method is None:
            return "undeterminable", "method"
        if self.unsupported() or self.required(scope) - SUPPORTED:
            return "undeterminable", "extension"
        if self.method["scopes"] == "none":
            return "void", "no-scopes"
        if rule is None:
            return "void", "rule"
        if rule["type"] != "threshold":
            return "undeterminable", "rule"
        if self.method["scopes"] == "convener" and scope["pubkey"] != self.notice["pubkey"]:
            return "void", "opener"
        seats = len(tags(scope, "seat"))
        if seats_needed(rule["need"], seats) > seats:
            return "void", "need"
        if rule["cutoff"] == "witnessed" and not tags(scope, "witness"):
            return "void", "witness"
        item = single(scope, "item")
        if item not in self.hand:
            return "undeterminable", "item"
        if self.item(item) is None:
            return "void", "item"
        return None

    def scope(self, s, records):
        item, closes, evidence = single(s, "item"), tag_number(single(s, "closes")), single(s, "evidence")
        rule = next((r for r in self.method["rules"] if r["id"] == single(s, "rule")), None) if self.method else None
        out = {"item": item, "rule": single(s, "rule"), "round": single(s, "round") or "1", "evidence": evidence, "closed": self.as_of > closes}
        stopped = self.hindrance(s, rule)
        if stopped:
            out["result"], out["why"] = stopped
            return out

        # 7.4
        witnesses, closing, complete = set(ids_in(s, "witness")), [], False
        if rule["cutoff"] == "witnessed":
            closing = [r for r in self.kind(RECORD) if r["pubkey"] in witnesses and s["id"] in ids_in(r, "closing") and self.lists[r["id"]] is not None
                       and tags(r, "cutoff") and tag_number(single(r, "cutoff")) >= closes]
            complete = {r["pubkey"] for r in closing} == witnesses
        listed_in_time = {i for r in closing for i in self.lists[r["id"]]}
        if rule["cutoff"] == "anchored":
            for r in self.kind(RECORD):
                known = any(a["evidenceRoot"] == tags(r, "roots")[0][2] and a["time"] <= closes for a in self.anchors)
                if known and records[r["id"]]["evidenceRoot"] == "match":
                    listed_in_time |= set(self.lists[r["id"]])
        cut = out["closed"] and complete and listed_in_time <= set(self.hand)

        def in_time(a):
            if rule["cutoff"] == "claimed":
                return "yes" if whole(a.event["created_at"]) <= closes else "late"
            if a.id in listed_in_time:
                return "yes"
            return "late" if complete else "unknown"

        # 7.5
        naming = [a for a in self.answers if a.type == "stance" and a.scope == s["id"]]
        belonging = [a for a in naming if a.target == item and a.record in ("", evidence)]
        seats = sorted(ids_in(s, "seat"))
        states = {}
        for seat in seats:
            mine = [a for a in belonging if a.key == seat]
            if not rule["revisable"]:
                mine = [a for a in mine if a.value != "withdraw"]
            left = [a for a in mine if in_time(a) != "late"]
            if not left:
                states[seat] = "late" if mine else "unseen"
                continue
            if rule["revisable"]:
                left = without_replaced(left)
            if len({a.value for a in left}) > 1:
                states[seat] = "conflict"
            elif all(in_time(a) == "unknown" for a in left):
                states[seat] = "untimed"
            else:
                states[seat] = left[0].value

        firm = cut or not rule["revisable"]
        groups = {"for": 0, "against": 0, "settled": 0, "open": 0}
        for state in states.values():
            if state in rule["counts"] and firm:
                groups["for"] += 1
            elif state == "oppose" and firm:
                groups["against"] += 1
            elif (state in POSITIONS and firm) or (state in ("late", "unseen", "withdraw") and cut):
                groups["settled"] += 1
            else:
                groups["open"] += 1
        need, block = seats_needed(rule["need"], len(seats)), rule["blockedBy"]
        if groups["for"] >= need and (block is None or groups["against"] + groups["open"] < block):
            out["result"] = "satisfied"
        elif groups["for"] + groups["open"] < need or (block is not None and groups["against"] >= block):
            out["result"] = "not-satisfied"
        else:
            out["result"] = "undeterminable" if out["closed"] else "collecting"
        before = self.leads_back_to(s["id"])
        out.update(
            need=need, **groups, seats=states,
            withoutSeat=by_value([a for a in belonging if a.key not in states]),
            notApplied=sorted({a.id for a in naming if a not in belonging}),
            knownToOpener=sorted({a.id for a in self.answers if a.type == "stance" and a.target == item and a.id in before}),
        )
        if any(value(t) == SEALED for t in tags(s, "ext")):
            out["sealed"] = self.sealed(s, states)
        return out

    def sealed(self, s, states):
        """Extension sealed-first-round/1."""
        by_seats = [e for e in self.kind(STATEMENT) if e["pubkey"] in states and s["id"] in ids_in(e, "scope")]
        commitments = {e["id"]: e for e in by_seats if act(e) == "commit" and len(tags(e, "x")) == 1 and is_id(single(e, "x"))}
        out = {}
        for r in self.kind(RECORD):
            ids = self.lists[r["id"]]
            if ids is None or s["id"] not in ids_in(r, "commits"):
                continue
            listed = {i: e for i, e in commitments.items() if i in ids}
            owners = [e["pubkey"] for e in listed.values()]
            first, rejected = {}, []
            for d in by_seats:
                if act(d) != "reveal" or r["id"] not in ids_in(d, "commits"):
                    continue
                valid = all(len(tags(d, n)) == 1 for n in ("commit", "value", "salt"))
                valid = valid and single(d, "commit") in listed and single(d, "value") in POSITIONS and is_id(single(d, "salt"))
                if valid:
                    c = listed[single(d, "commit")]
                    preimage = bytes.fromhex(s["id"] + d["pubkey"] + single(d, "salt")) + single(d, "value").encode()
                    valid = c["pubkey"] == d["pubkey"] and owners.count(d["pubkey"]) == 1 and hashlib.sha256(preimage).hexdigest() == single(c, "x")
                if valid:
                    first[d["pubkey"]] = single(d, "value")
                else:
                    rejected.append(d["id"])
            out[r["id"]] = {
                "committed": sorted(set(owners)), "first": first, "rejected": sorted(rejected), "undisclosed": sorted(set(owners) - set(first)),
                "unlisted": sorted(set(commitments) - set(listed)),
                "both": {k: [first[k], states[k]] for k in first if states[k] in POSITIONS},
            }
        return out

    # ----- section 9.2

    def result(self):
        records, notice = self.records(), None
        if self.notice:
            n = self.notice
            notice = {
                "convener": n["pubkey"], "method": n["tags"][0][2], "title": single(n, "title"), "closes": tag_number(single(n, "closes")),
                "relations": [list(p) for p in ordered((t[1], t[3]) for t in tags(n, "e") if is_id(value(t)) and value(t, 3))],
            }
        claims = ordered((e["pubkey"], t[1]) for e in self.admitted.values() for t in tags(e, "as") if value(t))
        return {
            "meeting": self.meeting, "asOf": self.as_of, "notice": notice, "method": self.method_state, "unsupported": self.unsupported(),
            "forming": self.forming(), "speakers": sorted(self.speakers), "gaps": self.gaps, "malformed": self.malformed, "notAdmitted": self.not_admitted,
            "claims": [list(p) for p in claims], "items": self.items(),
            "scopes": {s["id"]: self.scope(s, records) for s in self.kind(SCOPE)},
            "records": records, "minutes": self.minutes(),
        }


def read(meeting, events, as_of, method=None, blobs=None, anchors=()):
    return Reading(meeting, events, as_of, method, blobs, anchors).result()


def main(argv):
    if len(argv) != 3:
        sys.exit(__doc__)
    with open(argv[1], encoding="utf-8") as f:
        bundle = json.load(f)
    out = read(bundle["meeting"], bundle["events"], int(argv[2]), bundle.get("method"), bundle.get("blobs"))
    print(json.dumps(out, indent=2, ensure_ascii=False))


if __name__ == "__main__":
    main(sys.argv)
