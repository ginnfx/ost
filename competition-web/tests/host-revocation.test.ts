import { beforeEach, describe, expect, it, vi } from "vitest";

const calls: Array<{ text: string; values: unknown[] }> = [];
let isHost = true;

vi.mock("server-only", () => ({}));
vi.mock("@/lib/server/database", () => {
  class HostAccessDenied extends Error {}
  return {
    HostAccessDenied,
    withHost: async (operation: (db: unknown) => Promise<unknown>) => {
      if (!isHost) throw new HostAccessDenied();
      return operation({
        query: async (text: string, values: unknown[] = []) => {
          calls.push({ text, values });
          return { rows: [] };
        },
      });
    },
  };
});

const { GET, POST } =
  await import("@/app/api/host/competitions/[competitionId]/access/route");

const competitionId = "00000000-0000-4000-8000-000000000001";
const id = "00000000-0000-4000-8000-000000000002";
const context = { params: Promise.resolve({ competitionId }) };
const post = (body: unknown, origin = "http://localhost:3000") =>
  new Request("http://localhost:3000/api", {
    method: "POST",
    headers: { origin },
    body: JSON.stringify(body),
  });

beforeEach(() => {
  calls.length = 0;
  isHost = true;
  process.env.NEXT_PUBLIC_SITE_URL = "http://localhost:3000";
});

describe("host invite revocation and participant withdrawal (X1)", () => {
  it("revokes an invite in the named competition", async () => {
    const response = await POST(
      post({ action: "revoke_invite", inviteId: id }),
      context,
    );
    expect(response.status).toBe(200);
    expect(calls[0].text).toContain("private.host_revoke_invite");
    expect(calls[0].values).toEqual([competitionId, id]);
  });

  it("withdraws a participant", async () => {
    await POST(
      post({ action: "withdraw_participant", participantId: id }),
      context,
    );
    expect(calls[0].text).toContain("private.host_withdraw_participant");
  });

  it("refuses non-hosts and cross-origin requests", async () => {
    const crossOrigin = await POST(
      post({ action: "revoke_invite", inviteId: id }, "https://evil.invalid"),
      context,
    );
    expect(crossOrigin.status).toBe(404);
    isHost = false;
    const denied = await POST(
      post({ action: "revoke_invite", inviteId: id }),
      context,
    );
    expect(denied.status).toBe(404);
    expect((await GET(post({}), context)).status).toBe(404);
    expect(calls).toEqual([]);
  });
});
