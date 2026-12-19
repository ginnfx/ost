import { generateAuthenticationOptions } from "@simplewebauthn/server";
import { cookies } from "next/headers";
import { withAppRole } from "@/lib/server/database";
import {
  failedRequest,
  privateJson,
  sameOriginRequest,
  unavailable,
} from "@/lib/server/http";
import {
  clientAddress,
  makeCeremonyCookie,
  sha256,
  webAuthnConfig,
} from "@/lib/server/webauthn";

const COOKIE = "ost_webauthn_ceremony";
export async function POST(request: Request) {
  if (!sameOriginRequest(request)) return unavailable();
  try {
    const { rpID } = webAuthnConfig();
    const options = await withAppRole(
      async () => {
        return generateAuthenticationOptions({
          rpID,
          userVerification: "required",
        });
      },
      undefined,
      {
        action: "login",
        subject: sha256(clientAddress(request)),
        limit: 12,
        windowSeconds: 900,
      },
    );
    const store = await cookies();
    store.set(
      COOKIE,
      makeCeremonyCookie({
        purpose: "passkey-login",
        challenge: options.challenge,
      }),
      {
        httpOnly: true,
        secure: process.env.NODE_ENV === "production",
        sameSite: "strict",
        path: "/api/auth",
        maxAge: 300,
      },
    );
    return privateJson(options);
  } catch (error) {
    if (error instanceof Error && error.message === "RATE_LIMITED")
      return privateJson({ error: "Try again later." }, 429);
    return failedRequest();
  }
}
