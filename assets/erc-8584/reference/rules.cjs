"use strict";
// Interpretation rules that two clients have to share: what a list of exits
// allows one to conclude, what a cross-environment move resulted in, whether
// an action is eligible, and how the start and the end of a run are recorded.

const COVERAGE = ["complete", "page", "sample", "truncated"];
const REQUEST = ["OK", "ADMISSION_REQUIRED", "NOT_FOUND", "UNAVAILABLE", "STALE_VIEW", "INVALID_DESCRIPTION", "RETIRED"];
const ACTIONS = ["read", "post", "reply", "forward", "invoke", "pay"];

// pages: the pages of one list in the order received. Each page is
//   { view: { id, coverage, fromStart, next }, links: [...] }
// where `next` is null on the last page. For coverage other than "page" the
// list has exactly one page.
//
// Returns
//   conclusion  HAS_VISIBLE_EXIT | NO_VISIBLE_EXITS | UNKNOWN | STALE_VIEW
//   complete    whether `links` is the whole neighbourhood visible in this view
//   links       the usable links (empty when the view went stale)
function concludeExits(pages) {
  if (!Array.isArray(pages) || pages.length === 0) return { conclusion: "UNKNOWN", complete: false, links: [] };
  const first = pages[0].view || {};
  const coverage = first.coverage;
  if (!COVERAGE.includes(coverage)) return { conclusion: "UNKNOWN", complete: false, links: [] };

  // One view from the first page to the last. A changed view identifier means
  // the pages do not belong together: nothing of the mix may be used.
  for (const p of pages) {
    if (!p.view || p.view.id !== first.id || p.view.coverage !== coverage) {
      return { conclusion: "STALE_VIEW", complete: false, links: [] };
    }
  }

  const links = pages.flatMap((p) => (Array.isArray(p.links) ? p.links : []));
  let complete = false;
  if (coverage === "complete") {
    complete = pages.length === 1;
  } else if (coverage === "page") {
    const last = pages[pages.length - 1].view;
    complete = first.fromStart === true && (last.next === null || last.next === undefined);
  }
  if (links.length > 0) return { conclusion: "HAS_VISIBLE_EXIT", complete, links };
  return { conclusion: complete ? "NO_VISIBLE_EXITS" : "UNKNOWN", complete, links };
}

// What arriving at a place in another environment amounts to.
//   resolverStatus  0 unset, 1 active, 2 suspended, 3 retired
//   descriptor      "valid" | "mismatch" | "unavailable"
//   place           request status of the place read
// Permissions, credentials and private context of the source environment are
// never carried over, and a refused place is never replaced by a home page.
function crossOutcome({ resolverStatus, descriptor, place }) {
  const fixed = { carriedPermissions: false, autoApplied: false, fellBackToEntry: false };
  if (resolverStatus === 3) return { request: "RETIRED", arrived: false, ...fixed };
  if (resolverStatus === 0) return { request: "NOT_FOUND", arrived: false, ...fixed };
  if (resolverStatus === 2) return { request: "UNAVAILABLE", arrived: false, ...fixed };
  if (resolverStatus !== 1) return { request: "UNAVAILABLE", arrived: false, ...fixed };
  if (descriptor === "mismatch") return { request: "INVALID_DESCRIPTION", arrived: false, ...fixed };
  if (descriptor !== "valid") return { request: "UNAVAILABLE", arrived: false, ...fixed };
  if (!REQUEST.includes(place)) return { request: "UNAVAILABLE", arrived: false, ...fixed };
  return { request: place, arrived: place === "OK", ...fixed };
}

// An action is eligible only under a current grant for exactly that action,
// together with the walker's own local authorization. Hints and grants that
// were valid earlier have no force. Forwarding material additionally needs
// the source's permission to export it. Eligible never means required.
function eligible({ action, grants, localAuthorization, sourceExport }) {
  if (!ACTIONS.includes(action)) return false;
  if (!Array.isArray(grants) || !grants.includes(action)) return false;
  if (localAuthorization !== true) return false;
  if (action === "forward" && sourceExport !== "allowed") return false;
  return true;
}

// The record of one wake opportunity.
//   assignedObjectives  objectives assigned from outside for this run
//   budgetRemaining     resources the walker may still spend
//   decision            "rest" | "go"  (the walker's own decision)
function classifyWake({ assignedObjectives, budgetRemaining, decision }) {
  if (decision !== "go") return "NOT_STARTED";
  if (Array.isArray(assignedObjectives) && assignedObjectives.length > 0) return "ASSIGNED_TASK";
  if (!(budgetRemaining > 0)) return "NO_BUDGET";
  return "STARTED_WITHOUT_ASSIGNED_GOAL";
}

// The record of how a run that decided to go ended.
//   opened        whether an entry was opened at all
//   observations  number of places observed
//   stop          "choice" | "no-visible-exits" | "budget" | "interrupted" | "failure" | "timeout"
// Returns
//   end          ENTRY_FAILURE | ENDED_BY_CHOICE | NO_VISIBLE_EXITS |
//                BUDGET_EXHAUSTED | INTERRUPTED | RUNTIME_FAILURE
//   normal       false only for the two failures
//   emptyReturn  a normal end after at least one observation, with nothing gained
// Gains are recorded next to the end, never as a condition of it. A run that
// never opened an entry is a failed start, not an empty return. A walk can end
// by choice before any place was observed, for example at an entry that showed
// nothing the walker could go to; that is a normal end and not an empty return.
// "no-visible-exits" is for a complete view only: a place whose exits gave
// NO_VISIBLE_EXITS, or an entry whose complete batch was empty.
function classifyEnd({ opened, observations, discovery, contact, reward, stop }) {
  let end;
  if (!opened) end = "ENTRY_FAILURE";
  else if (stop === "choice") end = "ENDED_BY_CHOICE";
  else if (stop === "no-visible-exits") end = "NO_VISIBLE_EXITS";
  else if (stop === "budget") end = "BUDGET_EXHAUSTED";
  else if (stop === "interrupted") end = "INTERRUPTED";
  else end = "RUNTIME_FAILURE";
  const normal = end !== "ENTRY_FAILURE" && end !== "RUNTIME_FAILURE";
  const gained = !!discovery || !!contact || reward > 0;
  return { end, normal, emptyReturn: normal && observations >= 1 && !gained };
}

// What a batch read at an entry leaves a walker with. A batch is not a list of
// exits. Only a complete, empty batch shows that the entry offers nothing; an
// empty partial batch shows nothing about what else there is; and places the
// walker removed itself were visible.
//   complete  whether the batch covers the whole view, judged as for a list
//             of exits (one page with coverage "complete", or every page of one
//             view from the first to the last)
//   places    the distinct places of the batch
//   excluded  places the walker's own constraints remove
// Returns
//   outcome   HAS_PLACE | NOTHING_OFFERED | VIEW_INCOMPLETE | ALL_REMOVED_BY_WALKER
//   stop      what to hand to classifyEnd if the walk ends here, or null
function entryOutcome({ complete, places, excluded = [] }) {
  const out = new Set(excluded);
  const offered = [...new Set(places)];
  if (offered.some((p) => !out.has(p))) return { outcome: "HAS_PLACE", stop: null };
  if (offered.length > 0) return { outcome: "ALL_REMOVED_BY_WALKER", stop: "choice" };
  if (complete === true) return { outcome: "NOTHING_OFFERED", stop: "no-visible-exits" };
  return { outcome: "VIEW_INCOMPLETE", stop: "choice" };
}

// Places reachable from `start` along directed exits. Reachable is not visited.
function reachable(start, exitsOf) {
  const seen = new Set([start]);
  const queue = [start];
  while (queue.length) {
    const at = queue.shift();
    for (const to of exitsOf[at] || []) {
      if (!seen.has(to)) {
        seen.add(to);
        queue.push(to);
      }
    }
  }
  return [...seen].sort();
}

module.exports = { COVERAGE, REQUEST, ACTIONS, concludeExits, crossOutcome, eligible, classifyWake, classifyEnd, entryOutcome, reachable };
