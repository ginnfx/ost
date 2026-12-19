import { readdirSync, readFileSync } from "node:fs";
import { join, resolve } from "node:path";
import { beforeEach, describe, expect, it, vi } from "vitest";

const log: string[] = [];
let allowed = true;

vi.mock("server-only", () => ({}));
vi.mock("@/lib/server/auth", () => ({
  verifiedCurrentUser: async () => ({
    user: { id: "user-1" },
    accessToken: "token",
  }),
}));
vi.mock("pg", () => ({
  Pool: class {
    on() {}
    async connect() {
      return {
        query: async (text: string) => {
          if (text === "begin" || text === "commit" || text === "rollback")
            log.push(text);
          if (text.includes("rate_limit_hit")) {
            log.push("hit");
            return { rows: [{ allowed }] };
          }
          return { rows: [] };
        },
        release: () => undefined,
      };
    }
  },
}));

const { withAppRole, withCurrentUser } = await import("@/lib/server/database");
const limit = {
  action: "login" as const,
  subject: Buffer.alloc(32),
  limit: 5,
  windowSeconds: 60,
};

beforeEach(() => {
  log.length = 0;
  allowed = true;
  process.env.SUPABASE_DB_URL = "postgresql://unused";
});

describe("rate-limit accounting (X3)", () => {
  it("commits the hit before an attempt that later fails", async () => {
    await expect(
      withAppRole(
        async () => {
          throw new Error("bad passkey");
        },
        undefined,
        limit,
      ),
    ).rejects.toThrow("could not be completed");
    expect(log).toEqual(["begin", "hit", "commit", "begin", "rollback"]);
  });

  it("commits the hit for signed-in attempts too", async () => {
    await expect(
      withCurrentUser(
        async () => {
          throw new Error("stale");
        },
        () => limit,
      ),
    ).rejects.toThrow();
    expect(log.slice(0, 3)).toEqual(["begin", "hit", "commit"]);
  });

  it("does not run the attempt once the limit is exceeded", async () => {
    allowed = false;
    const operation = vi.fn(async () => undefined);
    await expect(withAppRole(operation, undefined, limit)).rejects.toThrow(
      "RATE_LIMITED",
    );
    expect(operation).not.toHaveBeenCalled();
    expect(log).toEqual(["begin", "hit", "commit"]);
  });

  it("leaves no route spending a hit inside its own attempt", () => {
    const api = resolve(import.meta.dirname, "../app/api");
    const offenders = readdirSync(api, { recursive: true, encoding: "utf8" })
      .filter((path) => path.endsWith("route.ts"))
      .filter((path) =>
        readFileSync(join(api, path), "utf8").includes("rate_limit_hit"),
      );
    expect(offenders).toEqual([]);
  });
});
