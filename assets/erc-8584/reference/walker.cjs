"use strict";
// Reference walker for Agent Random Walk.
//
// It can leave without being asked, start without a query or a destination,
// take its next step among the places it can currently see, and stop whenever
// it likes, with or without anything to show for it. It needs no model: with
// the "none" interest plugin every local choice is uniform. With a plugin its
// choices are biased, never fixed.
//
// One decision is split into three questions that are answered separately:
//   1. go on, or stop?
//   2. what kind of move: look longer, a local step, back, or enter elsewhere?
//   3. if a local step: which of the places visible from here?
//
// The budget counts logical reads: one for an entry and one for a place,
// however many requests the client needs for it (a call to the resolver, the
// descriptor, the pages of a list). The walker checks what is left before
// every logical read and starts none it cannot pay for.
//
// Nothing in here is part of the specification except the properties the
// tests check. The numbers in DEFAULTS are examples.

const { candidateSet, distributionFloat, pickFloat } = require("./select.cjs");
const { classifyWake, classifyEnd, entryOutcome, eligible } = require("./rules.cjs");
const { placeKey, envKey } = require("./refs.cjs");
const none = require("./interest-none.cjs");

const DEFAULTS = {
  epsilon: 0.2, // share of a uniform draw in every local choice, 0 < epsilon <= 1
  budget: 12, // upper bound on logical reads (entries and places) in one walk; it does not have to be used up
  goProbability: 0.6, // chance to leave at a wake opportunity
  stopBase: 0.08, // chance to stop after an observation
  stopPerDullStep: 0.07, // added for every observation in a row that brought nothing new
  stopMax: 0.9,
  stay: 0.1, // chance to look longer where it is
  back: 0.1, // chance to go back to where it came from
  reenter: 0.05, // chance to leave the neighbourhood and enter elsewhere
  checkBack: 0.5, // chance to look at a thread it is waiting on
  waitChecks: 2, // how often it looks for an answer before letting it go
  exclude: [], // place keys it must not enter (a hard constraint, not a preference)
  allowActions: ["read"], // actions its own authorization covers; add "post" or "reply" to let it speak
  instructions: [], // objectives assigned from outside for this run; a walk has none
  interruptAfter: null, // stop after this many observations as if work had arrived
};

function newMemory() {
  return { visits: {}, saved: [], lastPlace: null, walks: 0, plugin: {} };
}

function clamp(x, lo, hi) {
  return Math.max(lo, Math.min(hi, x));
}

class Walker {
  // opts.client    a reading client (entry, place)
  // opts.rng       { next() } giving draws in [0, 1)
  // opts.entries   environment references the walker knows how to enter
  // opts.interest  an interest plugin (default: none): observe, weigh, speak and
  //                mood, and optionally spoke, refused, expired and ended, which
  //                tell it what became of something it wanted to say
  // opts.policy    overrides for DEFAULTS
  // opts.memory    memory kept across walks (default: fresh)
  // opts.talk      { grants(hint), send({ action, at, text, hint }) } or null
  // opts.onTick    called once per loop turn (lets a simulation advance its clock)
  constructor(opts) {
    this.client = opts.client;
    this.rng = opts.rng;
    this.entries = opts.entries || [];
    this.interest = opts.interest || none();
    this.policy = { ...DEFAULTS, ...(opts.policy || {}) };
    this.memory = opts.memory || newMemory();
    this.talk = opts.talk || null;
    this.onTick = opts.onTick || (() => {});
    this.journal = [];
    this.step = 0;
  }

  note(kind, data = {}) {
    this.journal.push({ n: this.journal.length, step: this.step, kind, ...data });
  }

  // A wake opportunity carries no content. The walker decides on its own
  // whether to go; resting is a valid decision.
  wake() {
    const decision = this.rng.next() < this.policy.goProbability ? "go" : "rest";
    const outcome = classifyWake({
      assignedObjectives: this.policy.instructions,
      budgetRemaining: this.policy.budget,
      decision,
    });
    this.note("wake", { decision, outcome });
    return { decision, outcome };
  }

  // One wake opportunity and, if the walker goes, the walk that follows.
  async run() {
    const wake = this.wake();
    if (wake.outcome !== "STARTED_WITHOUT_ASSIGNED_GOAL") return { wake, departed: false, journal: this.journal };
    const walk = await this.walk();
    return { wake, departed: true, ...walk };
  }

  _entrances(from) {
    const here = from ? placeKey(from) : null;
    const open = (place) => placeKey(place) !== here && (!this.blocked || !this.blocked.has(placeKey(place)));
    const list = this.entries.map((env) => ({ kind: "entry", env }));
    if (this.memory.lastPlace && open(this.memory.lastPlace)) list.push({ kind: "place", place: this.memory.lastPlace, why: "last" });
    for (const place of this.memory.saved) if (open(place)) list.push({ kind: "place", place, why: "saved" });
    return list;
  }

  // Picks among candidates that are already distinct and in canonical order.
  _choose(candidates, ctx) {
    if (candidates.length === 1) {
      this.note("choose", { candidates, chosen: candidates[0], drew: false });
      return candidates[0];
    }
    const weights = this.interest.weigh({ candidates, links: ctx.links || [], place: ctx.place || null, memory: this.memory });
    const dist = distributionFloat(candidates, this.policy.epsilon, weights);
    const u = this.rng.next();
    const chosen = pickFloat(dist, u);
    this.note("choose", {
      candidates,
      probabilities: dist.map((d) => Number(d.p.toFixed(6))),
      draw: Number(u.toFixed(6)),
      chosen,
      drew: true,
    });
    return chosen;
  }

  // Chooses a way in. Returns one of
  //   { target }            a place to read next
  //   { failed: true }      there is no way in, or the entry could not be read
  //   { budget: true }      nothing is left to pay for reading an entry
  //   { empty: true, view } the entry was read and there is nowhere to go from
  //                         it; `view` says why
  async _enter(from) {
    const options = this._entrances(from);
    if (options.length === 0) return { failed: true };
    const pick = options[Math.min(options.length - 1, Math.floor(this.rng.next() * options.length))];
    if (pick.kind === "place") {
      this.note("enter", { via: pick.why, place: placeKey(pick.place) });
      return { target: pick.place };
    }
    if (this.reads >= this.policy.budget) {
      this.note("budget", { wanted: "entry", environment: envKey(pick.env), reads: this.reads });
      return { budget: true };
    }
    const e = await this.client.entry(pick.env);
    this.reads += 1;
    this.note("enter", {
      via: "entry",
      environment: envKey(pick.env),
      request: e.request,
      detail: e.detail || null,
      selection: e.view ? e.view.selection : null,
      coverage: e.view ? e.view.coverage : null,
      offered: e.places ? e.places.length : 0,
    });
    if (e.request !== "OK") return { failed: true };
    this.opened = true;
    const refs = {};
    for (const p of e.places) refs[placeKey(p)] = p;
    // A walker that enters elsewhere does not pick the place it stands on.
    const offered = Object.keys(refs);
    const removed = from ? [...this.blocked, placeKey(from)] : [...this.blocked];
    const cs = candidateSet(offered, removed);
    const what = entryOutcome({ complete: e.complete === true, places: offered, excluded: removed });
    if (what.outcome !== "HAS_PLACE") {
      // A batch is not a list of exits, and three different things can leave
      // the walker with nowhere to go. Only a complete, empty batch shows that
      // the entry offers nothing. An empty partial batch (a sample, a
      // truncated list, pages that were not all obtained) shows nothing about
      // what else there is. And places that were offered but that the walker
      // removed itself were visible.
      const view = {
        environment: envKey(pick.env),
        coverage: e.view ? e.view.coverage : null,
        complete: e.complete === true,
        offered: offered.length,
        removedByWalker: offered.length,
        reason: what.outcome,
      };
      this.note("nowhere", view);
      return { empty: true, view, stop: what.stop };
    }
    return { target: refs[this._choose(cs.candidates, {})] };
  }

  async _maybeSpeak(current) {
    if (!this.talk) return;
    const want = this.interest.speak({ place: current.place, interaction: current.interaction, memory: this.memory });
    if (!want) return;
    const hint = want.hint;
    const grants = await this.talk.grants(hint);
    const local = this.policy.allowActions.includes(want.action);
    const ok = eligible({ action: want.action, grants: grants || [], localAuthorization: local });
    this.note("permission", { action: want.action, at: placeKey(hint.at), grants: grants || null, local, eligible: ok });
    if (!ok) {
      // Unknown or missing permission: say nothing, and do not ask again.
      this.silenced += 1;
      if (this.interest.refused) this.interest.refused({ memory: this.memory, at: hint.at, action: want.action });
      return;
    }
    const res = await this.talk.send({ action: want.action, at: hint.at, text: want.text, hint });
    if (!res.accepted) {
      this.refusals += 1;
      this.note("refused", { action: want.action, at: placeKey(hint.at) });
      if (this.interest.refused) this.interest.refused({ memory: this.memory, at: hint.at, action: want.action });
      return;
    }
    this.spoke += 1;
    this.gains.contact = true;
    this.waiting = res.thread ? { place: res.thread, checks: 0 } : null;
    this.note("speak", { action: want.action, at: placeKey(hint.at), thread: res.thread ? placeKey(res.thread) : null, text: want.text });
    if (this.interest.spoke) this.interest.spoke({ memory: this.memory, at: hint.at, action: want.action, thread: res.thread });
  }

  async walk() {
    const P = this.policy;
    this.reads = 0;
    this.opened = false;
    this.observations = 0;
    this.gains = { discovery: false, contact: false, reward: 0 };
    this.spoke = 0;
    this.silenced = 0;
    this.refusals = 0;
    this.repliesSeen = 0;
    this.dwell = {};
    this.waiting = null;
    this.blocked = new Set(P.exclude);
    this.question = null;
    this.firstQuestionAt = null;
    this.questions = [];
    const trail = [];
    let dull = 0;
    let current = null;
    let previous = null;
    let stop = null;
    let endView = null; // why there was nowhere to go, if the walk ends at an entry

    // What an attempt to enter means for the walk. Stopping at an entry whose
    // view was partial, or whose places the walker removed itself, is the
    // walker's choice; "no visible exits" is kept for the complete, empty batch.
    const settle = (e) => {
      if (e.failed) return "failure";
      if (e.budget) return "budget";
      if (e.empty) {
        endView = e.view;
        return e.stop;
      }
      return null;
    };

    let ent = await this._enter();
    let target = ent.target || null;
    stop = settle(ent);

    while (!stop) {
      this.onTick();
      if (target) {
        if (this.reads >= P.budget) {
          stop = "budget";
          break;
        }
        const r = await this.client.place(target);
        this.reads += 1;
        this.step += 1;
        const key = placeKey(target);
        if (r.request !== "OK") {
          // Not admitted, not provided or not reachable right now. The walker
          // does not apply for admission and does not try this place again in
          // this walk. It decides anew from where it is.
          this.note("blocked", { place: key, request: r.request, detail: r.detail || null });
          this.blocked.add(key);
          if (!current) {
            ent = await this._enter();
            stop = settle(ent);
            target = ent.target || null;
            continue;
          }
        } else {
          this.opened = true;
          if (current && placeKey(current.place) !== key) previous = current;
          current = r;
          this.observations += 1;
          const firstVisit = !this.memory.visits[key];
          this.memory.visits[key] = (this.memory.visits[key] || 0) + 1;
          this.memory.lastPlace = { env: r.place.env, localId: r.place.localId };
          trail.push(key);
          const sig =
            this.interest.observe({
              place: r.place,
              observation: r.observation,
              exits: r.exits,
              interaction: r.interaction,
              memory: this.memory,
              firstVisit,
            }) || {};
          if (sig.question) {
            this.questions.push({ observation: this.observations, place: key, text: sig.question });
            if (this.firstQuestionAt === null) {
              this.firstQuestionAt = { observation: this.observations, place: key };
              this.question = sig.question;
            }
            this.gains.discovery = true;
          }
          if (sig.replySeen) this.repliesSeen += 1;
          if (this.waiting && placeKey(this.waiting.place) === key) {
            this.waiting.checks += 1;
            if (sig.replySeen) this.waiting = null;
            else if (this.waiting.checks >= P.waitChecks) {
              // Bounded waiting: the walker lets the matter go and does not ask again.
              if (this.interest.expired) this.interest.expired({ memory: this.memory, thread: this.waiting.place });
              this.waiting = null;
            }
          }
          const looks = 1 + (sig.dwell || 0);
          this.dwell[key] = (this.dwell[key] || 0) + looks;
          dull = firstVisit || sig.surprise || sig.replySeen ? 0 : dull + 1;
          this.note("observe", {
            place: key,
            version: r.place.version || null,
            firstVisit,
            visibility: r.observation.visibility,
            body: r.observation.body,
            summary: r.observation.summary,
            coverage: r.exits.view ? r.exits.view.coverage : null,
            conclusion: r.exits.conclusion,
            complete: r.exits.complete,
            exits: r.exits.destinations,
            surprise: !!sig.surprise,
            question: sig.question || null,
            replySeen: !!sig.replySeen,
            looks,
          });
        }
        target = null;
      }

      // 1. go on, or stop?
      if (P.interruptAfter !== null && this.observations >= P.interruptAfter) {
        stop = "interrupted";
        break;
      }
      if (this.reads >= P.budget) {
        stop = "budget";
        break;
      }
      const mood = this.interest.mood({ memory: this.memory }) || {};
      const pStop = clamp(P.stopBase + P.stopPerDullStep * dull + (mood.stop || 0), 0, P.stopMax);
      if (this.rng.next() < pStop) {
        stop = "choice";
        break;
      }

      // Speaking is separate from moving, and needs its own permission.
      await this._maybeSpeak(current);

      // 2. what kind of move?
      const cs = candidateSet(current.exits.destinations, [...this.blocked]);
      const canBack = previous && !this.blocked.has(placeKey(previous.place));
      const kinds = [];
      if (cs.candidates.length > 0) kinds.push(["local", Math.max(0, 1 - P.stay - P.back - P.reenter)]);
      kinds.push(["stay", P.stay]);
      if (canBack) kinds.push(["back", P.back]);
      if (this._entrances(current.place).length > 0) kinds.push(["reenter", P.reenter]);
      if (this.waiting && placeKey(this.waiting.place) !== placeKey(current.place)) kinds.push(["check", P.checkBack]);
      const total = kinds.reduce((s, k) => s + k[1], 0);
      if (!(total > 0)) {
        stop = current.exits.conclusion === "NO_VISIBLE_EXITS" ? "no-visible-exits" : "choice";
        break;
      }
      let u = this.rng.next() * total;
      let move = kinds[kinds.length - 1][0];
      for (const [name, w] of kinds) {
        if (u < w) {
          move = name;
          break;
        }
        u -= w;
      }
      this.note("move", {
        move,
        from: placeKey(current.place),
        candidates: cs.candidates.length,
        removedByWalker: cs.removed,
        environmentCoverage: current.exits.view ? current.exits.view.coverage : null,
        environmentComplete: current.exits.complete,
      });

      if (move === "stay") {
        const key = placeKey(current.place);
        this.dwell[key] = (this.dwell[key] || 0) + 1;
        dull += 1;
      } else if (move === "back") {
        target = previous.place;
      } else if (move === "check") {
        target = this.waiting.place;
      } else if (move === "reenter") {
        ent = await this._enter(current.place);
        target = ent.target || null;
      } else {
        // 3. which of the places visible from here?
        const refs = {};
        for (const l of current.exits.links) if (l.state === "active") refs[placeKey(l.to)] = l.to;
        target = refs[this._choose(cs.candidates, { links: current.exits.links, place: current.place })];
      }
    }

    this.memory.walks += 1;
    if (this.interest.ended) this.interest.ended({ memory: this.memory });
    const end = classifyEnd({
      opened: this.opened,
      observations: this.observations,
      discovery: this.gains.discovery,
      contact: this.gains.contact,
      reward: this.gains.reward,
      stop,
    });
    this.note("end", { stop, ...end, entryView: endView });
    return {
      stop,
      end,
      entryView: endView,
      opened: this.opened,
      observations: this.observations,
      reads: this.reads,
      budget: P.budget,
      gains: this.gains,
      spoke: this.spoke,
      silenced: this.silenced,
      refusals: this.refusals,
      repliesSeen: this.repliesSeen,
      question: this.question,
      firstQuestionAt: this.firstQuestionAt,
      questions: this.questions,
      dwell: this.dwell,
      trail,
      journal: this.journal,
    };
  }
}

// The notice board of the simulation, as the walker reaches it. Not part of
// Agent Random Walk: environments decide how they are spoken to.
function simTalk(fetchFn) {
  return {
    async grants(hint) {
      if (!hint || !hint.ask) return null;
      try {
        const r = await fetchFn(hint.ask, { method: "GET" });
        if (r.status !== 200) return null;
        const j = JSON.parse(r.bytes.toString("utf8"));
        return Array.isArray(j.allow) ? j.allow : null;
      } catch (e) {
        return null;
      }
    },
    async send({ action, at, text, hint }) {
      try {
        const base = hint.ask.split("/grants?")[0];
        const r = await fetchFn(base + "/talk", {
          method: "POST",
          headers: { "content-type": "application/json" },
          body: JSON.stringify({ action, at: at.localId, text }),
        });
        if (r.status !== 200) return { accepted: false };
        const j = JSON.parse(r.bytes.toString("utf8"));
        return { accepted: j.accepted === true, thread: j.thread ? { env: at.env, localId: j.thread.localId } : null };
      } catch (e) {
        return { accepted: false };
      }
    },
  };
}

module.exports = { Walker, DEFAULTS, newMemory, simTalk };
