import { createHash } from "node:crypto";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { nativeAuthorizationBody } from "@/lib/native-auth";

const calls: Array<{ text: string; values: unknown[] }> = [];
const db = {
  query: async (text: string, values: unknown[] = []) => {
    calls.push({ text, values });
    return { rows: [] };
  },
};

vi.mock("server-only", () => ({}));
vi.mock("@/lib/server/admin-auth", () => ({ supabaseAdmin: () => ({}) }));
vi.mock("@/lib/server/database", () => ({
  withCurrentUser: async (
    operation: (client: typeof db, userId: string) => Promise<unknown>,
  ) => operation(db, "user-1"),
  withAppRole: async (operation: (client: typeof db) => Promise<unknown>) =>
    operation(db),
}));

const authorize = (await import("@/app/api/auth/native/authorize/route")).POST;
const exchange = (await import("@/app/api/auth/native/exchange/route")).POST;

const verifier = "v".repeat(43);
const challengeDigest = createHash("sha256").update(verifier).digest();
const challenge = challengeDigest.toString("base64url");
const post = (body: unknown) =>
  new Request("http://localhost:3000/api", {
    method: "POST",
    headers: { origin: "http://localhost:3000" },
    body: JSON.stringify(body),
  });

beforeEach(() => {
  calls.length = 0;
  process.env.NEXT_PUBLIC_SITE_URL = "http://localhost:3000";
});

describe("native sign-in binding (X10)", () => {
  it("stores the challenge with the code and echoes state", async () => {
    const response = await authorize(
      post({ state: "s".repeat(32), codeChallenge: challenge }),
    );
    const callback = new URL((await response.json()).callbackUrl);
    expect(callback.searchParams.get("state")).toBe("s".repeat(32));
    expect(callback.searchParams.get("code")).toBeTruthy();
    const stored = calls.find((call) =>
      call.text.includes("create_native_authorization_code"),
    );
    expect(stored?.values[2]).toEqual(challengeDigest);
  });

  it("presents the verifier digest when consuming the code", async () => {
    await exchange(post({ code: "c".repeat(43), codeVerifier: verifier }));
    const consumed = calls.find((call) =>
      call.text.includes("consume_native_authorization_code"),
    );
    expect(consumed?.values[1]).toEqual(challengeDigest);
  });

  it("rejects a malformed challenge", async () => {
    const response = await authorize(post({ codeChallenge: "short" }));
    expect(response.status).toBe(404);
  });

  it("forwards only S256 parameters from the sign-in page URL", () => {
    expect(
      nativeAuthorizationBody(
        `?native=1&state=abc&code_challenge=${challenge}&code_challenge_method=S256`,
      ),
    ).toEqual({ state: "abc", codeChallenge: challenge });
    expect(nativeAuthorizationBody("?native=1")).toEqual({});
    expect(() =>
      nativeAuthorizationBody(
        `?code_challenge=${challenge}&code_challenge_method=plain`,
      ),
    ).toThrow();
  });
});
