/**
 * Reads the PKCE and state parameters a native app put on the sign-in URL.
 * The server validates their format.
 */
export function nativeAuthorizationBody(search: string): {
  state?: string;
  codeChallenge?: string;
} {
  const params = new URLSearchParams(search);
  const state = params.get("state");
  const codeChallenge = params.get("code_challenge");
  if (codeChallenge && params.get("code_challenge_method") !== "S256")
    throw new Error("The app sent an unsupported sign-in request.");
  return {
    ...(state ? { state } : {}),
    ...(codeChallenge ? { codeChallenge } : {}),
  };
}
