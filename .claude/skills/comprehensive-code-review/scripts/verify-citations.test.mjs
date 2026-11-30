import { test } from "node:test";
import assert from "node:assert/strict";
import { execFileSync, spawnSync } from "node:child_process";
import {
  mkdtempSync,
  rmSync,
  mkdirSync,
  writeFileSync,
  readFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";

const SCRIPT = path.join(
  path.dirname(fileURLToPath(import.meta.url)),
  "verify-citations.mjs",
);

// Builds a fixture repo plus a run dir (raw/ layout the skills produce), runs
// the script with --run-dir/--repo-root, returns parsed output. `codexTrack`
// overrides the workflow result's `codex` key (null = omit it, Codex-native).
function setup(
  t,
  {
    files = {},
    reviewers = [],
    codex,
    codexRaw,
    codexMissing,
    codexVerify,
    codexVerifyRaw,
    codexTrack,
    dispositions,
    dispositionsRaw,
    mode = "working-tree",
    changed,
    changedMissing,
  },
) {
  const dir = mkdtempSync(path.join(tmpdir(), "vc-"));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  for (const [rel, content] of Object.entries(files)) {
    const abs = path.join(dir, rel);
    mkdirSync(path.dirname(abs), { recursive: true });
    writeFileSync(abs, content);
  }
  const runDir = path.join(dir, ".code-review", "runs", "r1");
  const raw = path.join(runDir, "raw");
  mkdirSync(raw, { recursive: true });
  const hasCodex = Boolean(codex) || codexRaw !== undefined || codexMissing;
  const hasVerify = Boolean(codexVerify) || codexVerifyRaw !== undefined;
  const track =
    codexTrack !== undefined
      ? codexTrack
      : hasCodex
        ? { status: "DONE", outcome: "structured", verifyRan: hasVerify }
        : { status: "SKIPPED", outcome: null, verifyRan: false };
  const result = { scopeLabel: "test", mode, reviewers };
  if (track !== null) result.codex = track;
  writeFileSync(path.join(raw, "workflow-result.json"), JSON.stringify(result));
  if (hasCodex && !codexMissing) {
    writeFileSync(
      path.join(raw, "codex-adversarial.json"),
      codexRaw !== undefined ? codexRaw : JSON.stringify(codex),
    );
  }
  if (hasVerify) {
    writeFileSync(
      path.join(raw, "codex-verify-result.json"),
      codexVerifyRaw !== undefined ? codexVerifyRaw : JSON.stringify(codexVerify),
    );
  }
  if (!changedMissing) {
    writeFileSync(
      path.join(raw, "changed-files.txt"),
      (changed ?? Object.keys(files)).join("\n"),
    );
  }
  if (dispositions || dispositionsRaw !== undefined) {
    writeFileSync(
      path.join(dir, ".code-review", "dispositions.json"),
      dispositionsRaw !== undefined
        ? dispositionsRaw
        : JSON.stringify({ version: 1, dispositions }),
    );
  }
  const args = [SCRIPT, "--run-dir", runDir, "--repo-root", dir];
  return { dir, raw, args };
}

function run(t, fixture) {
  const { raw, args } = setup(t, fixture);
  execFileSync(process.execPath, args, { stdio: "pipe" });
  return JSON.parse(readFileSync(path.join(raw, "verified-findings.json"), "utf8"));
}

// Runs a fixture expected to fail; returns stderr.
function runFails(t, fixture, extraArgs = []) {
  const { args } = setup(t, fixture);
  const r = spawnSync(process.execPath, [...args, ...extraArgs], { encoding: "utf8" });
  assert.notEqual(r.status, 0, "expected failure, got: " + r.stdout);
  return r.stderr;
}

const SRC = [
  "function add(a, b) {",
  "  return a + b;",
  "}",
  "const total = add(1, 2);",
  "if (total > 2) {",
  "  console.log('big total');",
  "}",
  "export default add;",
].join("\n");

const finding = (over = {}) => ({
  severity: "important",
  file: "src/a.js",
  line: 2,
  verbatim: "return a + b;",
  title: "t",
  why: "w",
  ...over,
});

const reviewer = (name, findings, over = {}) => ({
  name,
  status: "DONE",
  findings,
  ...over,
});

const dispo = (over = {}) => ({
  id: 1,
  status: "accepted-risk",
  decidedBy: "user",
  fingerprint: { file: "src/a.js", title: "t", keywords: [] },
  reason: "single-writer topology",
  ...over,
});

test("happy path: quote at claimed line verifies ok", (t) => {
  const out = run(t, {
    files: { "src/a.js": SRC },
    reviewers: [reviewer("quality", [finding()])],
  });
  assert.equal(out.findings.length, 1);
  assert.equal(out.findings[0].verification, "ok");
  assert.equal(out.stats.perReviewer.quality.verified, 1);
});

test("line drift: unique single-line quote rescued as relocated_ok with corrected line", (t) => {
  const out = run(t, {
    files: { "src/a.js": SRC },
    reviewers: [
      reviewer("quality", [
        finding({ line: 1, verbatim: "console.log('big total');" }),
      ]),
    ],
  });
  assert.equal(out.findings[0].verification, "relocated_ok");
  assert.equal(out.findings[0].line, 6);
});

test("multi-match quote outside window is dropped_no_match", (t) => {
  const dup =
    "const x = 1;\nother line here\nconst x = 1;\nmore\nmore\nmore\nmore\nmore";
  const out = run(t, {
    files: { "src/a.js": dup },
    reviewers: [
      reviewer("quality", [finding({ line: 7, verbatim: "const x = 1;" })]),
    ],
  });
  assert.equal(out.findings.length, 0);
  assert.equal(out.dropped[0].verification, "dropped_no_match");
});

test("collapsed quote under 10 chars is dropped_quote_too_short", (t) => {
  const out = run(t, {
    files: { "src/a.js": SRC },
    reviewers: [reviewer("quality", [finding({ verbatim: "return  a" })])],
  });
  assert.equal(out.dropped[0].verification, "dropped_quote_too_short");
});

test("refuted finding dropped with refute_reason, counted in stats", (t) => {
  const out = run(t, {
    files: { "src/a.js": SRC },
    reviewers: [
      reviewer("security", [
        finding({ refuted: true, refute_reason: "guard at line 5" }),
      ]),
    ],
  });
  assert.equal(out.dropped[0].verification, "refuted");
  assert.equal(out.dropped[0].refute_reason, "guard at line 5");
  assert.equal(out.stats.perReviewer.security.refuted, 1);
});

test("systemic with <2 anchors is dropped_systemic_incomplete", (t) => {
  const f = finding({
    kind: "systemic",
    failure_mode: "stuck-state",
    scenario: "s",
    anchors: [{ file: "src/a.js", line: 2, verbatim: "return a + b;" }],
  });
  const out = run(t, {
    files: { "src/a.js": SRC },
    reviewers: [reviewer("systemic", [f])],
  });
  assert.equal(out.dropped[0].verification, "dropped_systemic_incomplete");
});

test("systemic with one bad anchor is dropped_systemic_anchor_unverified; good one passes", (t) => {
  const anchors = (second) => [
    { file: "src/a.js", line: 2, verbatim: "return a + b;" },
    { file: "src/a.js", line: 6, verbatim: second },
  ];
  const sys = (second) =>
    finding({
      kind: "systemic",
      failure_mode: "stuck-state",
      scenario: "s",
      anchors: anchors(second),
    });
  const bad = run(t, {
    files: { "src/a.js": SRC },
    reviewers: [reviewer("systemic", [sys("not in the file at all")])],
  });
  assert.equal(
    bad.dropped[0].verification,
    "dropped_systemic_anchor_unverified",
  );
  const good = run(t, {
    files: { "src/a.js": SRC },
    reviewers: [reviewer("systemic", [sys("console.log('big total');")])],
  });
  assert.equal(good.findings[0].verification, "ok");
});

test("systemic with valid anchors but stale top-level citation is dropped", (t) => {
  const out = run(t, {
    files: { "src/a.js": SRC },
    reviewers: [
      reviewer("systemic", [
        finding({
          kind: "systemic",
          failure_mode: "stuck-state",
          scenario: "s",
          // both anchors verify, but the top-level file/line/verbatim does not
          line: 4,
          verbatim: "this text is nowhere in the source file",
          anchors: [
            { file: "src/a.js", line: 2, verbatim: "return a + b;" },
            {
              file: "src/a.js",
              line: 6,
              verbatim: "console.log('big total');",
            },
          ],
        }),
      ]),
    ],
  });
  assert.equal(out.findings.length, 0);
  assert.equal(
    out.dropped[0].verification,
    "dropped_systemic_anchor_unverified",
  );
});

test("path escaping repoRoot (../) is never read; finding dropped_no_match", (t) => {
  const out = run(t, {
    files: { "src/a.js": SRC },
    reviewers: [
      reviewer("security", [
        finding({
          file: "../../../../../../etc/hostname",
          line: 1,
          verbatim: "some quoted string of enough length",
        }),
      ]),
    ],
  });
  assert.equal(out.findings.length, 0);
  assert.equal(out.dropped[0].verification, "dropped_no_match");
});

test("excluded paths dropped: dist/ segment and lockfile", (t) => {
  const out = run(t, {
    files: { "src/a.js": SRC },
    reviewers: [
      reviewer("quality", [
        finding({ file: "dist/a.js" }),
        finding({ file: "pnpm-lock.yaml", verbatim: "lockfileVersion: '9.0'" }),
      ]),
    ],
  });
  assert.equal(out.findings.length, 0);
  assert.equal(out.dropped.length, 2);
  assert.ok(
    out.dropped.every(
      (d) => d.verification === "dropped_excluded_build_output",
    ),
  );
});

test("review artifacts are always excluded from findings", (t) => {
  const out = run(t, {
    files: { ".code-review/runs/example/review.md": "generated review report" },
    reviewers: [
      reviewer("quality", [
        finding({
          file: ".code-review/runs/example/review.md",
          line: 1,
          verbatim: "generated review report",
        }),
      ]),
    ],
  });
  assert.equal(out.findings.length, 0);
  assert.equal(out.dropped[0].verification, "dropped_excluded_build_output");
});

test("dedup: nearby findings merge, highest severity wins, also_flagged_by set", (t) => {
  const out = run(t, {
    files: { "src/a.js": SRC },
    reviewers: [
      reviewer("quality", [finding({ severity: "minor" })]),
      reviewer("security", [
        finding({
          severity: "critical",
          line: 4,
          verbatim: "const total = add(1, 2);",
        }),
      ]),
    ],
  });
  assert.equal(out.findings.length, 1);
  assert.equal(out.findings[0].severity, "critical");
  assert.deepEqual(out.findings[0].also_flagged_by, ["quality"]);
  assert.equal(out.stats.duplicatesMerged, 1);
});

test("dedup: one reviewer's nearby findings merge only when their quotes match", (t) => {
  const distinct = run(t, {
    files: { "src/a.js": SRC },
    reviewers: [
      reviewer("quality", [
        finding(),
        finding({ line: 4, verbatim: "const total = add(1, 2);", title: "u" }),
      ]),
    ],
  });
  assert.equal(distinct.findings.length, 2);
  assert.equal(distinct.stats.duplicatesMerged, 0);
  const same = run(t, {
    files: { "src/a.js": SRC },
    reviewers: [reviewer("quality", [finding(), finding({ verbatim: "return  a +  b;", title: "u" })])],
  });
  assert.equal(same.findings.length, 1);
  assert.equal(same.stats.duplicatesMerged, 1);
});

test("codex: severity mapping, out-of-range line, missing file, refuted via codex-verify", (t) => {
  const cf = (over) => ({
    severity: "high",
    title: "T",
    body: "B",
    file: "src/a.js",
    line_start: 2,
    line_end: 3,
    confidence: 0.9,
    recommendation: "R",
    ...over,
  });
  const out = run(t, {
    files: { "src/a.js": SRC },
    reviewers: [],
    codex: {
      target: { mode: "working-tree", explicit: true },
      result: {
        verdict: "needs-attention",
        summary: "s",
        findings: [
          cf({}),
          cf({ title: "OOR", line_start: 2, line_end: 99 }),
          cf({ title: "MISS", file: "src/gone.js" }),
          cf({ title: "REF", line_start: 4 }),
        ],
        next_steps: [],
      },
    },
    codexVerify: {
      codexFindings: [
        {
          file: "src/a.js",
          line_start: 4,
          title: "REF",
          refuted: true,
          refute_reason: "no such path",
        },
      ],
    },
  });
  assert.equal(out.findings.length, 1);
  assert.equal(out.findings[0].severity, "important");
  assert.equal(out.findings[0].codex_severity, "high");
  const byTitle = (title) => out.dropped.find((d) => d.title === title);
  assert.equal(byTitle("OOR").verification, "codex_line_out_of_range");
  assert.equal(byTitle("MISS").verification, "codex_file_missing");
  assert.equal(byTitle("REF").verification, "refuted");
  assert.equal(byTitle("REF").refute_reason, "no such path");
});

test("outside_diff tagged in base mode, absent in full mode", (t) => {
  const fixture = {
    files: { "src/a.js": SRC },
    reviewers: [reviewer("quality", [finding()])],
    changed: ["src/other.js"],
  };
  const base = run(t, { ...fixture, mode: "base" });
  assert.equal(base.findings[0].outside_diff, true);
  const full = run(t, { ...fixture, mode: "full" });
  assert.equal(full.findings[0].outside_diff, undefined);
});

test("dedup never merges a local finding with a systemic finding at the same site", (t) => {
  const out = run(t, {
    files: { "src/a.js": SRC },
    reviewers: [
      reviewer("quality", [finding({ line: 2, verbatim: "return a + b;" })]),
      reviewer("systemic", [
        finding({
          kind: "systemic",
          line: 2,
          verbatim: "return a + b;",
          failure_mode: "stuck-state",
          scenario: "s",
          anchors: [
            { file: "src/a.js", line: 2, verbatim: "return a + b;" },
            {
              file: "src/a.js",
              line: 6,
              verbatim: "console.log('big total');",
            },
          ],
        }),
      ]),
    ],
  });
  assert.equal(out.findings.length, 2);
  assert.equal(out.stats.duplicatesMerged, 0);
  assert.ok(out.findings.every((f) => !f.also_flagged_by));
});

test("codex payload empty/missing/invalid: surfaced, reviewers still verified", (t) => {
  for (const bad of [
    { codexRaw: "" },
    { codexRaw: "  \n" },
    { codexRaw: "{ not json" },
    { codexMissing: true },
  ]) {
    const out = run(t, {
      files: { "src/a.js": SRC },
      reviewers: [reviewer("quality", [finding({})])],
      ...bad,
    });
    assert.ok(out.codexPayloadError, JSON.stringify(bad));
    assert.equal(out.codexVerifyError, null);
    assert.equal(out.findings.length, 1); // reviewer finding survives
    assert.equal(out.findings[0].reviewer, "quality");
    assert.equal(out.dropped.length, 0);
  }
});

test("codex degraded payload (result null): no error, no codex findings", (t) => {
  const out = run(t, {
    files: { "src/a.js": SRC },
    reviewers: [reviewer("quality", [finding({})])],
    codex: {
      target: { mode: "working-tree", explicit: true },
      result: null,
      rawOutput: "narrative text",
    },
  });
  assert.equal(out.codexPayloadError, null);
  assert.equal(out.findings.length, 1);
  assert.equal(out.findings[0].reviewer, "quality");
});

test("codex-verify empty/invalid: surfaced, codex findings kept unrefuted", (t) => {
  for (const raw of ["", "{ not json"]) {
    const out = run(t, {
      files: { "src/a.js": SRC },
      reviewers: [],
      codex: {
        target: { mode: "working-tree", explicit: true },
        result: {
          verdict: "needs-attention",
          summary: "s",
          findings: [
            {
              severity: "high",
              title: "T",
              body: "B",
              file: "src/a.js",
              line_start: 2,
              line_end: 3,
              confidence: 0.9,
              recommendation: "R",
            },
          ],
          next_steps: [],
        },
      },
      codexVerifyRaw: raw,
    });
    assert.ok(out.codexVerifyError, JSON.stringify(raw));
    assert.equal(out.codexPayloadError, null);
    assert.equal(out.findings.length, 1); // unrefuted, ships
    assert.equal(out.findings[0].reviewer, "codex-adversarial");
  }
});

test("codex excludes backstop: build-output path dropped, missing file field dropped", (t) => {
  const cf = (over) => ({
    severity: "high",
    title: "T",
    body: "B",
    file: "src/a.js",
    line_start: 2,
    line_end: 3,
    confidence: 0.9,
    ...over,
  });
  const out = run(t, {
    files: { "src/a.js": SRC },
    reviewers: [],
    codex: {
      target: { mode: "working-tree", explicit: true },
      result: {
        verdict: "needs-attention",
        summary: "s",
        findings: [
          cf({ title: "DIST", file: "dist/bundle.js" }),
          cf({ title: "NOFILE", file: undefined }),
        ],
        next_steps: [],
      },
    },
  });
  assert.equal(out.findings.length, 0);
  const byTitle = (title) => out.dropped.find((d) => d.title === title);
  assert.equal(byTitle("DIST").verification, "dropped_excluded_build_output");
  assert.equal(byTitle("NOFILE").verification, "codex_file_missing");
});

test("unmatched codex refutation is surfaced in stats, not silently discarded", (t) => {
  const cf = (over) => ({
    severity: "high",
    title: "T",
    body: "B",
    file: "src/a.js",
    line_start: 2,
    line_end: 3,
    confidence: 0.9,
    ...over,
  });
  const out = run(t, {
    files: { "src/a.js": SRC },
    reviewers: [],
    codex: {
      target: { mode: "working-tree", explicit: true },
      result: {
        verdict: "needs-attention",
        summary: "s",
        findings: [cf({})],
        next_steps: [],
      },
    },
    codexVerify: {
      codexFindings: [
        {
          // title drifted from "T" to "T2" — no finding matches this refutation
          file: "src/a.js",
          line_start: 2,
          title: "T2",
          refuted: true,
          refute_reason: "drifted",
        },
      ],
    },
  });
  // The unmatched refutation must not silently drop; the original finding
  // still ships as verified.
  assert.equal(out.findings.length, 1);
  assert.equal(out.stats.unmatchedCodexRefutations, 1);
});

test("Codex intent/doc annotations copy through and unmatched annotations warn separately", (t) => {
  const codexFinding = {
    severity: "low",
    title: "Policy may be intentional",
    body: "Behavior depends on retry policy",
    file: "src/a.js",
    line_start: 2,
    line_end: 2,
    confidence: 0.7,
  };
  const out = run(t, {
    files: { "src/a.js": SRC },
    reviewers: [],
    codex: {
      target: { mode: "working-tree", explicit: true },
      result: { verdict: "needs-attention", summary: "s", findings: [codexFinding] },
    },
    codexVerify: {
      codexFindings: [
        {
          ...codexFinding,
          intent_question: "Should retry exhaustion be treated as success here?",
        },
        {
          ...codexFinding,
          title: "unmatched",
          doc_basis: {
            file: "README.md",
            line: 1,
            verbatim: "Retries must surface as failures.",
          },
        },
      ],
    },
  });
  assert.equal(out.findings.length, 0);
  assert.equal(out.openQuestions.length, 1);
  assert.equal(out.openQuestions[0].codex_severity, "low");
  assert.match(out.openQuestions[0].intent_question, /retry exhaustion/);
  assert.equal(out.openQuestions[0].blocking, false);
  assert.equal(out.stats.unmatchedCodexRefutations, 0);
  assert.equal(out.stats.unmatchedCodexAnnotations, 1);
});

test("Codex refutation takes precedence over intent annotations", (t) => {
  const c = {
    severity: "medium",
    title: "T",
    body: "B",
    file: "src/a.js",
    line_start: 2,
    line_end: 2,
    confidence: 0.8,
  };
  const out = run(t, {
    files: { "src/a.js": SRC },
    reviewers: [],
    codex: { target: { mode: "working-tree" }, result: { findings: [c] } },
    codexVerify: {
      codexFindings: [
        {
          ...c,
          refuted: true,
          refute_reason: "Guard proves the path impossible",
          intent_question: "Should this path be permitted by policy?",
        },
      ],
    },
  });
  assert.equal(out.openQuestions.length, 0);
  assert.equal(out.findings.length, 0);
  assert.equal(out.dropped[0].verification, "refuted");
});

test("Calibration buckets: exclusion/existence drops land in droppedOther, not droppedCitation", (t) => {
  const out = run(t, {
    files: { "src/a.js": SRC },
    reviewers: [
      reviewer("quality", [finding({ file: "dist/a.js" })]),
      reviewer("security", [
        finding({ verbatim: "too short" }), // < 10 chars collapsed -> citation failure
      ]),
    ],
  });
  assert.equal(out.stats.perReviewer.quality.droppedOther, 1);
  assert.equal(out.stats.perReviewer.quality.droppedCitation, 0);
  assert.equal(out.stats.perReviewer.security.droppedCitation, 1);
  assert.equal(out.stats.perReviewer.security.droppedOther, 0);
});

// --- Disposition ledger (anti-ratcheting) ---

test("disposition exact-title match is adjudicated, not actionable", (t) => {
  const out = run(t, {
    files: { "src/a.js": SRC },
    reviewers: [reviewer("quality", [finding()])],
    dispositions: [dispo()],
  });
  assert.equal(out.findings.length, 0);
  assert.equal(out.previouslyAdjudicated.length, 1);
  assert.equal(out.previouslyAdjudicated[0].disposition_id, 1);
  assert.equal(out.previouslyAdjudicated[0].disposition_status, "accepted-risk");
  assert.equal(
    out.previouslyAdjudicated[0].disposition_reason,
    "single-writer topology",
  );
  assert.equal(out.stats.previouslyAdjudicated, 1);
  assert.equal(out.stats.blocking, 0);
  assert.equal(out.stats.perReviewer.quality.adjudicated, 1);
});

test("disposition keyword match catches reworded title", (t) => {
  const out = run(t, {
    files: { "src/a.js": SRC },
    reviewers: [
      reviewer("quality", [
        finding({ title: "Race: TOCTOU between stat and rename!" }),
      ]),
    ],
    dispositions: [
      dispo({
        fingerprint: {
          file: "src/a.js",
          title: "completely different wording",
          keywords: ["toctou", "rename"],
        },
      }),
    ],
  });
  assert.equal(out.findings.length, 0);
  assert.equal(out.previouslyAdjudicated.length, 1);
});

test("single-keyword fingerprint and wrong-file fingerprint never match", (t) => {
  const out = run(t, {
    files: { "src/a.js": SRC },
    reviewers: [
      reviewer("quality", [finding({ title: "toctou in the finalizer" })]),
    ],
    dispositions: [
      dispo({
        fingerprint: { file: "src/a.js", title: "x", keywords: ["toctou"] },
      }),
      dispo({
        id: 2,
        fingerprint: { file: "src/other.js", title: "toctou in the finalizer" },
      }),
    ],
  });
  assert.equal(out.findings.length, 1);
  assert.equal(out.previouslyAdjudicated.length, 0);
});

test("codex finding matching a refuted entry is adjudicated (blind re-raise regression)", (t) => {
  const out = run(t, {
    files: { "src/a.js": SRC },
    reviewers: [],
    codex: {
      target: { mode: "working-tree", explicit: true },
      result: {
        verdict: "needs-attention",
        summary: "s",
        findings: [
          {
            severity: "high",
            title: "unrelated title",
            body: "possible TOCTOU: stat then rename may race",
            file: "src/a.js",
            line_start: 2,
            line_end: 3,
            confidence: 0.9,
            recommendation: "R",
          },
        ],
        next_steps: [],
      },
    },
    dispositions: [
      dispo({
        status: "refuted",
        fingerprint: {
          file: "src/a.js",
          title: "TOCTOU in finalizer",
          keywords: ["toctou", "stat", "rename"],
        },
      }),
    ],
  });
  assert.equal(out.findings.length, 0);
  assert.equal(out.previouslyAdjudicated.length, 1);
  assert.equal(out.previouslyAdjudicated[0].reviewer, "codex-adversarial");
  assert.equal(out.previouslyAdjudicated[0].disposition_status, "refuted");
  assert.equal(out.stats.blocking, 0);
});

test("challenge with matching id stays actionable; unmatched id is annotated", (t) => {
  const matched = run(t, {
    files: { "src/a.js": SRC },
    reviewers: [reviewer("quality", [finding({ challenges_disposition: 1 })])],
    dispositions: [dispo()],
  });
  assert.equal(matched.findings.length, 1);
  assert.equal(matched.findings[0].challenge_unmatched, undefined);
  assert.equal(matched.previouslyAdjudicated.length, 0);
  assert.deepEqual(matched.overturnedDispositions, [
    { id: 1, file: "src/a.js", title: "t" },
  ]);
  const unmatched = run(t, {
    files: { "src/a.js": SRC },
    reviewers: [reviewer("quality", [finding({ challenges_disposition: 99 })])],
    dispositions: [dispo()],
  });
  assert.equal(unmatched.findings.length, 1);
  assert.equal(unmatched.findings[0].challenge_unmatched, true);
  assert.deepEqual(unmatched.overturnedDispositions, []);
});

test("overturned entries never suppress", (t) => {
  const out = run(t, {
    files: { "src/a.js": SRC },
    reviewers: [reviewer("quality", [finding()])],
    dispositions: [dispo({ status: "overturned" })],
  });
  assert.equal(out.findings.length, 1);
  assert.equal(out.previouslyAdjudicated.length, 0);
});

test("missing ledger file is a no-op; invalid ledger fails open with dispositionsError", (t) => {
  const missing = run(t, {
    files: { "src/a.js": SRC },
    reviewers: [reviewer("quality", [finding()])],
  });
  assert.equal(missing.dispositionsError, null);
  assert.equal(missing.findings.length, 1);
  for (const raw of ["{ not json", JSON.stringify({ version: 1 })]) {
    const bad = run(t, {
      files: { "src/a.js": SRC },
      reviewers: [reviewer("quality", [finding()])],
      dispositionsRaw: raw,
    });
    assert.ok(bad.dispositionsError, raw);
    assert.equal(bad.findings.length, 1);
  }
});

test("adjudicated finding does not participate in dedup", (t) => {
  const out = run(t, {
    files: { "src/a.js": SRC },
    reviewers: [
      reviewer("quality", [finding()]), // title "t" matches ledger
      reviewer("security", [
        finding({ title: "other issue", line: 4, verbatim: "const total = add(1, 2);" }),
      ]),
    ],
    dispositions: [dispo()],
  });
  assert.equal(out.previouslyAdjudicated.length, 1);
  assert.equal(out.findings.length, 1);
  assert.equal(out.findings[0].reviewer, "security");
  assert.equal(out.stats.duplicatesMerged, 0);
  assert.ok(!out.findings[0].also_flagged_by);
});

test("intent questions route after checks, remain independent, and never block or dedup", (t) => {
  const out = run(t, {
    files: { "src/a.js": SRC },
    reviewers: [
      reviewer("quality", [
        finding({ title: "plain defect" }),
        finding({
          title: "intent A",
          intent_question: "Should addition intentionally permit string coercion?",
        }),
      ]),
      reviewer("security", [
        finding({
          title: "intent B",
          intent_question: "Must callers guarantee that both operands are numbers?",
        }),
      ]),
    ],
  });
  assert.equal(out.findings.length, 1);
  assert.equal(out.openQuestions.length, 2);
  assert.equal(out.stats.openQuestions, 2);
  assert.equal(out.stats.decisionRequired, 2);
  assert.ok(out.openQuestions.every((q) => q.decision_required));
  assert.equal(out.stats.duplicatesMerged, 0);
  assert.ok(out.openQuestions.every((q) => q.open_question && !q.blocking));
  assert.equal(out.stats.blocking, 1);
});

test("question routing still enforces citation, systemic, and reachability checks", (t) => {
  const question = "Should this recovery contract intentionally have no exit path?";
  const out = run(t, {
    files: { "src/a.js": SRC },
    reviewers: [
      reviewer("quality", [
        finding({ title: "good", reachability: "theoretical", intent_question: question }),
        finding({ title: "bad citation", verbatim: "not in this source", intent_question: question }),
      ]),
      reviewer("systemic", [
        finding({ title: "bad systemic", kind: "systemic", intent_question: question }),
      ]),
    ],
  });
  assert.equal(out.openQuestions.length, 1);
  assert.equal(out.openQuestions[0].severity, "minor");
  assert.equal(out.openQuestions[0].downgraded_from, "important");
  assert.equal(out.dropped.length, 2);
  assert.equal(out.stats.decisionRequired, 0);
});

test("documentation basis is independently verified and invalid promotion restores its question", (t) => {
  const question = "Should failed retries intentionally be treated as success?";
  const out = run(t, {
    files: {
      "src/a.js": SRC,
      "docs/contract.md": "Retry contract\nFailed retries must surface to callers.\n",
    },
    reviewers: [
      reviewer("quality", [
        finding({
          title: "documented",
          doc_basis: {
            file: "docs/contract.md",
            line: 2,
            verbatim: "Failed retries must surface to callers.",
          },
        }),
        finding({
          title: "bad promoted citation",
          line: 6,
          verbatim: "console.log('big total');",
          prior_intent_question: question,
          doc_basis: {
            file: "docs/contract.md",
            line: 2,
            verbatim: "This quote does not exist in the document.",
          },
        }),
      ]),
    ],
  });
  assert.equal(out.findings.length, 1);
  assert.deepEqual(out.findings[0].doc_basis, {
    file: "docs/contract.md",
    line: 2,
    verbatim: "Failed retries must surface to callers.",
  });
  assert.equal(out.openQuestions.length, 1);
  assert.equal(out.openQuestions[0].intent_question, question);
  assert.match(out.openQuestions[0].documentation_basis_error, /unverified/);
});

test("critical documentation promotion requires every vote in its quorum to verify", (t) => {
  const question = "Should failed retries intentionally be treated as success?";
  const out = run(t, {
    files: {
      "src/a.js": SRC,
      "docs/contract.md": "Failed retries must surface to callers.\n",
    },
    reviewers: [reviewer("quality", [finding({
      severity: "critical",
      prior_intent_question: question,
      doc_basis: {
        file: "docs/contract.md",
        line: 1,
        verbatim: "Failed retries must surface to callers.",
      },
      doc_basis_candidates: [
        {
          file: "docs/contract.md",
          line: 1,
          verbatim: "Failed retries must surface to callers.",
        },
        {
          file: "docs/contract.md",
          line: 1,
          verbatim: "This independent vote hallucinated its quote.",
        },
      ],
      doc_basis_required: 2,
    })])],
  });
  assert.equal(out.findings.length, 0);
  assert.equal(out.openQuestions.length, 1);
  assert.equal(out.openQuestions[0].intent_question, question);
  assert.equal(out.stats.decisionRequired, 1);
});

test("by-design suppresses a question; intent-confirmed restores normal finding policy", (t) => {
  const q = finding({
    intent_question: "Should addition intentionally permit string coercion?",
  });
  const byDesign = run(t, {
    files: { "src/a.js": SRC },
    reviewers: [reviewer("quality", [q])],
    dispositions: [dispo({ status: "by-design", decidedBy: "user" })],
  });
  assert.equal(byDesign.openQuestions.length, 0);
  assert.equal(byDesign.previouslyAdjudicated.length, 1);
  assert.equal(byDesign.previouslyAdjudicated[0].disposition_status, "by-design");

  const confirmed = run(t, {
    files: { "src/a.js": SRC },
    reviewers: [reviewer("quality", [q])],
    dispositions: [
      dispo({ status: "intent-confirmed", decidedBy: "user", reason: "Must be numeric" }),
    ],
  });
  assert.equal(confirmed.openQuestions.length, 0);
  assert.equal(confirmed.findings.length, 1);
  assert.equal(confirmed.findings[0].intent_confirmed, true);
  assert.equal(confirmed.findings[0].disposition_status, "intent-confirmed");
  assert.equal(confirmed.findings[0].blocking, true);
});

test("intent challenge precedence and invalidly attributed intent rulings are actionable", (t) => {
  const challenged = run(t, {
    files: { "src/a.js": SRC },
    reviewers: [
      reviewer("quality", [
        finding({
          intent_question: "Should addition intentionally permit string coercion?",
          challenges_disposition: 1,
        }),
      ]),
    ],
    dispositions: [dispo({ status: "by-design", decidedBy: "user" })],
  });
  assert.equal(challenged.openQuestions.length, 1);
  assert.equal(challenged.previouslyAdjudicated.length, 0);

  for (const status of ["by-design", "intent-confirmed"]) {
    const invalid = run(t, {
      files: { "src/a.js": SRC },
      reviewers: [reviewer("quality", [finding({ intent_question: "Should this be intentional behavior?" })])],
      dispositions: [dispo({ status, decidedBy: "report" })],
    });
    assert.equal(invalid.openQuestions.length, 1, status);
    assert.equal(invalid.previouslyAdjudicated.length, 0, status);
  }
});

// --- Reachability downgrade + blocking ---

test("important+theoretical downgrades to minor; critical/conditional/missing unchanged", (t) => {
  const out = run(t, {
    files: {
      "src/a.js": SRC,
      "src/b.js": SRC,
      "src/c.js": SRC,
      "src/d.js": SRC,
    },
    reviewers: [
      reviewer("quality", [
        finding({ title: "theo", reachability: "theoretical" }),
        finding({
          title: "crit",
          severity: "critical",
          reachability: "theoretical",
          file: "src/b.js",
        }),
      ]),
      reviewer("security", [
        finding({ title: "cond", reachability: "conditional", file: "src/c.js" }),
        finding({ title: "none", file: "src/d.js" }),
      ]),
    ],
  });
  const byTitle = (title) => out.findings.find((f) => f.title === title);
  assert.equal(byTitle("theo").severity, "minor");
  assert.equal(byTitle("theo").downgraded_from, "important");
  assert.equal(byTitle("theo").blocking, false);
  assert.equal(byTitle("crit").severity, "critical");
  assert.equal(byTitle("crit").blocking, true);
  assert.equal(byTitle("cond").severity, "important");
  assert.equal(byTitle("cond").blocking, true);
  assert.equal(byTitle("none").severity, "important");
  assert.equal(byTitle("none").blocking, true);
  assert.equal(out.stats.blocking, 3);
});

test("blocking matrix: importants from nonblocking reviewers never block; criticals always do", (t) => {
  const out = run(t, {
    files: { "src/a.js": SRC },
    reviewers: [
      reviewer("test-coverage-reviewer", [finding({ title: "gap" })]),
      reviewer("simplification-reviewer", [
        finding({
          title: "simplify",
          severity: "critical",
          line: 6,
          verbatim: "console.log('big total');",
        }),
      ]),
    ],
  });
  const byTitle = (title) => out.findings.find((f) => f.title === title);
  assert.equal(byTitle("gap").blocking, false);
  assert.equal(byTitle("simplify").blocking, true);
  assert.equal(out.stats.blocking, 1);
});

test("dedup preserves blocking when a blocking reviewer merges into a nonblocking finding", (t) => {
  const out = run(t, {
    files: { "src/a.js": SRC },
    reviewers: [
      reviewer("test-coverage-reviewer", [finding({ title: "same defect" })]),
      reviewer("quality-reviewer", [finding({ title: "same defect" })]),
    ],
  });
  assert.equal(out.findings.length, 1);
  assert.equal(out.findings[0].blocking, true);
  assert.deepEqual(new Set(out.findings[0].reviewers), new Set([
    "test-coverage-reviewer",
    "quality-reviewer",
  ]));
});

test("dedup preserves verified documentation evidence when the primary finding changes", (t) => {
  const basis = {
    file: "docs/contract.md",
    line: 1,
    verbatim: "Addition must reject non-numeric operands.",
  };
  const out = run(t, {
    files: {
      "src/a.js": SRC,
      "docs/contract.md": `${basis.verbatim}\n`,
    },
    reviewers: [
      reviewer("documentation-reviewer", [finding({ severity: "minor", doc_basis: basis })]),
      reviewer("security-reviewer", [finding({ severity: "critical" })]),
    ],
  });
  assert.equal(out.findings.length, 1);
  assert.equal(out.findings[0].reviewer, "security-reviewer");
  assert.deepEqual(out.findings[0].doc_basis, basis);
});

test("BLOCKED reviewer findings are dropped as never refuted", (t) => {
  const out = run(t, {
    files: { "src/a.js": SRC },
    reviewers: [
      reviewer("quality", [finding({ severity: "critical" })], {
        status: "BLOCKED",
        blocked_reason: "could not finish",
      }),
    ],
  });
  assert.equal(out.findings.length, 0);
  assert.equal(out.dropped.length, 1);
  assert.equal(out.dropped[0].verification, "dropped_reviewer_not_done");
  assert.equal(out.stats.perReviewer.quality.droppedOther, 1);
});

for (const hasFindings of [true, false]) {
  test(`partial DONE preserves coverage with findings=${hasFindings}`, (t) => {
    const coverage_note =
      "Context capacity exhausted after inspecting src/a.js; remaining UI changes unreviewed.";
    const out = run(t, {
      files: { "src/a.js": SRC },
      reviewers: [
        reviewer(
          "quality-reviewer",
          hasFindings
            ? [
                finding({ title: "valid", reachability: "direct" }),
                finding({ title: "refuted", refuted: true }),
                finding({ title: "invalid", verbatim: "not present in source" }),
              ]
            : [],
          { coverage_note },
        ),
      ],
    });
    assert.equal(out.reviewers[0].status, "DONE");
    assert.equal(out.reviewers[0].coverage_note, coverage_note);
    assert.equal(out.findings.length, hasFindings ? 1 : 0);
    assert.equal(out.dropped.length, hasFindings ? 2 : 0);
    if (hasFindings) {
      assert.equal(out.findings[0].title, "valid");
      assert.equal(out.stats.blocking, 1);
    }
  });
}

test("a ledger entry with an unknown status never suppresses a finding", (t) => {
  const out = run(t, {
    files: { "src/a.js": SRC },
    reviewers: [reviewer("quality", [finding()])],
    dispositions: [dispo({ status: "wontfix" })],
  });
  assert.equal(out.findings.length, 1);
  assert.equal(out.previouslyAdjudicated.length, 0);
});

test("a critical Codex doc_basis needs two verified bases; a non-critical needs one", (t) => {
  const good = {
    file: "docs/contract.md",
    line: 1,
    verbatim: "Failed retries must surface to callers.",
  };
  const bad = { ...good, verbatim: "This independent vote hallucinated its quote." };
  const codexFinding = (severity) => ({
    severity,
    title: "Retries swallowed",
    body: "b",
    file: "src/a.js",
    line_start: 2,
    line_end: 2,
    confidence: 0.9,
  });
  const verifyPass = (severity, candidates) =>
    run(t, {
      files: { "src/a.js": SRC, "docs/contract.md": "Failed retries must surface to callers.\n" },
      codex: {
        target: { mode: "working-tree", explicit: true },
        result: { verdict: "needs-attention", summary: "s", findings: [codexFinding(severity)] },
      },
      codexVerify: {
        codexFindings: [
          {
            ...codexFinding(severity),
            doc_basis: good,
            doc_basis_candidates: candidates,
          },
        ],
      },
    }).findings[0];
  const critOne = verifyPass("critical", [good, bad]);
  assert.ok(critOne.documentation_basis_error);
  assert.equal(critOne.doc_basis, undefined);
  const critTwo = verifyPass("critical", [good, good]);
  assert.equal(critTwo.documentation_verification, "ok");
  const highOne = verifyPass("high", [good, bad]);
  assert.equal(highOne.documentation_verification, "ok");
});

// --- Input derivation from --run-dir: decided by workflow-result.json, never by
// which files happen to exist (stale files from an earlier pass).
const codexOne = {
  target: { mode: "working-tree", explicit: true },
  result: {
    verdict: "needs-attention",
    summary: "s",
    findings: [
      {
        severity: "high",
        title: "CX",
        body: "B",
        file: "src/a.js",
        line_start: 2,
        line_end: 3,
        confidence: 0.9,
        recommendation: "R",
      },
    ],
    next_steps: [],
  },
};
const refuteCx = {
  codexFindings: [
    { file: "src/a.js", line_start: 2, title: "CX", refuted: true, refute_reason: "nope" },
  ],
};
const codexIds = (out) =>
  [...out.findings, ...out.dropped].filter((f) => f.reviewer === "codex-adversarial");

test("derive: codex files are not read for a SKIPPED, BLOCKED or degraded track", (t) => {
  const base = { files: { "src/a.js": SRC }, reviewers: [], codex: codexOne };
  assert.equal(codexIds(run(t, base)).length, 1);
  for (const codexTrack of [
    { status: "SKIPPED", outcome: null, verifyRan: false },
    { status: "BLOCKED", outcome: null, verifyRan: false },
    { status: "DONE", outcome: "degraded", verifyRan: false },
    null, // Codex-native run: no codex key
  ]) {
    const out = run(t, { ...base, codexTrack });
    assert.equal(codexIds(out).length, 0, JSON.stringify(codexTrack));
    assert.equal(out.codexPayloadError, null);
  }
});

test("derive: a DONE track without an outcome still yields its codex findings", (t) => {
  const base = { files: { "src/a.js": SRC }, reviewers: [], codex: codexOne };
  for (const codexTrack of [
    { status: "DONE", outcome: null, verifyRan: false },
    { status: "DONE", verifyRan: false },
  ]) {
    const out = run(t, { ...base, codexTrack });
    assert.equal(codexIds(out).length, 1, JSON.stringify(codexTrack));
    assert.equal(out.codexPayloadError, null);
  }
});

test("derive: codex-verify-result.json is applied only when verifyRan is true", (t) => {
  const base = { files: { "src/a.js": SRC }, reviewers: [], codex: codexOne, codexVerify: refuteCx };
  const ran = run(t, base);
  assert.equal(ran.findings.length, 0);
  assert.equal(ran.dropped[0].verification, "refuted");
  const notRan = run(t, {
    ...base,
    codexTrack: { status: "DONE", outcome: "structured", verifyRan: false },
  });
  assert.equal(notRan.findings.length, 1);
  assert.equal(notRan.codexVerifyError, null);
});

test("derive: a file the result requires but that is missing is reported", (t) => {
  const noVerify = run(t, {
    files: { "src/a.js": SRC },
    reviewers: [],
    codex: codexOne,
    codexTrack: { status: "DONE", outcome: "structured", verifyRan: true },
  });
  assert.match(noVerify.codexVerifyError, /unreadable/);
  const noChanged = runFails(t, { files: { "src/a.js": SRC }, mode: "base", changedMissing: true });
  assert.match(noChanged, /changed-files\.txt/);
});

test("derive: mode comes from the workflow result; full mode ignores changed-files", (t) => {
  const fixture = {
    files: { "src/a.js": SRC },
    reviewers: [reviewer("quality", [finding()])],
    changed: ["src/other.js"],
  };
  const full = run(t, { ...fixture, mode: "full" });
  assert.equal(full.mode, "full");
  assert.equal(full.findings[0].outside_diff, undefined);
  assert.equal(run(t, { ...fixture, mode: "full", changedMissing: true }).mode, "full");
  assert.match(runFails(t, { ...fixture, mode: "bogus" }), /mode/);
});

test("derive: only --run-dir and --repo-root are accepted", (t) => {
  const fixture = { files: { "src/a.js": SRC } };
  assert.match(runFails(t, fixture, ["--mode", "full"]), /--mode/);
  const { dir } = setup(t, fixture);
  const r = spawnSync(process.execPath, [SCRIPT, "--repo-root", dir], { encoding: "utf8" });
  assert.notEqual(r.status, 0);
  assert.match(r.stderr, /--run-dir/);
});
