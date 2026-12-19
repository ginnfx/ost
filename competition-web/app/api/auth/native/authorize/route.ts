import { randomBytes } from "node:crypto";
import { z } from "zod";
import { withCurrentUser } from "@/lib/server/database";
import { privateJson, sameOriginRequest, unavailable } from "@/lib/server/http";
import { clientAddress, sha256 } from "@/lib/server/webauthn";

// PKCE and state are optional until every native client sends them. A code
// issued with a challenge can only be exchanged with the matching verifier.
const schema = z
  .object({
    state: z
      .string()
      .regex(/^[A-Za-z0-9_-]{1,128}$/)
      .optional(),
    codeChallenge: z
      .string()
      .regex(/^[A-Za-z0-9_-]{43}$/)
      .optional(),
  })
  .strict();

export async function POST(request: Request) {
  if (!sameOriginRequest(request)) return unavailable();
  const body = schema.safeParse(await request.json().catch(() => null));
  if (!body.success) return unavailable();
  const { state, codeChallenge } = body.data;
  try {
    const code = randomBytes(32).toString("base64url");
    await withCurrentUser(
      async (db) => {
        await db.query(
          "select private.create_native_authorization_code($1,$2,$3)",
          [
            sha256(code),
            new Date(Date.now() + 60_000).toISOString(),
            codeChallenge ? Buffer.from(codeChallenge, "base64url") : null,
          ],
        );
      },
      (userId) => ({
        action: "login",
        subject: sha256(`${userId}:${clientAddress(request)}`),
        limit: 30,
        windowSeconds: 900,
      }),
    );
    const callback = new URL(`osttracker://competition?code=${code}`);
    if (state) callback.searchParams.set("state", state);
    return privateJson({ callbackUrl: callback.href });
  } catch {
    return unavailable();
  }
}
