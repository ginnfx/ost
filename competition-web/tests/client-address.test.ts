import { afterEach, describe, expect, it, vi } from "vitest";

vi.mock("server-only", () => ({}));
const { clientAddress } = await import("@/lib/server/webauthn");

const request = (headers: Record<string, string>) =>
  new Request("http://localhost/api", { headers });

afterEach(() => vi.unstubAllEnvs());

describe("rate-limit client identity (X7)", () => {
  it("ignores addresses the client prepended to X-Forwarded-For", () => {
    expect(
      clientAddress(
        request({ "x-forwarded-for": "198.51.100.1, 203.0.113.9" }),
      ),
    ).toBe("203.0.113.9");
  });
  it("counts from the right when more proxies are declared", () => {
    vi.stubEnv("TRUSTED_PROXY_HOPS", "2");
    expect(
      clientAddress(
        request({ "x-forwarded-for": "6.6.6.6, 203.0.113.9, 10.0.0.1" }),
      ),
    ).toBe("203.0.113.9");
  });
  it("prefers the platform-set header on Vercel", () => {
    vi.stubEnv("VERCEL", "1");
    expect(
      clientAddress(
        request({
          "x-vercel-forwarded-for": "203.0.113.9",
          "x-forwarded-for": "6.6.6.6",
        }),
      ),
    ).toBe("203.0.113.9");
  });
  it("puts values that are not IP addresses in one shared bucket", () => {
    expect(clientAddress(request({ "x-forwarded-for": "random-1" }))).toBe(
      "unknown",
    );
    expect(clientAddress(request({}))).toBe("unknown");
  });
});
