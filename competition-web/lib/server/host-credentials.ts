import "server-only";
import { randomBytes } from "node:crypto";
import { supabaseAdmin } from "./admin-auth";

/**
 * The host signs in with passkeys only. Anyone holding an access token can
 * still set a password or change the email on the Auth user, which would
 * outlive passkey recovery, so both are replaced with values nobody knows.
 */
export async function discardPasswordCredentials(
  userId: string,
): Promise<void> {
  const { error } = await supabaseAdmin().auth.admin.updateUserById(userId, {
    email: `host-${randomBytes(18).toString("hex")}@host.invalid`,
    email_confirm: true,
    // The suffix satisfies any character-class rule; Auth caps at 72 bytes.
    password: `${randomBytes(48).toString("base64url")}aA1!`,
  });
  if (error) throw new Error("HOST_CREDENTIAL_RESET_FAILED");
}
