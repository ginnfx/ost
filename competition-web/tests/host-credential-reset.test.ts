import { describe, expect, it, vi } from "vitest";

const update = vi.fn(async () => ({ error: null as Error | null }));
vi.mock("server-only", () => ({}));
vi.mock("@/lib/server/admin-auth", () => ({
  supabaseAdmin: () => ({ auth: { admin: { updateUserById: update } } }),
}));

const { discardPasswordCredentials } =
  await import("@/lib/server/host-credentials");

describe("password set with a stolen token (X6)", () => {
  it("replaces the password and email with unknown values", async () => {
    await discardPasswordCredentials("host-1");
    await discardPasswordCredentials("host-1");
    const [first, second] = update.mock.calls as unknown as Array<
      [string, { email: string; password: string; email_confirm: boolean }]
    >;
    expect(first[0]).toBe("host-1");
    expect(first[1].email).toMatch(/^host-[a-f0-9]{36}@host\.invalid$/);
    expect(first[1].email_confirm).toBe(true);
    expect(first[1].password.length).toBeGreaterThanOrEqual(48);
    expect(first[1].password.length).toBeLessThanOrEqual(72);
    expect(second[1].password).not.toBe(first[1].password);
  });

  it("fails loudly when Auth refuses the change", async () => {
    update.mockResolvedValueOnce({ error: new Error("nope") });
    await expect(discardPasswordCredentials("host-1")).rejects.toThrow(
      "HOST_CREDENTIAL_RESET_FAILED",
    );
  });
});
