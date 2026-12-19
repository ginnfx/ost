import { readdirSync, readFileSync } from "node:fs";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

// Static checks only: these do not execute SQL or the release pipeline.
const repo = resolve(import.meta.dirname, "../..");
const read = (path: string) => readFileSync(resolve(repo, path), "utf8");
const migrations = (directory: string) =>
  readdirSync(resolve(repo, directory))
    .sort()
    .map((name) => read(`${directory}/${name}`))
    .join("\n");
/** The body of the last definition of a function, which is the one in force. */
function latest(sql: string, name: string): string {
  const definition = new RegExp(
    `create (or replace )?function private\\.${name}\\(`,
    "g",
  );
  const start = [...sql.matchAll(definition)].at(-1)?.index;
  expect(start, name).toBeDefined();
  return sql.slice(start, sql.indexOf("end $$;", start));
}
const competition = migrations("competition-web/supabase/migrations");

describe("competition SQL invariants", () => {
  it("lets the host revoke invites and withdraw participants (X1)", () => {
    expect(latest(competition, "host_revoke_invite")).toContain(
      "require_platform_host",
    );
    const withdraw = latest(competition, "host_withdraw_participant");
    expect(withdraw).toContain("require_platform_host");
    expect(withdraw).toContain("set withdrawn_at=now()");
    expect(withdraw).toContain("status='withdrawn'");
    const redeem = latest(competition, "register_invite_passkey");
    expect(redeem).toContain("revoked_at is null");
    expect(redeem).toContain("c.status='submissions_open'");
  });

  it("checks ownership before a signed-in user changes a job (X2)", () => {
    for (const name of ["media_worker_fail", "media_worker_queued"])
      expect(latest(competition, name)).toContain("p.user_id=auth.uid()");
  });

  it("hides submitter identities once listening starts (X8)", () => {
    for (const name of [
      "list_host_submission_reviews",
      "host_list_media_failures",
    ])
      expect(latest(competition, name)).toContain(
        "c.status in ('draft','submissions_open','submissions_locked')",
      );
  });

  it("only re-dispatches processing that has stalled (X9)", () => {
    expect(latest(competition, "begin_submission_processing")).toContain(
      "u.status='processing' and u.updated_at<now()-interval '30 minutes'",
    );
  });
});

describe("sync project limits (X11)", () => {
  it("closes open signup and bounds stored data", () => {
    const config = read("supabase/config.toml");
    const auth = config.slice(
      config.indexOf("\n[auth]"),
      config.indexOf("\n[auth.rate_limit]"),
    );
    expect(auth).toMatch(/^enable_signup = false$/m);
    const sql = migrations("supabase/migrations");
    expect(sql).toContain("octet_length(payload::text)");
    expect(sql).toContain("osttracker_cover_quota_allows");
  });
});

describe("release pipeline (X4)", () => {
  const release = read(".github/workflows/release.yml");
  const scripts = [
    "packaging/config.sh",
    "packaging/01_fetch_runtime.sh",
    "packaging/fetch_xcodegen.sh",
    "clients/linux/packaging/build.sh",
    "clients/windows/packaging/build.ps1",
  ].map(read);

  it("pins every action to a commit", () => {
    for (const workflow of [release, read(".github/workflows/tests.yml")])
      for (const [, ref] of workflow.matchAll(/uses:\s*[\w./-]+@(\S+)/g))
        expect(ref).toMatch(/^[0-9a-f]{40}$/);
  });

  it("gives only the release job write access", () => {
    expect(release).toMatch(/^permissions:\n  contents: read$/m);
    expect(release.match(/contents: write/g)).toHaveLength(1);
    expect(release.indexOf("contents: write")).toBeGreaterThan(
      release.indexOf("\n  release:"),
    );
  });

  it("downloads nothing from a moving target and verifies each file", () => {
    for (const script of scripts)
      expect(script).not.toMatch(/releases\/(latest|download\/continuous)/);
    expect(release).not.toContain("brew install");
    expect(release).toMatch(/choco install nsis --version=/);
    expect(scripts.join("\n").match(/[0-9a-f]{64}/g)!.length).toBeGreaterThan(
      10,
    );
  });

  it("locks every backend dependency by hash", () => {
    const lock = read("packaging/requirements.lock");
    const names =
      `${read("requirements.txt")}\n${read("clients/linux/requirements.txt")}`
        .split("\n")
        .filter((line) => line && !line.startsWith("#"))
        .map((line) => line.split(/[\[<>=~! ]/)[0].toLowerCase());
    for (const name of names) expect(lock).toContain(`\n${name}==`);
    expect(lock).toContain("--hash=sha256:");
  });
});
