import { z } from "zod";
import { HostAccessDenied, withHost } from "@/lib/server/database";
import { privateJson, sameOriginRequest, unavailable } from "@/lib/server/http";

const schema = z.discriminatedUnion("action", [
  z
    .object({ action: z.literal("revoke_invite"), inviteId: z.string().uuid() })
    .strict(),
  z
    .object({
      action: z.literal("withdraw_participant"),
      participantId: z.string().uuid(),
    })
    .strict(),
]);
const isUuid = (value: string) => /^[0-9a-f-]{36}$/i.test(value);

type Context = { params: Promise<{ competitionId: string }> };

export async function GET(_request: Request, context: Context) {
  const { competitionId } = await context.params;
  if (!isUuid(competitionId)) return unavailable();
  try {
    const invites = await withHost(async (db) => {
      const { rows } = await db.query<{
        invite_id: string;
        created_at: string;
        expires_at: string;
      }>("select * from private.host_list_open_invites($1)", [competitionId]);
      return rows.map((row) => ({
        inviteId: row.invite_id,
        createdAt: row.created_at,
        expiresAt: row.expires_at,
      }));
    });
    return privateJson({ invites });
  } catch {
    return unavailable();
  }
}

export async function POST(request: Request, context: Context) {
  if (!sameOriginRequest(request)) return unavailable();
  const { competitionId } = await context.params;
  const input = schema.safeParse(await request.json().catch(() => null));
  if (!isUuid(competitionId) || !input.success) return unavailable();
  try {
    await withHost(async (db) => {
      if (input.data.action === "revoke_invite")
        await db.query("select private.host_revoke_invite($1,$2)", [
          competitionId,
          input.data.inviteId,
        ]);
      else
        await db.query("select private.host_withdraw_participant($1,$2)", [
          competitionId,
          input.data.participantId,
        ]);
    });
    return privateJson({ success: true });
  } catch (error) {
    if (error instanceof HostAccessDenied) return unavailable();
    return privateJson(
      { error: "That change could not be made. Refresh and try again." },
      409,
    );
  }
}
