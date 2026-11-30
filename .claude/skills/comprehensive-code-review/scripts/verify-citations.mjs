#!/usr/bin/env node
// Deterministic citation verification for the comprehensive/focused code-review
// skills. Implements the spec in references/internals.md §6 so the
// orchestrator LLM never hand-executes this procedure.
//
// Usage: node verify-citations.mjs --run-dir <path> --repo-root <path>
//
// Every other input is derived from <run-dir>/raw/workflow-result.json (see
// inputsFor). Only payload.result.findings of codex-adversarial.json is
// processed; the degraded rawOutput fallback stays with the orchestrator.

import { existsSync, readFileSync, writeFileSync, mkdirSync } from "node:fs";
import path from "node:path";

import {
  VALID_DISPOSITION,
  collapseWs,
  isActiveDisposition,
  normalizeClaim,
} from "./disposition-ledger.mjs";

const MIN_QUOTE = 10;
const EXCLUDED_SEGMENTS = new Set([
  ".code-review",
  "dist",
  "build",
  "out",
  ".next",
  ".nuxt",
  ".svelte-kit",
  ".output",
  "coverage",
]);
const EXCLUDED_SUFFIXES = [".min.js", ".min.css", ".map"];
const LOCKFILES = new Set([
  "pnpm-lock.yaml",
  "package-lock.json",
  "yarn.lock",
  "bun.lock",
  "bun.lockb",
]);
const SEVERITY_RANK = { critical: 3, important: 2, minor: 1 };
const CODEX_SEVERITY_MAP = {
  critical: "critical",
  high: "important",
  medium: "important",
  low: "minor",
};

function parseArgs(argv) {
  const opts = {};
  for (let i = 0; i < argv.length; i += 2) {
    const key = argv[i];
    if (!["--run-dir", "--repo-root"].includes(key) || argv[i + 1] === undefined) {
      throw new Error("Bad argument: " + key + " (only --run-dir and --repo-root)");
    }
    opts[key.slice(2)] = argv[i + 1];
  }
  for (const req of ["run-dir", "repo-root"]) {
    if (!opts[req]) throw new Error("Missing required --" + req);
  }
  return opts;
}

// Decided from the workflow result, never from which files exist (stale files).
// Codex findings are read for a DONE track whose outcome is not degraded; a
// Codex-native result has no `codex` key, so neither Codex file is read.
function inputsFor(runDir, repoRoot, workflowResult) {
  const raw = (name) => path.join(runDir, "raw", name);
  const { mode, codex } = workflowResult;
  if (!["full", "base", "working-tree"].includes(mode)) {
    throw new Error("Bad mode in workflow-result.json: " + mode);
  }
  const usable = codex?.status === "DONE" && codex?.outcome !== "degraded";
  return {
    mode,
    codex: usable ? raw("codex-adversarial.json") : null,
    codexVerify: usable && codex.verifyRan === true ? raw("codex-verify-result.json") : null,
    changedFiles: mode === "full" ? null : raw("changed-files.txt"),
    dispositions: path.join(repoRoot, ".code-review", "dispositions.json"),
    out: raw("verified-findings.json"),
  };
}

function relKey(repoRoot, file) {
  return path.relative(repoRoot, path.resolve(repoRoot, file));
}

function isExcluded(rel) {
  const segments = rel.split(path.sep);
  if (segments.some((s) => EXCLUDED_SEGMENTS.has(s))) return true;
  const base = segments[segments.length - 1];
  if (LOCKFILES.has(base)) return true;
  return EXCLUDED_SUFFIXES.some((suf) => base.endsWith(suf));
}

// Optional Codex inputs are LLM/CLI-written; surface bad
// ones as report-visible errors, never crash the whole verification pass.
function readJsonSafe(p, label) {
  let raw;
  try {
    raw = readFileSync(p, "utf8");
  } catch (e) {
    return { error: label + " unreadable: " + e.message };
  }
  if (!raw.trim()) return { error: label + " is empty" };
  try {
    return { value: JSON.parse(raw) };
  } catch (e) {
    return { error: label + " invalid JSON: " + e.message };
  }
}

// File-content cache: returns array of lines or null if unreadable.
const fileCache = new Map();
function fileLines(repoRoot, file) {
  const abs = path.resolve(repoRoot, file);
  if (!fileCache.has(abs)) {
    // Containment: finding.file comes from LLM/Codex output reviewing
    // potentially hostile code; never read outside repoRoot (../ or absolute).
    const rel = path.relative(repoRoot, abs);
    if (rel === "" || rel.startsWith("..") || path.isAbsolute(rel)) {
      fileCache.set(abs, null);
    } else {
      try {
        fileCache.set(abs, readFileSync(abs, "utf8").split("\n"));
      } catch {
        fileCache.set(abs, null);
      }
    }
  }
  return fileCache.get(abs);
}

// §6 core check: line±2 collapsed-substring, else single-line grep rescue
// (exactly one matching line → relocated_ok). Returns {status, line}.
function verifyCitation(repoRoot, { file, line, verbatim }) {
  const quote = collapseWs(verbatim);
  if (quote.length < MIN_QUOTE) return { status: "dropped_quote_too_short" };
  const lines = fileLines(repoRoot, file);
  if (!lines) return { status: "dropped_no_match", detail: "file unreadable" };
  const window = lines.slice(Math.max(0, line - 3), line + 2).join("\n");
  if (collapseWs(window).includes(quote)) return { status: "ok", line };
  if (!String(verbatim).trim().includes("\n")) {
    const hits = [];
    lines.forEach((l, i) => {
      if (collapseWs(l).includes(quote)) hits.push(i + 1);
    });
    if (hits.length === 1) return { status: "relocated_ok", line: hits[0] };
  }
  return { status: "dropped_no_match" };
}

function main() {
  const args = parseArgs(process.argv.slice(2));
  const repoRoot = path.resolve(args["repo-root"]);
  const runDir = path.resolve(args["run-dir"]);
  const workflowResult = JSON.parse(
    readFileSync(path.join(runDir, "raw", "workflow-result.json"), "utf8"),
  );
  const opts = inputsFor(runDir, repoRoot, workflowResult);
  const changedFiles = opts.changedFiles
    ? readFileSync(opts.changedFiles, "utf8")
        .split("\n")
        .map((l) => l.trim())
        .filter(Boolean)
        .map((f) => relKey(repoRoot, f))
    : null;
  const diffMode = opts.mode !== "full";

  // --- Disposition ledger (anti-ratcheting): previously adjudicated claims.
  // Missing file = fresh repo, empty ledger. Invalid = fail-open like the Codex inputs.
  let dispositions = [];
  let dispositionsError = null;
  if (opts.dispositions && existsSync(opts.dispositions)) {
    const r = readJsonSafe(opts.dispositions, "dispositions ledger");
    if (r.error || !Array.isArray(r.value?.dispositions)) {
      dispositionsError =
        r.error || "dispositions ledger has no dispositions array";
      console.error(
        "verify-citations: " +
          dispositionsError +
          " — adjudication matching skipped",
      );
    } else {
      dispositions = r.value.dispositions.filter((d) => {
        const validShape =
          d &&
          Number.isInteger(d.id) &&
          d.fingerprint &&
          typeof d.fingerprint.file === "string" &&
          typeof d.fingerprint.title === "string";
        if (!validShape) return false;
        if (!VALID_DISPOSITION.has(d.status)) {
          console.error(
            "verify-citations: ignoring disposition #" +
              d.id +
              " with unknown status " +
              JSON.stringify(d.status),
          );
          return false;
        }
        return isActiveDisposition(d);
      });
    }
  }
  // Match = same repo-relative file AND (exact normalized title OR all of
  // >=2 fingerprint keywords present in normalized title+why). No lines, no
  // quotes — both churn under fixes.
  const matchDisposition = (f) => {
    if (!f.file) return undefined;
    const fileKey = relKey(repoRoot, f.file);
    const title = normalizeClaim(f.title || "");
    const text = normalizeClaim([f.title, f.why].filter(Boolean).join(" "));
    return dispositions.find((d) => {
      if (d.fingerprint.file !== fileKey) return false;
      if (title && title === normalizeClaim(d.fingerprint.title)) return true;
      const kws = (d.fingerprint.keywords || [])
        .map(normalizeClaim)
        .filter(Boolean);
      return kws.length >= 2 && kws.every((k) => text.includes(k));
    });
  };

  const verified = [];
  const dropped = [];
  let unmatchedCodexRefutations = 0;
  let unmatchedCodexAnnotations = 0;
  const perReviewer = {};
  const bump = (name, key) => {
    perReviewer[name] ||= {
      verified: 0,
      refuted: 0,
      adjudicated: 0,
      droppedCitation: 0,
      droppedOther: 0,
    };
    perReviewer[name][key]++;
  };
  // Genuine citation-verification failures vs. everything else (excluded
  // build output, Codex existence checks) — keeps the Calibration line honest
  // about what actually failed quote/line verification.
  const CITATION_VERIFICATIONS = new Set([
    "dropped_no_citation",
    "dropped_no_match",
    "dropped_quote_too_short",
    "dropped_systemic_incomplete",
    "dropped_systemic_anchor_unverified",
  ]);
  const drop = (finding, verification, extra) => {
    dropped.push(Object.assign({}, finding, { verification }, extra || {}));
    const bucket =
      verification === "refuted"
        ? "refuted"
        : CITATION_VERIFICATIONS.has(verification)
          ? "droppedCitation"
          : "droppedOther";
    bump(finding.reviewer, bucket);
  };
  const keep = (finding, verification) => {
    finding.verification = verification;
    if (
      diffMode &&
      changedFiles &&
      finding.kind !== "systemic" &&
      !changedFiles.includes(relKey(repoRoot, finding.file))
    ) {
      finding.outside_diff = true;
    }
    verified.push(finding);
    bump(finding.reviewer, "verified");
  };

  // --- Reviewer findings (§6 order: not-done → excluded → refuted → systemic → citation) ---
  for (const reviewer of workflowResult.reviewers || []) {
    for (const raw of reviewer.findings || []) {
      const f = { ...raw, reviewer: reviewer.name };
      // The verify stage refutes only DONE reviewers, so a BLOCKED reviewer's
      // findings were never refuted and must not ship.
      if (reviewer.status !== "DONE") {
        drop(f, "dropped_reviewer_not_done");
      } else if (f.file && isExcluded(relKey(repoRoot, f.file))) {
        drop(f, "dropped_excluded_build_output");
      } else if (f.refuted) {
        drop(f, "refuted");
      } else if (f.kind === "systemic") {
        if (!f.failure_mode || !f.scenario || (f.anchors || []).length < 2) {
          drop(f, "dropped_systemic_incomplete");
        } else {
          // Verify every anchor AND the top-level citation (the charter
          // repeats anchors[0] there, but a stale/unrelated top-level must not
          // ride in unverified behind valid anchors).
          const toCheck = [
            ...f.anchors,
            { file: f.file, line: f.line, verbatim: f.verbatim },
          ];
          const bad = toCheck.find(
            (a) => !verifyCitation(repoRoot, a).status.includes("ok"),
          );
          if (bad) {
            drop(f, "dropped_systemic_anchor_unverified", {
              detail: "anchor failed: " + bad.file + ":" + bad.line,
            });
          } else {
            keep(f, "ok");
          }
        }
      } else if (f.file && f.line && f.verbatim) {
        const res = verifyCitation(repoRoot, f);
        if (res.status === "ok" || res.status === "relocated_ok") {
          f.line = res.line;
          keep(f, res.status);
        } else {
          drop(f, res.status, res.detail ? { detail: res.detail } : undefined);
        }
      } else {
        drop(f, "dropped_no_citation");
      }
    }
  }

  // --- Codex findings (DONE, not degraded): existence-checked, not quote-verified ---
  let codexFindings = [];
  let codexPayloadError = null;
  let codexVerifyError = null;
  if (opts.codex) {
    const r = readJsonSafe(opts.codex, "codex-adversarial.json");
    if (r.error) {
      codexPayloadError = r.error;
      console.error(
        "verify-citations: " + r.error + " — Codex track dropped from this pass",
      );
    } else {
      codexFindings = (r.value.result && r.value.result.findings) || [];
    }
  }
  if (opts.codexVerify && codexFindings.length) {
    const r = readJsonSafe(opts.codexVerify, "codex-verify-result.json");
    const verify = r.value;
    if (r.error) {
      codexVerifyError = r.error;
      console.error(
        "verify-citations: " + r.error + " — Codex findings kept unrefuted",
      );
    }
    for (const v of (verify && verify.codexFindings) || []) {
      if (!v.refuted && !v.intent_question && !v.doc_basis) continue;
      // Content (this loop's target) comes from the trusted codex-adversarial
      // payload; only the refute bit is trusted from the LLM-transcribed
      // codex-verify-result. Mark every match (not just the first) so a
      // duplicate (file,line_start,title) triple can't leave a sibling
      // unrefuted, and never let an unmatched refutation vanish silently.
      const matches = codexFindings.filter(
        (c) =>
          c.file === v.file &&
          c.line_start === v.line_start &&
          c.title === v.title,
      );
      if (matches.length === 0) {
        if (v.refuted) unmatchedCodexRefutations++;
        else unmatchedCodexAnnotations++;
        console.error(
          "verify-citations: codex-verify " +
            (v.refuted ? "refutation" : "annotation") +
            " matched no finding — " +
            JSON.stringify({
              file: v.file,
              line_start: v.line_start,
              title: v.title,
            }),
        );
        continue;
      }
      for (const match of matches) {
        if (v.refuted) {
          match.refuted = true;
          match.refute_reason = v.refute_reason;
          delete match.intent_question;
          delete match.doc_basis;
        } else {
          if (v.intent_question) match.intent_question = v.intent_question;
          if (v.doc_basis) match.doc_basis = v.doc_basis;
          if (Array.isArray(v.doc_basis_candidates)) {
            match.doc_basis_candidates = v.doc_basis_candidates;
          }
        }
      }
    }
  }
  for (const c of codexFindings) {
    if (!(c.severity in CODEX_SEVERITY_MAP)) {
      console.error(
        "verify-citations: unrecognized Codex severity " +
          JSON.stringify(c.severity) +
          " for " +
          c.file +
          ":" +
          c.line_start +
          " — demoted to minor",
      );
    }
    const f = {
      reviewer: "codex-adversarial",
      severity: CODEX_SEVERITY_MAP[c.severity] || "minor",
      codex_severity: c.severity,
      file: c.file,
      line: c.line_start,
      line_end: c.line_end,
      title: c.title,
      why: c.body,
      fix_sketch: c.recommendation,
      confidence: c.confidence,
      kind: "local",
      ...(c.intent_question ? { intent_question: c.intent_question } : {}),
      ...(c.doc_basis
        ? {
            doc_basis: c.doc_basis,
            // Never taken from the LLM-transcribed annotation: native
            // criticals need two independent documentation bases.
            doc_basis_required: c.severity === "critical" ? 2 : 1,
          }
        : {}),
      ...(Array.isArray(c.doc_basis_candidates)
        ? { doc_basis_candidates: c.doc_basis_candidates }
        : {}),
    };
    if (c.refuted) {
      drop(Object.assign(f, { refute_reason: c.refute_reason }), "refuted");
    } else if (!f.file || isExcluded(relKey(repoRoot, f.file))) {
      drop(f, f.file ? "dropped_excluded_build_output" : "codex_file_missing");
    } else {
      const lines = fileLines(repoRoot, f.file);
      if (!lines) {
        drop(f, "codex_file_missing");
      } else if (
        !Number.isInteger(c.line_start) ||
        !Number.isInteger(c.line_end) ||
        c.line_start < 1 ||
        c.line_end < c.line_start ||
        c.line_end > lines.length
      ) {
        drop(f, "codex_line_out_of_range");
      } else {
        keep(f, "ok");
      }
    }
  }

  // --- Reachability downgrade: important + theoretical → minor. Criticals
  // never auto-downgrade; missing reachability stays important (conservative).
  for (const f of verified) {
    if (f.severity === "important" && f.reachability === "theoretical") {
      f.severity = "minor";
      f.downgraded_from = "important";
    }
  }

  // Documentation can change intent classification only when it carries the
  // same deterministic path/line/quote evidence required of code findings.
  // A basis that is not a {file, line, verbatim} object (e.g. a legacy string)
  // is invalid and never authoritative.
  for (const f of verified) {
    if (!f.doc_basis) continue;
    const candidates = Array.isArray(f.doc_basis_candidates)
      ? f.doc_basis_candidates
      : [f.doc_basis];
    const requiredBasisCount = Number.isInteger(f.doc_basis_required)
      ? Math.max(1, f.doc_basis_required)
      : 1;
    const verifiedBases = candidates
      .map((basis) => {
        const validShape =
          basis &&
          typeof basis === "object" &&
          typeof basis.file === "string" &&
          Number.isInteger(basis.line) &&
          typeof basis.verbatim === "string";
        const result = validShape
          ? verifyCitation(repoRoot, basis)
          : { status: "dropped_documentation_basis_invalid" };
        return { basis, result };
      })
      .filter(({ result }) =>
        ["ok", "relocated_ok"].includes(result.status),
      );
    delete f.doc_basis_candidates;
    delete f.doc_basis_required;
    if (verifiedBases.length >= requiredBasisCount) {
      const verifiedBasis = verifiedBases[0];
      f.doc_basis = {
        ...verifiedBasis.basis,
        line: verifiedBasis.result.line,
      };
      f.documentation_verification = verifiedBasis.result.status;
      delete f.intent_question;
      delete f.prior_intent_question;
    } else {
      f.documentation_basis_error = "dropped_documentation_basis_unverified";
      delete f.doc_basis;
      if (f.prior_intent_question) {
        f.intent_question = f.prior_intent_question;
        delete f.prior_intent_question;
      }
    }
  }

  // --- Adjudication split: a verified finding matching an active ledger entry
  // was already decided in a prior pass — reported separately, never
  // actionable — UNLESS it explicitly challenges that disposition by id.
  const previouslyAdjudicated = [];
  const overturnedDispositions = [];
  const dispositionMatched = [];
  for (const f of verified) {
    const d = matchDisposition(f);
    if (f.challenges_disposition != null) {
      // Challenges stay actionable (they survived their own refutation in the
      // workflow); a challenge that matches nothing is surfaced, not dropped.
      if (!d || d.id !== f.challenges_disposition) {
        f.challenge_unmatched = true;
      } else if (!overturnedDispositions.some((o) => o.id === d.id)) {
        // Recorded here, before dedup, so a dropped twin cannot lose the signal.
        overturnedDispositions.push({
          id: d.id,
          file: d.fingerprint.file,
          title: d.fingerprint.title,
        });
      }
      dispositionMatched.push(f);
    } else if (d) {
      const annotated = Object.assign({}, f, {
        disposition_id: d.id,
        disposition_status: d.status,
        disposition_reason: d.reason,
      });
      if (d.status === "intent-confirmed") {
        delete annotated.intent_question;
        annotated.intent_confirmed = true;
        dispositionMatched.push(annotated);
      } else {
        previouslyAdjudicated.push(annotated);
        bump(f.reviewer, "adjudicated");
      }
    } else {
      dispositionMatched.push(f);
    }
  }

  // --- Open Question split: intent-dependent entries are independently
  // reported and never participate in finding deduplication or blocking.
  const openQuestions = [];
  const actionable = [];
  for (const f of dispositionMatched) {
    if (f.intent_question) {
      openQuestions.push(
        Object.assign({}, f, {
          open_question: true,
          blocking: false,
          decision_required: ["critical", "important"].includes(f.severity),
        }),
      );
    } else {
      actionable.push(f);
    }
  }

  const NONBLOCKING_REVIEWERS = new Set([
    "test-coverage-reviewer",
    "simplification-reviewer",
    "comment-accuracy-reviewer",
    "documentation-reviewer",
  ]);
  const wouldBlock = (finding) =>
    finding.severity === "critical" ||
    (finding.severity === "important" &&
      !NONBLOCKING_REVIEWERS.has(finding.reviewer));

  // --- Dedup: merge evidence and provenance, not just severity. Distinct
  // active dispositions stay separate rather than silently losing a ruling.
  let duplicatesMerged = 0;
  const deduped = [];
  const sameQuote = (a, b) =>
    Boolean(a.verbatim && b.verbatim && collapseWs(a.verbatim) === collapseWs(b.verbatim));
  for (const f of actionable) {
    const fKind = f.kind || "local";
    const twin = deduped.find(
      (k) =>
        relKey(repoRoot, k.file) === relKey(repoRoot, f.file) &&
        (k.kind || "local") === fKind &&
        !(
          k.disposition_id &&
          f.disposition_id &&
          k.disposition_id !== f.disposition_id
        ) &&
        (sameQuote(k, f) ||
          (Math.abs(k.line - f.line) <= 3 &&
            // One reviewer's nearby findings are distinct defects unless quoted identically.
            !(k.reviewers || [k.reviewer]).includes(f.reviewer))),
    );
    if (twin) {
      const twinReviewers = twin.reviewers || [twin.reviewer];
      const fReviewers = f.reviewers || [f.reviewer];
      const reviewers = [...new Set([...twinReviewers, ...fReviewers])];
      const twinWasBlocking = twin.source_blocking ?? wouldBlock(twin);
      const fWasBlocking = f.source_blocking ?? wouldBlock(f);
      const preferF =
        SEVERITY_RANK[f.severity] > SEVERITY_RANK[twin.severity] ||
        (SEVERITY_RANK[f.severity] === SEVERITY_RANK[twin.severity] &&
          fWasBlocking &&
          !twinWasBlocking);
      const intentSource = [twin, f].find((item) => item.intent_confirmed);
      const intentMetadata = intentSource
        ? {
            disposition_id: intentSource.disposition_id,
            disposition_status: intentSource.disposition_status,
            disposition_reason: intentSource.disposition_reason,
          }
        : null;
      const docBasis = [twin, f].find((item) => item.doc_basis)?.doc_basis;
      if (preferF) {
        Object.assign(twin, f);
      }
      twin.reviewers = reviewers;
      twin.also_flagged_by = reviewers.filter((name) => name !== twin.reviewer);
      twin.source_blocking = twinWasBlocking || fWasBlocking;
      if (intentMetadata) {
        twin.intent_confirmed = true;
        Object.assign(twin, intentMetadata);
      }
      if (docBasis && !twin.doc_basis) twin.doc_basis = docBasis;
      duplicatesMerged++;
    } else {
      deduped.push(
        Object.assign(f, {
          reviewers: [f.reviewer],
          source_blocking: wouldBlock(f),
        }),
      );
    }
  }

  // --- Blocking: preserve the OR of each merged source's original blocking
  // classification. A later blocking reviewer can never disappear in dedup.
  let blocking = 0;
  for (const f of deduped) {
    f.blocking = Boolean(f.source_blocking);
    delete f.source_blocking;
    if (f.blocking) blocking++;
  }

  const decisionRequired = openQuestions.filter(
    (finding) => finding.decision_required,
  ).length;

  const output = {
    schemaVersion: 2,
    scopeLabel: workflowResult.scopeLabel ?? null,
    mode: opts.mode,
    reviewers: (workflowResult.reviewers || []).map((r) => ({
      name: r.name,
      status: r.status,
      verdict: r.verdict,
      blocked_reason: r.blocked_reason,
      coverage_note: r.coverage_note,
      dropped_by_cap: r.dropped_by_cap,
    })),
    findings: deduped,
    openQuestions,
    previouslyAdjudicated,
    overturnedDispositions,
    dropped,
    codexPayloadError,
    codexVerifyError,
    dispositionsError,
    stats: {
      perReviewer,
      duplicatesMerged,
      unmatchedCodexRefutations,
      unmatchedCodexAnnotations,
      previouslyAdjudicated: previouslyAdjudicated.length,
      openQuestions: openQuestions.length,
      decisionRequired,
      blocking,
    },
  };
  mkdirSync(path.dirname(path.resolve(opts.out)), { recursive: true });
  writeFileSync(opts.out, JSON.stringify(output, null, 2));
  console.log(
    `verified=${deduped.length} openQuestions=${openQuestions.length} adjudicated=${previouslyAdjudicated.length} blocking=${blocking} dropped=${dropped.length} duplicatesMerged=${duplicatesMerged}` +
      (codexPayloadError ? ` codexPayloadError=${JSON.stringify(codexPayloadError)}` : "") +
      (codexVerifyError ? ` codexVerifyError=${JSON.stringify(codexVerifyError)}` : "") +
      (dispositionsError ? ` dispositionsError=${JSON.stringify(dispositionsError)}` : "") +
      ` -> ${opts.out}`,
  );
}

main();
