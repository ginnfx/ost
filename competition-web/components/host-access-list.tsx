"use client";

import { useCallback, useEffect, useState } from "react";

type Invite = { inviteId: string; createdAt: string; expiresAt: string };
type Participant = { id: string; nickname: string; withdrawn: boolean };

export function HostAccessList({
  competitionId,
  participants,
  onChanged,
}: {
  competitionId: string;
  participants: Participant[];
  onChanged: () => void;
}) {
  const [invites, setInvites] = useState<Invite[]>([]);
  const [message, setMessage] = useState("");
  const [busy, setBusy] = useState(false);
  const endpoint = `/api/host/competitions/${competitionId}/access`;

  const reload = useCallback(async () => {
    const response = await fetch(endpoint, { cache: "no-store" });
    if (!response.ok) {
      setMessage("Invites could not be loaded.");
      return;
    }
    setInvites((await response.json()).invites);
  }, [endpoint]);
  useEffect(() => {
    void reload();
  }, [reload, participants.length]);

  async function change(body: Record<string, string>, confirmation: string) {
    if (!window.confirm(confirmation)) return;
    setBusy(true);
    const response = await fetch(endpoint, {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify(body),
      cache: "no-store",
    });
    const result = await response.json().catch(() => ({}));
    setBusy(false);
    setMessage(
      response.ok
        ? "Access updated."
        : (result.error ?? "That change could not be made."),
    );
    await reload();
    onChanged();
  }

  return (
    <section className="host-finalization-list" aria-label="Access">
      <h3>Access</h3>
      <p role="status" aria-live="polite">
        {message}
      </p>
      {participants.map((participant) => (
        <article className="round-row" key={participant.id}>
          <div>
            <strong>{participant.nickname}</strong>
            <p>{participant.withdrawn ? "Withdrawn" : "Participant"}</p>
          </div>
          {!participant.withdrawn && (
            <button
              className="text-link"
              disabled={busy}
              onClick={() =>
                void change(
                  {
                    action: "withdraw_participant",
                    participantId: participant.id,
                  },
                  `Withdraw ${participant.nickname}? They lose access and this cannot be undone.`,
                )
              }
            >
              Withdraw {participant.nickname}
            </button>
          )}
        </article>
      ))}
      {invites.map((invite) => (
        <article className="round-row" key={invite.inviteId}>
          <div>
            <strong>Unused invite</strong>
            <p>
              Created {new Date(invite.createdAt).toLocaleString()} · expires{" "}
              {new Date(invite.expiresAt).toLocaleString()}
            </p>
          </div>
          <button
            className="text-link"
            disabled={busy}
            onClick={() =>
              void change(
                { action: "revoke_invite", inviteId: invite.inviteId },
                "Revoke this invite link?",
              )
            }
          >
            Revoke invite
          </button>
        </article>
      ))}
    </section>
  );
}
